import Foundation

/// Résultat du flux. `endingFinalized` est faux si la dernière portion n'a été qu'un intermédiaire.
public struct StreamFinish: Equatable, Sendable {
    public var text: String
    public var endingFinalized: Bool
    /// Fin couverte par les segments finaux (start + duration), si le serveur l'a donnée.
    public var coveredSeconds: Double?
    /// Silences entre les phrases, quand le moteur les connaît (voix de ce Mac).
    public var pauses: SpokenPauses?

    public init(text: String, endingFinalized: Bool, coveredSeconds: Double? = nil, pauses: SpokenPauses? = nil) {
        self.text = text
        self.endingFinalized = endingFinalized
        self.coveredSeconds = coveredSeconds
        self.pauses = pauses
    }
}

/// Pourquoi la dictée est passée par le fichier alors que le flux avait déjà un texte.
public enum StreamEndFallback: String, Codable, Equatable, Sendable {
    /// `transcript.done` sans segment final pour la dernière portion.
    case unfinalized
    /// Les segments finaux couvrent nettement moins que l'audio.
    case shortCoverage
}

public enum StreamEndReliability {
    /// Écart minimum, et part de l'audio laissée dehors. Un silence de fin court ne rappelle pas le fichier.
    public static let shortCoverageGap = 2.5
    public static let shortCoverageFraction = 0.4

    public static func fallback(_ finish: StreamFinish, audioSeconds: Double) -> StreamEndFallback? {
        if !finish.endingFinalized { return .unfinalized }
        guard let covered = finish.coveredSeconds, covered.isFinite, audioSeconds.isFinite, covered > 0, audioSeconds > 0 else {
            return nil
        }
        let gap = audioSeconds - covered
        if gap >= shortCoverageGap, gap / audioSeconds >= shortCoverageFraction { return .shortCoverage }
        return nil
    }
}

final class WebSocketDelegateRouter: NSObject, URLSessionWebSocketDelegate, @unchecked Sendable {
    private struct WeakBox { weak var session: LiveSpeechSession? }
    private let lock = NSLock()
    private var handlers: [ObjectIdentifier: WeakBox] = [:]

    func register(_ task: URLSessionWebSocketTask, for session: LiveSpeechSession) {
        lock.withLock {
            handlers = handlers.filter { $0.value.session != nil }
            handlers[ObjectIdentifier(task)] = WeakBox(session: session)
        }
    }

    func unregister(_ task: URLSessionWebSocketTask?) {
        guard let task else { return }
        lock.withLock {
            _ = handlers.removeValue(forKey: ObjectIdentifier(task))
        }
    }

    func urlSession(
        _ session: URLSession,
        webSocketTask: URLSessionWebSocketTask,
        didOpenWithProtocol protocol: String?
    ) {
        let target = lock.withLock { handlers[ObjectIdentifier(webSocketTask)]?.session }
        target?.handleWebSocketOpen()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.withLock {
            _ = handlers.removeValue(forKey: ObjectIdentifier(task))
        }
    }
}

public final class LiveSpeechSession: NSObject, URLSessionWebSocketDelegate, @unchecked Sendable {
    private let request: SpeechRequest
    private let lock = NSLock()
    private let outbound = DispatchQueue(label: "com.yatofix.wispad.speech-send")
    private var task: URLSessionWebSocketTask?
    private var ready = false
    private var closed = false
    private var configured = false
    private var sentAudio = false
    private var acceptingAudio = true
    private var finalizeQueued = false
    private var audioDoneQueued = false
    private var finishStarted = false
    private var didFinish = false
    /// Audio parti vers le fournisseur, en octets de PCM 16 kHz, 16 bits, mono.
    private var sentAudioBytes = 0
    /// Fin tranchée par un segment final qui couvre tout l'audio, avant `transcript.done`.
    private var finishedOnCoverage = false
    private var pending = Data()
    private var assembler: TranscriptAssembler
    private let readyResult = AsyncResult<Void>()
    private let finishResult = AsyncResult<StreamFinish>()
    private var tailFinalContinuation: CheckedContinuation<Void, Never>?

    /// Octets par seconde du PCM envoyé (16 kHz, 16 bits, mono).
    static let pcmBytesPerSecond = 32_000.0
    /// Écart toléré entre la fin du dernier segment final et l'audio envoyé (arrondis du serveur) : moins qu'un mot.
    static let coverageToleranceSeconds = 0.1
    /// Le micro livre toutes les 20 ms ; le réseau reçoit des blocs de 60 ms : trois fois moins de messages, sans retard
    /// à la fin, où le reste part avec `finalize`.
    static let networkBlockBytes = 1_920

    public var onPartial: (@Sendable (String) -> Void)?
    /// Appelé quand un segment final clôt tout ce qui a été entendu (pause dans la parole), avec ce texte.
    public var onSettled: (@Sendable (String) -> Void)?
    /// Borne avant `audio.done`. xAI clôt le socket dès ce message : l'envoyer avec `finalize` laisse la fin en intermédiaire.
    var tailFinalWaitSeconds = 0.8
    /// Attente maximale du texte final après l'arrêt ; au-delà, le flux est en échec et la dictée passe par le
    /// fichier. Raccourcie par les tests.
    var finalReplySeconds = 12.0
    /// Tests : appelé après le gel de l'audio, avant l'envoi de `finalize`, pour glisser le dernier paquet.
    var beforeFinalizeDrain: (@Sendable () -> Void)?
    /// Tests : messages réellement enfilés, dans l'ordre. Aucun socket n'est ouvert.
    var onOutbound: (@Sendable (URLSessionWebSocketTask.Message) -> Void)?

    public init(request: SpeechRequest) {
        self.request = request
        assembler = TranscriptAssembler(language: request.language)
    }

    deinit {
        let socket = lock.withLock {
            let current = task
            task = nil
            return current
        }
        TextCleaner.webSocketRouter.unregister(socket)
        wakeTailFinal()
    }

    public func start() async throws {
        guard !request.isLocal else { throw SpeechError.staysHere }
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            let socket = TextCleaner.sharedSession.webSocketTask(with: makeRequest())
            TextCleaner.webSocketRouter.register(socket, for: self)
            guard storeSocket(socket) else {
                TextCleaner.webSocketRouter.unregister(socket)
                socket.cancel(with: .goingAway, reason: nil)
                throw CancellationError()
            }
            socket.resume()
            receive()
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: 2_500_000_000)
                self?.failReady(SpeechError.failure(.timeout, "La transcription temps réel n'a pas démarré."))
            }
            try await readyResult.value()
            flushPending()
        } onCancel: {
            self.cancel()
        }
    }

    public func send(_ pcm16k: Data) {
        guard !pcm16k.isEmpty else { return }
        lock.lock()
        defer { lock.unlock() }
        // Après `finalize`, on garde encore l'audio jusqu'à `audio.done` pour ne pas le perdre.
        // Une fois `audio.done` parti, plus rien : le serveur a clos la session.
        guard !closed, !audioDoneQueued else { return }
        pending.append(pcm16k)
        guard acceptingAudio, ready, !finalizeQueued else {
            if pending.count > 8_000_000 {
                pending.removeFirst(pending.count - 8_000_000)
            }
            return
        }
        if pending.count >= Self.networkBlockBytes { drainPendingLocked() }
    }

    public func finish() async throws -> StreamFinish {
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            let (hasAudio, already, isClosed, finished) = finishSnapshot()
            if isClosed || finished { return try await finishResult.value() }
            guard hasAudio || !already.isEmpty else {
                return StreamFinish(text: "", endingFinalized: false, coveredSeconds: nil)
            }
            let start = lock.withLock { () -> Bool in
                if closed || didFinish || finishStarted { return false }
                finishStarted = true
                return true
            }
            guard start else { return try await finishResult.value() }
            // Audio d'abord, puis `finalize`. `audio.done` seulement après un segment final,
            // ou après une borne courte : ce message fait émettre `transcript.done` et ferme le socket.
            sealAudioThenFinalize()
            if request.provider == .xai, !lock.withLock({ assembler.endingFinalized || closed || didFinish }) {
                await waitForTailFinal()
            }
            // `audio.done` part aussi après une fin tranchée par la couverture : la session se clôt proprement.
            if request.provider == .xai, !lock.withLock({ closed || (didFinish && !finishedOnCoverage) }) {
                sendAudioDone()
            }
            let replySeconds = finalReplySeconds
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(replySeconds * 1_000_000_000))
                self?.finishResult.resolve(.failure(SpeechError.failure(.timeout, "La transcription finale n'a pas répondu.")))
            }
            return try await finishResult.value()
        } onCancel: {
            self.cancel()
        }
    }

    public func cancel() {
        let socket = takeCancellation()
        wakeTailFinal()
        readyResult.resolve(.failure(CancellationError()))
        finishResult.resolve(.failure(CancellationError()))
        TextCleaner.webSocketRouter.unregister(socket)
        socket?.cancel(with: .goingAway, reason: nil)
    }

    private func storeSocket(_ socket: URLSessionWebSocketTask) -> Bool {
        lock.withLock {
            guard !closed else { return false }
            task = socket
            return true
        }
    }

    private func finishSnapshot() -> (Bool, String, Bool, Bool) {
        lock.withLock { (sentAudio || !pending.isEmpty, assembler.bestText, closed, didFinish) }
    }

    private func takeCancellation() -> URLSessionWebSocketTask? {
        lock.withLock {
            closed = true
            let resource = task
            task = nil
            pending.removeAll()
            return resource
        }
    }

    public func urlSession(
        _ session: URLSession,
        webSocketTask: URLSessionWebSocketTask,
        didOpenWithProtocol protocol: String?
    ) {
        handleWebSocketOpen()
    }

    fileprivate func handleWebSocketOpen() {
        guard request.provider == .openAI else { return }
        sendJSON(openAISessionUpdate())
        lock.lock()
        configured = true
        lock.unlock()
    }

    private func makeRequest() -> URLRequest {
        var request = URLRequest(url: endpoint())
        request.setValue("Bearer \(self.request.apiKey)", forHTTPHeaderField: "Authorization")
        request.timeoutInterval = 20
        return request
    }

    func endpoint() -> URL {
        switch request.provider {
        case .xai:
            var components = URLComponents(string: "wss://api.x.ai/v1/stt")!
            var items = [
                URLQueryItem(name: "model", value: request.liveModel),
                URLQueryItem(name: "sample_rate", value: "16000"),
                URLQueryItem(name: "encoding", value: "pcm"),
                URLQueryItem(name: "interim_results", value: "true"),
                URLQueryItem(name: "endpointing", value: "5000"),
                URLQueryItem(name: "vad_threshold", value: "0.25")
            ]
            if let language = request.language.xaiCode {
                items.append(URLQueryItem(name: "language", value: language))
            }
            for term in request.keyterms {
                items.append(URLQueryItem(name: "keyterm", value: term))
            }
            components.queryItems = items
            return components.url!
        case .openAI:
            return URL(string: "wss://api.openai.com/v1/realtime?intent=transcription")!
        }
    }

    private func openAISessionUpdate() -> [String: Any] {
        var transcription: [String: Any] = [
            "model": request.liveModel,
            "prompt": request.prompt
        ]
        if !request.keyterms.isEmpty {
            transcription["keywords"] = request.keyterms
        }
        let languages = request.language.openAICodes
        if request.liveModel == "gpt-live-transcribe" {
            if !languages.isEmpty {
                transcription["languages"] = languages
            }
            transcription["delay"] = "low"
        } else if languages.count == 1 {
            transcription["language"] = languages[0]
        }
        return [
            "type": "session.update",
            "session": [
                "type": "transcription",
                "audio": [
                    "input": [
                        "format": ["type": "audio/pcm", "rate": 24000],
                        "transcription": transcription,
                        "turn_detection": NSNull()
                    ]
                ]
            ]
        ]
    }

    private func receive() {
        let socket = lock.withLock { closed ? nil : task }
        socket?.receive { [weak self] result in
            guard let self else { return }
            switch result {
            case .failure(let error):
                // Poignée de main refusée (clé, quota, panne) : le code HTTP dit laquelle.
                let status = (socket?.response as? HTTPURLResponse)?.statusCode ?? 0
                self.fail(status >= 400
                    ? SpeechError.failure(APIFailureCause.status(status), "Le fournisseur a refusé la transcription temps réel (HTTP \(status)).")
                    : error)
            case .success(let message):
                self.handle(message)
                self.receive()
            }
        }
    }

    func handle(_ message: URLSessionWebSocketTask.Message) {
        let text: String?
        switch message {
        case .string(let value):
            text = value
        case .data(let data):
            text = String(data: data, encoding: .utf8)
        @unknown default:
            text = nil
        }
        guard let text, let data = text.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
        let type = object["type"] as? String ?? ""
        guard !lock.withLock({ closed }) else { return }
        if request.provider == .openAI, type == "session.created" {
            lock.lock()
            let needsConfig = !configured
            configured = true
            lock.unlock()
            if needsConfig {
                sendJSON(openAISessionUpdate())
            }
        }
        if request.provider == .openAI, type == "session.updated" {
            markReady()
        }
        switch request.provider {
        case .xai:
            let event = TranscriptEventParser.parseXAI(object)
            if case .created = event { markReady() }
            if case .error = event {
                fail(SpeechError.failure(.refused, "Le fournisseur a refusé la transcription temps réel."))
                return
            }
            lock.lock()
            assembler.apply(event)
            let endingFinalized = assembler.endingFinalized
            let partial = assembler.displayText
            let done = streamFinishIfDone(event)
            let covering = coveringFinishLocked(after: event)
            let settled: String? = {
                guard case .partial(_, let isFinal, let speechFinal, _) = event, isFinal || speechFinal,
                      assembler.endingFinalized, !finishStarted else { return nil }
                return assembler.bestText
            }()
            lock.unlock()
            if endingFinalized { wakeTailFinal() }
            publish(partial)
            if let settled, !settled.isEmpty { onSettled?(settled) }
            if let covering { completeFinish(covering) }
            if let done { completeFinish(done) }
        case .openAI:
            let event = TranscriptEventParser.parseOpenAI(object)
            if case .error = event {
                fail(SpeechError.failure(.refused, "Le fournisseur a refusé la transcription temps réel."))
                return
            }
            lock.lock()
            assembler.apply(event)
            let partial = assembler.displayText
            let completed: StreamFinish? = {
                if case .completed = event {
                    return StreamFinish(text: assembler.bestText, endingFinalized: true, coveredSeconds: nil)
                }
                return nil
            }()
            lock.unlock()
            publish(partial)
            if let completed { completeFinish(completed) }
        }
    }

    private func streamFinishIfDone(_ event: XAIEvent) -> StreamFinish? {
        guard case .done = event else { return nil }
        return StreamFinish(
            text: assembler.bestText,
            endingFinalized: assembler.endingFinalized,
            coveredSeconds: assembler.finalizedCoverageEnd
        )
    }

    /// Après `finalize`, xAI renvoie un segment final de fin de parole qui va jusqu'au bout de l'audio envoyé, puis,
    /// seulement après `audio.done`, un `transcript.done` au même texte, environ 0,1 s plus tard (mesuré le
    /// 17 octobre 2026 : 9 essais sur 9, fin du segment égale à la durée envoyée). Ce segment suffit : la dictée
    /// n'attend pas ce dernier aller-retour. Segment plus court que l'audio, fin non verrouillée ou sans
    /// `speech_final` : rien ne change, on attend `transcript.done`. Appelé sous le verrou.
    private func coveringFinishLocked(after event: XAIEvent) -> StreamFinish? {
        guard finalizeQueued, !didFinish, sentAudioBytes > 0,
              case .partial(_, _, let speechFinal, _) = event, speechFinal,
              assembler.endingFinalized,
              let covered = assembler.finalizedCoverageEnd,
              covered + Self.coverageToleranceSeconds >= Double(sentAudioBytes) / Self.pcmBytesPerSecond else { return nil }
        finishedOnCoverage = true
        return StreamFinish(text: assembler.bestText, endingFinalized: true, coveredSeconds: covered)
    }

    private func transmit(_ pcm16k: Data) {
        assembler.noteAudioAfterFinal()
        sentAudioBytes += pcm16k.count
        switch request.provider {
        case .xai:
            enqueueMessage(.data(pcm16k))
        case .openAI:
            let pcm24 = PCM16Resampler.resample(pcm16k, from: 16_000, to: 24_000)
            guard !pcm24.isEmpty else { return }
            sendJSON(["type": "input_audio_buffer.append", "audio": pcm24.base64EncodedString()])
        }
    }

    private func flushPending() {
        lock.withLock { drainPendingLocked() }
    }

    // Caller owns the state lock. Queue old audio before exposing readiness to
    // a concurrent microphone callback, and serialize the final commit after it.
    private func drainPendingLocked() {
        guard ready, !closed, !pending.isEmpty else { return }
        let data = pending
        pending.removeAll(keepingCapacity: true)
        sentAudio = true
        transmit(data)
    }

    private func sendJSON(_ object: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: object),
              let text = String(data: data, encoding: .utf8) else { return }
        enqueueMessage(.string(text))
    }

    private func enqueueMessage(_ message: URLSessionWebSocketTask.Message) {
        outbound.async { [weak self] in
            guard let self else { return }
            let (socket, probe) = self.lock.withLock { (self.closed ? nil : self.task, self.onOutbound) }
            probe?(message)
            socket?.send(message) { [weak self] error in
                if let error { self?.fail(error) }
            }
        }
    }

    /// Gèle l'audio, laisse un envoi déjà engagé se ranger, puis : paquets en attente, ensuite `finalize`.
    private func sealAudioThenFinalize() {
        lock.lock()
        acceptingAudio = false
        let hook = beforeFinalizeDrain
        lock.unlock()
        hook?()
        lock.lock()
        if !closed {
            drainPendingLocked()
            switch request.provider {
            case .xai:
                sendJSON(["type": "finalize"])
            case .openAI:
                sendJSON(["type": "input_audio_buffer.commit"])
            }
            finalizeQueued = true
        }
        lock.unlock()
    }

    private func waitForTailFinal() async {
        let seconds = tailFinalWaitSeconds
        guard seconds > 0 else { return }
        if lock.withLock({ assembler.endingFinalized || closed || didFinish }) { return }
        let sleeper = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            self?.wakeTailFinal()
        }
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                let immediate = lock.withLock { () -> Bool in
                    if assembler.endingFinalized || closed || didFinish || Task.isCancelled {
                        return true
                    }
                    tailFinalContinuation = continuation
                    return false
                }
                if immediate {
                    continuation.resume()
                }
            }
        } onCancel: {
            self.wakeTailFinal()
        }
        sleeper.cancel()
    }

    private func wakeTailFinal() {
        let continuation = lock.withLock { () -> CheckedContinuation<Void, Never>? in
            let current = tailFinalContinuation
            tailFinalContinuation = nil
            return current
        }
        continuation?.resume()
    }

    private func sendAudioDone() {
        lock.lock()
        if !closed, !audioDoneQueued {
            drainPendingLocked()
            sendJSON(["type": "audio.done"])
            audioDoneQueued = true
        }
        lock.unlock()
    }

    private func markReady() {
        let changed = lock.withLock {
            guard !ready, !closed else { return false }
            ready = true
            drainPendingLocked()
            return true
        }
        guard changed else { return }
        readyResult.resolve(.success(()))
        flushPending()
    }

    private func failReady(_ error: Error) {
        let timedOut = lock.withLock {
            guard !ready, !closed else { return false }
            closed = true
            return true
        }
        guard timedOut else { return }
        let socket = takeCancellation()
        wakeTailFinal()
        TextCleaner.webSocketRouter.unregister(socket)
        socket?.cancel(with: .goingAway, reason: nil)
        readyResult.resolve(.failure(error))
        finishResult.resolve(.failure(error))
    }

    private func fail(_ error: Error) {
        lock.lock()
        closed = true
        didFinish = true
        lock.unlock()
        let socket = takeCancellation()
        wakeTailFinal()
        TextCleaner.webSocketRouter.unregister(socket)
        socket?.cancel(with: .goingAway, reason: nil)
        readyResult.resolve(.failure(error))
        // Do not accept a partial transcript as a complete recording on failure.
        finishResult.resolve(.failure(error))
    }

    private func completeFinish(_ finish: StreamFinish) {
        lock.lock()
        let first = !didFinish
        didFinish = true
        lock.unlock()
        wakeTailFinal()
        if first { finishResult.resolve(.success(finish)) }
    }

    private func publish(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        onPartial?(trimmed)
    }


}
