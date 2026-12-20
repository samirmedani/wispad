import Foundation

public enum SpeechError: LocalizedError {
    case message(String)
    /// Échec d'un fournisseur dont la cause est connue (délai, refus, code HTTP) : comptée dans Consommation.
    case failure(APIFailureCause, String)

    public var errorDescription: String? {
        switch self {
        case .message(let message): return message
        case .failure(_, let message): return message
        }
    }
}

public struct SpeechRequest: Sendable {
    public var provider: ProviderID
    public var liveModel: String
    public var fileModel: String
    public var apiKey: String
    public var language: DictationLanguage
    public var keyterms: [String]
    public var prompt: String
    /// Clé DeepSeek : si présente, la correction passe par DeepSeek au lieu du fournisseur vocal.
    public var cleanupKey: String?
    /// Clé OpenAI : relais de la correction (gpt-5.4-mini) quand DeepSeek ne répond pas.
    public var fallbackKey: String?
    /// DeepSeek vient d'échouer plusieurs fois : la correction passe d'abord par le relais.
    public var cleanupPrimaryDown: Bool
    /// Clé TypeSafe : Jev donne le premier avis sur les mots à apprendre.
    public var judgeKey: String?
    /// Modèle de correction choisi dans Fournisseurs, et la clé de son fournisseur (nil : clé absente ou coupée, la
    /// correction reste automatique).
    public var cleanupChoice: CleanupChoice
    public var chosenCleanupKey: String?
    /// Relais de la correction choisi dans Fournisseurs, et la clé de son fournisseur : un modèle, `.off` pour aucun.
    /// `.automatic` (par défaut) : l'ordre automatique après le service principal.
    public var cleanupRelay: CleanupChoice
    public var relayCleanupKey: String?

    public init(
        provider: ProviderID,
        liveModel: String,
        fileModel: String,
        apiKey: String,
        language: DictationLanguage,
        keyterms: [String],
        prompt: String,
        cleanupKey: String? = nil,
        fallbackKey: String? = nil,
        cleanupPrimaryDown: Bool = false,
        judgeKey: String? = nil,
        cleanupChoice: CleanupChoice = .automatic,
        chosenCleanupKey: String? = nil,
        cleanupRelay: CleanupChoice = .automatic,
        relayCleanupKey: String? = nil
    ) {
        self.provider = provider
        self.liveModel = liveModel
        self.fileModel = fileModel
        self.apiKey = apiKey
        self.language = language
        self.keyterms = keyterms
        self.prompt = prompt
        self.cleanupKey = cleanupKey
        self.fallbackKey = fallbackKey
        self.cleanupPrimaryDown = cleanupPrimaryDown
        self.judgeKey = judgeKey
        self.cleanupChoice = cleanupChoice
        self.chosenCleanupKey = chosenCleanupKey
        self.cleanupRelay = cleanupRelay
        self.relayCleanupKey = relayCleanupKey
    }
}

/// Résultat du flux. `endingFinalized` est faux si la dernière portion n'a été qu'un intermédiaire.
public struct StreamFinish: Equatable, Sendable {
    public var text: String
    public var endingFinalized: Bool
    /// Fin couverte par les segments finaux (start + duration), si le serveur l'a donnée.
    public var coveredSeconds: Double?

    public init(text: String, endingFinalized: Bool, coveredSeconds: Double? = nil) {
        self.text = text
        self.endingFinalized = endingFinalized
        self.coveredSeconds = coveredSeconds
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

private final class WebSocketDelegateRouter: NSObject, URLSessionWebSocketDelegate, @unchecked Sendable {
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
    private var assembler = TranscriptAssembler()
    private let readyResult = AsyncResult<Void>()
    private let finishResult = AsyncResult<StreamFinish>()
    private var tailFinalContinuation: CheckedContinuation<Void, Never>?

    /// Octets par seconde du PCM envoyé (16 kHz, 16 bits, mono).
    static let pcmBytesPerSecond = 32_000.0
    /// Écart toléré entre la fin du dernier segment final et l'audio envoyé (arrondis du serveur) : moins qu'un mot.
    static let coverageToleranceSeconds = 0.1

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
        guard !closed else { return }
        // Après `finalize`, on garde encore l'audio jusqu'à `audio.done` pour ne pas le perdre.
        // Une fois `audio.done` parti, plus rien : le serveur a clos la session.
        if !acceptingAudio || !ready || finalizeQueued {
            guard !audioDoneQueued else { return }
            pending.append(pcm16k)
            if pending.count > 8_000_000 {
                pending.removeFirst(pending.count - 8_000_000)
            }
            return
        }
        sentAudio = true
        transmit(pcm16k)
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

    func makeEndpointURLForTests() -> URL {
        endpoint()
    }

    private func makeRequest() -> URLRequest {
        var request = URLRequest(url: endpoint())
        request.setValue("Bearer \(self.request.apiKey)", forHTTPHeaderField: "Authorization")
        request.timeoutInterval = 20
        return request
    }

    private func endpoint() -> URL {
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

public enum BatchTranscriber {
    public static func transcribe(fileURL: URL, request: SpeechRequest) async throws -> String {
        try await transcribeLive(fileURL: fileURL, request: request)
    }

    /// Transcrit un fichier audio potentiellement long (> 16 Mo, ex. réunion d'une heure) en le découpant
    /// automatiquement en tranches WAV PCM 16 kHz sous la limite API de 25 Mo, puis en concaténant les textes.
    public static func transcribeChunked(
        fileURL: URL,
        request: SpeechRequest,
        maxChunkBytes: Int = WAVChunker.defaultMaxChunkBytes,
        onProgress: (@Sendable (Int, Int) -> Void)? = nil
    ) async throws -> String {
        try await transcribeChunked(
            fileURL: fileURL,
            request: request,
            maxChunkBytes: maxChunkBytes,
            transport: nil,
            onProgress: onProgress
        )
    }

    static func transcribeChunked(
        fileURL: URL,
        request: SpeechRequest,
        maxChunkBytes: Int = WAVChunker.defaultMaxChunkBytes,
        transport: TextCleaner.HTTPTransport?,
        onProgress: (@Sendable (Int, Int) -> Void)? = nil
    ) async throws -> String {
        let split = try await BlockingQueue.run(label: "wispad.audio-decoupe") {
            try WAVChunker.splitIfNeeded(fileURL: fileURL, maxChunkBytes: maxChunkBytes)
        }
        defer {
            for temp in split.temporaryURLs {
                try? FileManager.default.removeItem(at: temp)
            }
        }
        var parts: [String] = []
        let total = split.urls.count
        for (index, url) in split.urls.enumerated() {
            try Task.checkCancellation()
            onProgress?(index + 1, total)
            let rawPiece: String
            if let transport {
                rawPiece = try await transcribe(fileURL: url, request: request, transport: transport)
            } else {
                rawPiece = try await transcribeLive(fileURL: url, request: request)
            }
            let piece = rawPiece.trimmingCharacters(in: .whitespacesAndNewlines)
            if !piece.isEmpty { parts.append(piece) }
        }
        return parts.joined(separator: "\n\n")
    }

    /// Transport substituable dans les tests, comme pour la correction : aucune clé ni requête réelle. `readFile` : la
    /// lecture de l'audio, remplacée dans les tests.
    static func transcribe(fileURL: URL, request: SpeechRequest, transport: TextCleaner.HTTPTransport,
                           readFile: (@Sendable (URL) throws -> Data)? = nil) async throws -> String {
        let (endpoint, fields) = batchEndpointAndFields(for: request)
        let boundary = "WispadBoundary\(UUID().uuidString.replacingOccurrences(of: "-", with: ""))"
        let (body, temporaryAudioURL) = try await buildMultipartData(
            fields: fields,
            fileURL: fileURL,
            boundary: boundary,
            readFile: readFile
        )
        defer {
            if let temporaryAudioURL { try? FileManager.default.removeItem(at: temporaryAudioURL) }
        }
        var http = URLRequest(url: endpoint)
        http.httpMethod = "POST"
        http.setValue("Bearer \(request.apiKey)", forHTTPHeaderField: "Authorization")
        http.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        http.httpBody = body
        http.timeoutInterval = 60
        return try await textResponse(http, transport: transport)
    }

    private static func transcribeLive(fileURL: URL, request: SpeechRequest) async throws -> String {
        let (endpoint, fields) = batchEndpointAndFields(for: request)
        let boundary = "WispadBoundary\(UUID().uuidString.replacingOccurrences(of: "-", with: ""))"
        let multipartURL = try await buildMultipartFile(fields: fields, fileURL: fileURL, boundary: boundary)
        defer { try? FileManager.default.removeItem(at: multipartURL) }
        var http = URLRequest(url: endpoint)
        http.httpMethod = "POST"
        http.setValue("Bearer \(request.apiKey)", forHTTPHeaderField: "Authorization")
        http.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        http.timeoutInterval = 60
        let (data, response) = try await TextCleaner.sharedSession.upload(for: http, fromFile: multipartURL)
        return try parseTextResponse(data: data, response: response)
    }

    static func batchEndpointAndFields(for request: SpeechRequest) -> (URL, [(String, String)]) {
        switch request.provider {
        case .xai:
            var fields: [(String, String)] = [
                ("model", request.fileModel),
                ("filler_words", "false")
            ]
            if let language = request.language.xaiCode {
                // En anglais, `format=true` transforme « per second » en « per 2nd » : désactiver pour l'anglais.
                fields.append(("format", request.language == .english ? "false" : "true"))
                fields.append(("language", language))
            }
            for term in request.keyterms {
                fields.append(("keyterm", term))
            }
            return (URL(string: "https://api.x.ai/v1/stt")!, fields)
        case .openAI:
            var fields = [
                ("model", request.fileModel),
                ("prompt", String(request.prompt.prefix(800)))
            ]
            if let language = request.language.openAICodes.first, request.language != .auto {
                fields.append(("language", language))
            }
            return (URL(string: "https://api.openai.com/v1/audio/transcriptions")!, fields)
        }
    }

    private static func textResponse(_ request: URLRequest, transport: TextCleaner.HTTPTransport) async throws -> String {
        let (data, response) = try await transport(request)
        return try parseTextResponse(data: data, response: response)
    }

    private static func parseTextResponse(data: Data, response: URLResponse) throws -> String {
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            throw SpeechError.failure(APIFailureCause.status(status), "Transcription refusée (HTTP \(status)).")
        }
        let object = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let text = (object?["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        // « 2ᵈᵉ » et « v. » de la mise en forme française : rendus « seconde » et « vers », comme dans le flux en direct.
        return SpokenAbbreviations.restore(SpokenOrdinals.restore(text))
    }

    private static func appendFormHeader(
        to data: inout Data,
        fields: [(String, String)],
        boundary: String,
        filename: String,
        mimeType: String
    ) {
        for (name, value) in fields {
            data.appendUTF8("--\(boundary)\r\n")
            data.appendUTF8("Content-Disposition: form-data; name=\"\(name)\"\r\n\r\n")
            data.appendUTF8("\(value)\r\n")
        }
        data.appendUTF8("--\(boundary)\r\n")
        data.appendUTF8("Content-Disposition: form-data; name=\"file\"; filename=\"\(filename)\"\r\n")
        data.appendUTF8("Content-Type: \(mimeType)\r\n\r\n")
    }

    private static func buildMultipartData(
        fields: [(String, String)],
        fileURL: URL,
        boundary: String,
        readFile: (@Sendable (URL) throws -> Data)?
    ) async throws -> (Data, URL?) {
        // L'audio est lu/encodé sur une file à lui, jamais sur un fil de Swift concurrency.
        try await BlockingQueue.run(label: "wispad.audio-envoi") {
            let fileData: Data
            let filename: String
            let mimeType: String
            var temporaryFLAC: URL?
            if let readFile {
                fileData = try readFile(fileURL)
                filename = "dictation.wav"
                mimeType = "audio/wav"
            } else if let flacURL = try? AudioCompressor.encodeFLAC(fromWAV: fileURL) {
                temporaryFLAC = flacURL
                fileData = try Data(contentsOf: flacURL)
                filename = "dictation.flac"
                mimeType = "audio/flac"
            } else {
                fileData = try Data(contentsOf: fileURL)
                filename = "dictation.wav"
                mimeType = "audio/wav"
            }
            var body = Data()
            appendFormHeader(to: &body, fields: fields, boundary: boundary, filename: filename, mimeType: mimeType)
            body.append(fileData)
            body.appendUTF8("\r\n--\(boundary)--\r\n")
            return (body, temporaryFLAC)
        }
    }

    private static func buildMultipartFile(
        fields: [(String, String)],
        fileURL: URL,
        boundary: String
    ) async throws -> URL {
        try await BlockingQueue.run(label: "wispad.audio-envoi") {
            let sourceURL: URL
            let filename: String
            let mimeType: String
            var temporaryFLAC: URL?
            if let flacURL = try? AudioCompressor.encodeFLAC(fromWAV: fileURL) {
                temporaryFLAC = flacURL
                sourceURL = flacURL
                filename = "dictation.flac"
                mimeType = "audio/flac"
            } else {
                sourceURL = fileURL
                filename = "dictation.wav"
                mimeType = "audio/wav"
            }
            defer {
                if let temporaryFLAC { try? FileManager.default.removeItem(at: temporaryFLAC) }
            }
            let multipartURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("wispad-upload-\(UUID().uuidString).multipart")
            FileManager.default.createFile(atPath: multipartURL.path, contents: nil, attributes: [.posixPermissions: 0o600])
            let writer = try FileHandle(forWritingTo: multipartURL)
            do {
                var header = Data()
                appendFormHeader(to: &header, fields: fields, boundary: boundary, filename: filename, mimeType: mimeType)
                try writer.write(contentsOf: header)
                let reader = try FileHandle(forReadingFrom: sourceURL)
                defer { try? reader.close() }
                while let chunk = try reader.read(upToCount: 65_536), !chunk.isEmpty {
                    try writer.write(contentsOf: chunk)
                }
                try writer.write(contentsOf: Data("\r\n--\(boundary)--\r\n".utf8))
                try writer.close()
                return multipartURL
            } catch {
                try? writer.close()
                try? FileManager.default.removeItem(at: multipartURL)
                throw error
            }
        }
    }
}

public enum CleanupModel {
    /// DeepSeek V4.1 Flash, sans raisonnement : environ 0,8 s par correction.
    public static let deepSeek = "deepseek-flash"
    public static let deepSeekAccount = "deepseek"
    /// Relais OpenAI quand DeepSeek ne répond pas : moins d'une seconde par correction.
    public static let openAIFallback = "gpt-5.4-mini"
    /// Claude (Anthropic), par l'API Messages : Haiku 5.5, le plus rapide, sans réflexion pour une correction.
    public static let anthropicAccount = "anthropic"
    public static let claudeHaiku = "claude-haiku-5-5"
    /// Serveur de modèles sur ce Mac, compatible OpenAI (Ollama, LM Studio, llama.cpp…) : sa « clé » est son adresse.
    public static let localAccount = "local"
    public static let ollamaURL = "http://localhost:11434/v1"
    public static let lmStudioURL = "http://localhost:1234/v1"
}

/// Modèle de correction, ou son relais, choisi dans Fournisseurs › Modèles. Automatique : l'ordre des clés actives
/// (DeepSeek, OpenAI, puis le fournisseur de voix). « off » : aucun relais. Tout modèle de texte d'une clé se choisit :
/// les quatre modèles d'origine gardent leur nom seul (réglages déjà enregistrés), les autres s'écrivent
/// « compte/modèle » (« openai/gpt-4.1-mini »).
public struct CleanupChoice: RawRepresentable, Hashable, Codable, Sendable {
    public let rawValue: String

    public static let automatic = CleanupChoice(uncheckedRawValue: "auto")
    public static let off = CleanupChoice(uncheckedRawValue: "off")
    public static let deepSeekFlash = CleanupChoice(uncheckedRawValue: "deepseek-flash")
    public static let openAIMini = CleanupChoice(uncheckedRawValue: "gpt-5.4-mini")
    public static let openAILuna = CleanupChoice(uncheckedRawValue: "gpt-5.6-luna")
    public static let grokNonReasoning = CleanupChoice(uncheckedRawValue: "grok-4.20-0309-non-reasoning")
    public static let grok = CleanupChoice(uncheckedRawValue: "grok-4.7")
    public static let claudeHaiku = CleanupChoice(uncheckedRawValue: CleanupModel.claudeHaiku)

    /// Les modèles d'origine, recommandés, sans « automatique » ni « aucun ».
    public static let models: [CleanupChoice] = [.deepSeekFlash, .openAIMini, .openAILuna, .grokNonReasoning, .grok,
                                                 .claudeHaiku]

    /// Comptes dont un modèle de texte peut corriger.
    public static let accounts = [CleanupModel.deepSeekAccount, ProviderID.openAI.rawValue, ProviderID.xai.rawValue,
                                  CleanupModel.anthropicAccount, CleanupModel.localAccount]

    private init(uncheckedRawValue: String) {
        rawValue = uncheckedRawValue
    }

    /// nil pour une valeur inconnue (réglage d'une version future) : le réglage revient alors à sa valeur par défaut.
    public init?(rawValue: String) {
        if rawValue == "auto" || rawValue == "off" || Self.models.contains(where: { $0.rawValue == rawValue }) {
            self.rawValue = rawValue
            return
        }
        guard let slash = rawValue.firstIndex(of: "/"),
              Self.accounts.contains(String(rawValue[..<slash])),
              !rawValue[rawValue.index(after: slash)...].trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        self.rawValue = rawValue
    }

    /// Un modèle d'un compte : son nom d'origine s'il en a un, sinon « compte/modèle ».
    public init(account: String, model: String) {
        if let known = Self.models.first(where: { $0.account == account && $0.model == model }) {
            self = known
        } else {
            rawValue = "\(account)/\(model)"
        }
    }

    /// Un service de correction déjà résolu (« OpenAI », « gpt-4.1-mini ») ; nil si son fournisseur est inconnu.
    public init?(providerName: String, model: String) {
        guard let account = Self.accounts.first(where: { Self.providerName(account: $0) == providerName }) else { return nil }
        self.init(account: account, model: model)
    }

    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        guard let choice = CleanupChoice(rawValue: raw) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Modèle de correction inconnu"))
        }
        self = choice
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }

    /// Compte de la clé qui sert ce modèle ; nil pour l'automatique et « aucun ».
    public var account: String? {
        switch rawValue {
        case "auto", "off": return nil
        case "deepseek-flash": return CleanupModel.deepSeekAccount
        case "gpt-5.4-mini", "gpt-5.6-luna": return ProviderID.openAI.rawValue
        case "grok-4.7", "grok-4.20-0309-non-reasoning": return ProviderID.xai.rawValue
        case CleanupModel.claudeHaiku: return CleanupModel.anthropicAccount
        default: return rawValue.split(separator: "/", maxSplits: 1).first.map(String.init)
        }
    }

    /// Identifiant du modèle chez son fournisseur ; nil pour l'automatique et « aucun ».
    public var model: String? {
        guard account != nil else { return nil }
        guard let slash = rawValue.firstIndex(of: "/") else { return rawValue }
        return String(rawValue[rawValue.index(after: slash)...])
    }

    /// Fournisseur du modèle, en clair ; nil pour l'automatique et « aucun ».
    public var providerName: String? {
        account.flatMap(Self.providerName(account:))
    }

    public static func providerName(account: String) -> String? {
        switch account {
        case CleanupModel.deepSeekAccount: return "DeepSeek"
        case ProviderID.openAI.rawValue: return ProviderID.openAI.displayName
        case ProviderID.xai.rawValue: return ProviderID.xai.displayName
        case CleanupModel.anthropicAccount: return "Anthropic"
        case CleanupModel.localAccount: return "Local"
        default: return nil
        }
    }
}

/// Ce qui distingue l'API Messages d'Anthropic des API compatibles OpenAI : version demandée en en-tête, sans
/// laquelle chaque appel est refusé (liste des modèles et vérification de la clé comprises).
public enum AnthropicAPI {
    public static let host = "api.anthropic.com"
    public static let version = "2026-10-21"
    public static let messagesURL = URL(string: "https://api.anthropic.com/v1/messages")!
    public static let modelsURL = URL(string: "https://api.anthropic.com/v1/models")!

    /// Ajoute la version de l'API à une requête vers Anthropic ; les autres ne changent pas.
    public static func prepare(_ request: inout URLRequest) {
        guard request.url?.host == host else { return }
        request.setValue(version, forHTTPHeaderField: "anthropic-version")
    }

    /// Réglage de réflexion d'une correction rapide : coupée quand le modèle l'accepte, sinon réduite au plus bas.
    /// Opus 5.5 et Fable ne la coupent pas (« low » : effort minimal) ; Sonnet 5.5 refuse « disabled » mais accepte
    /// « between_tools », qui n'en fait aucune sans outil.
    static func thinking(model: String) -> String? {
        let lower = model.lowercased()
        if lower.hasPrefix("claude-opus-5-5") || lower.hasPrefix("claude-fable") || lower.hasPrefix("claude-mythos") {
            return "low"
        }
        if lower.hasPrefix("claude-sonnet-5-5") { return "between_tools" }
        // Modèles plus anciens (Haiku 4.5, 3.x…) : pas de réflexion sans la demander.
        if lower.hasPrefix("claude-haiku-4") || lower.hasPrefix("claude-3") { return nil }
        return "disabled"
    }

    /// Corps de la requête Messages : la consigne en cache (elle se répète d'une dictée à l'autre), la dictée en
    /// message utilisateur. Aucun réglage d'échantillonnage : refusé sur la version 2026-10-21.
    static func body(system: String, user: String, model: String, maxTokens: Int, thinking: String?,
                     stream: Bool) -> [String: Any] {
        var body: [String: Any] = [
            "model": model,
            "max_tokens": maxTokens,
            "system": [["type": "text", "text": system, "cache_control": ["type": "ephemeral"]]],
            "messages": [["role": "user", "content": user]]
        ]
        switch thinking {
        case "low": body["output_config"] = ["effort": "low"]
        case let type?: body["thinking"] = ["type": type]
        case nil: break
        }
        if stream { body["stream"] = true }
        return body
    }

    /// Texte, raison d'arrêt et usage d'une réponse Messages complète (sans flux).
    static func reply(_ object: [String: Any]?) -> (text: String?, stopReason: String?, tokens: TokenUsage?) {
        let blocks = object?["content"] as? [[String: Any]]
        let text = blocks.map { list in
            list.filter { $0["type"] as? String == "text" }.compactMap { $0["text"] as? String }.joined()
        }
        return (text, object?["stop_reason"] as? String, TokenUsage.parseAnthropic(object?["usage"] as? [String: Any]))
    }

    /// Un événement du flux Messages, lu depuis sa ligne « data: ».
    enum StreamEvent: Equatable {
        /// Morceau du texte corrigé.
        case text(String)
        /// Réflexion en cours : le modèle répond, sans texte encore.
        case thinking
        /// Fin du message : raison d'arrêt (« end_turn », « max_tokens », « refusal »…).
        case stop(String)
        /// Compteurs mis à jour (le début du message donne l'entrée, la fin la sortie).
        case usage(input: Int?, cacheRead: Int?, cacheWrite: Int?, output: Int?)
        /// Erreur annoncée dans le flux (« overloaded_error »…).
        case error(String)
        case done
    }

    static func event(_ chunk: [String: Any]) -> [StreamEvent] {
        switch chunk["type"] as? String {
        case "message_start":
            guard let usage = (chunk["message"] as? [String: Any])?["usage"] as? [String: Any] else { return [] }
            return [usageEvent(usage)]
        case "content_block_delta":
            let delta = chunk["delta"] as? [String: Any]
            switch delta?["type"] as? String {
            case "text_delta": return [.text(delta?["text"] as? String ?? "")]
            case "thinking_delta", "signature_delta": return [.thinking]
            default: return []
            }
        case "message_delta":
            var events: [StreamEvent] = []
            if let usage = chunk["usage"] as? [String: Any] { events.append(usageEvent(usage)) }
            if let reason = (chunk["delta"] as? [String: Any])?["stop_reason"] as? String { events.append(.stop(reason)) }
            return events
        case "message_stop":
            return [.done]
        case "error":
            return [.error((chunk["error"] as? [String: Any])?["type"] as? String ?? "error")]
        default:
            return []
        }
    }

    private static func usageEvent(_ usage: [String: Any]) -> StreamEvent {
        .usage(input: TokenUsage.nonnegativeInteger(usage["input_tokens"]),
               cacheRead: TokenUsage.nonnegativeInteger(usage["cache_read_input_tokens"]),
               cacheWrite: TokenUsage.nonnegativeInteger(usage["cache_creation_input_tokens"]),
               output: TokenUsage.nonnegativeInteger(usage["output_tokens"]))
    }
}

/// Un service de correction de la chaîne d'une dictée : « DeepSeek », « deepseek-flash », et s'il est le relais.
public struct CleanupService: Equatable, Sendable {
    public var provider: String
    public var model: String
    /// Relais : ne sert que si le service placé avant n'a pas répondu (ou est en pause).
    public var isRelay: Bool

    public init(provider: String, model: String, isRelay: Bool = false) {
        self.provider = provider
        self.model = model
        self.isRelay = isRelay
    }

    /// « DeepSeek deepseek-flash ».
    public var label: String { "\(provider) \(model)" }
}

public struct CleanupOutcome: Equatable, Sendable {
    public var text: String
    /// Appel de correction effectué (réussi ou non), à compter dans la consommation.
    public var usage: UsageEvent?
    /// Appels qui ont échoué avant celui-ci (service principal muet, par exemple).
    public var failedUsages: [UsageEvent]
    /// Nom du relais qui a corrigé le texte, si ce n'est pas le service principal.
    public var fallback: String?

    public init(text: String, usage: UsageEvent? = nil, failedUsages: [UsageEvent] = [], fallback: String? = nil) {
        self.text = text
        self.usage = usage
        self.failedUsages = failedUsages
        self.fallback = fallback
    }
}

public enum TextCleaner {
    /// Transport substituable dans les tests : aucune clé ni requête réelle n'est nécessaire.
    typealias HTTPTransport = @Sendable (URLRequest) async throws -> (Data, URLResponse)
    typealias StreamTransport = @Sendable (URLRequest) async throws -> (AsyncThrowingStream<String, Error>, URLResponse)

    fileprivate static let webSocketRouter = WebSocketDelegateRouter()
    static let sharedSession: URLSession = {
        let config = URLSessionConfiguration.default
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.waitsForConnectivity = false
        config.httpMaximumConnectionsPerHost = 6
        return URLSession(configuration: config, delegate: webSocketRouter, delegateQueue: nil)
    }()

    static let httpTransport: HTTPTransport = { try await sharedSession.data(for: $0) }
    static let liveStreamTransport: StreamTransport = { request in
        let (bytes, response) = try await sharedSession.bytes(for: request)
        let stream = AsyncThrowingStream<String, Error> { continuation in
            let task = Task {
                do {
                    for try await line in bytes.lines {
                        continuation.yield(line)
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
        return (stream, response)
    }

    private final class LockedDict<Value>: @unchecked Sendable {
        private let lock = NSLock()
        private var storage: [String: Value] = [:]

        func withLock<R>(_ body: (inout [String: Value]) -> R) -> R {
            lock.withLock { body(&storage) }
        }
    }

    final class PrewarmTracker: @unchecked Sendable {
        private let history = LockedDict<Date>()

        func filterDue(_ hosts: [(String, URL)], now: Date, ignoreCooldown: Bool, cooldown: TimeInterval) -> [(String, URL)] {
            history.withLock { map in
                hosts.filter { host, _ in
                    if !ignoreCooldown, let previous = map[host],
                       now.timeIntervalSince(previous) < cooldown {
                        return false
                    }
                    map[host] = now
                    return true
                }
            }
        }

        func reset() {
            history.withLock { $0.removeAll() }
        }
    }

    private static let sharedPrewarm = PrewarmTracker()
    static let prewarmCooldownSeconds: TimeInterval = 60

    private static let grokConversationIDs = LockedDict<String>()

    static func grokConversationID(api: UsageAPI, model: String, language: DictationLanguage) -> String {
        let key = "\(api.rawValue)|\(model)|\(language.rawValue)"
        return grokConversationIDs.withLock { map in
            if let existing = map[key] { return existing }
            let created = UUID().uuidString.lowercased()
            map[key] = created
            return created
        }
    }

    /// Préchauffe les connexions TLS vers les hôtes de correction et de transcription en parallèle de la parole.
    /// Idempotent (`HEAD`), 0 jeton, 0 USD, borné à une fois toutes les 60 s par hôte.
    public static func prewarm(for speech: SpeechRequest) {
        let requests = makePrewarmRequests(for: speech, now: Date())
        guard !requests.isEmpty else { return }
        for request in requests {
            Task.detached(priority: .utility) {
                _ = try? await httpTransport(request)
            }
        }
    }

    static func resetPrewarmForTests() {
        sharedPrewarm.reset()
    }

    static func makePrewarmRequests(
        for speech: SpeechRequest,
        now: Date = Date(),
        ignoreCooldown: Bool = false,
        tracker: PrewarmTracker = sharedPrewarm
    ) -> [URLRequest] {
        var hosts: [(String, URL)] = []
        for route in routes(speech).prefix(2) {
            guard let host = route.url.host, let scheme = route.url.scheme,
                  let root = URL(string: "\(scheme)://\(host)\(route.url.port.map { ":\($0)" } ?? "")/") else { continue }
            if !hosts.contains(where: { $0.0 == host }) {
                hosts.append((host, root))
            }
        }
        if !speech.apiKey.isEmpty {
            let speechURL: URL = speech.provider == .xai
                ? URL(string: "https://api.x.ai/")!
                : URL(string: "https://api.openai.com/")!
            if let host = speechURL.host, !hosts.contains(where: { $0.0 == host }) {
                hosts.append((host, speechURL))
            }
        }
        let dueHosts = tracker.filterDue(hosts, now: now, ignoreCooldown: ignoreCooldown, cooldown: prewarmCooldownSeconds)
        return dueHosts.map { _, url in
            var req = URLRequest(url: url)
            req.httpMethod = "HEAD"
            req.timeoutInterval = 3
            return req
        }
    }

    /// Chaque requête commencée garde son usage, même si sa réponse n'est pas utilisable.
    /// Les seules données conservées ici sont les compteurs et la destination de l'appel.
    final class RequestLog: @unchecked Sendable {
        private let lock = NSLock()
        private var recorded: [UsageEvent] = []

        var events: [UsageEvent] { lock.withLock { recorded } }

        func begin(route: Route, fallback: APIFallback?, retryOf: String?) -> String {
            var usage = TextCleaner.event(route: route, started: Date(), tokens: nil, succeeded: false, fallback: fallback)
            usage.retryOf = retryOf
            lock.withLock { recorded.append(usage) }
            return usage.id
        }

        func finish(id: String, route: Route, tokens: TokenUsage?, succeeded: Bool, cause: APIFailureCause? = nil) {
            lock.withLock {
                guard let index = recorded.firstIndex(where: { $0.id == id }) else { return }
                let previous = recorded[index]
                var usage = TextCleaner.event(route: route, started: previous.createdAt, tokens: tokens,
                                             succeeded: succeeded, fallback: previous.fallback)
                usage.id = id
                usage.retryOf = previous.retryOf
                usage.failureCause = succeeded ? nil : cause
                recorded[index] = usage
            }
        }

        /// Délai de Wispad dépassé : l'appel en cours de ce service a été coupé (annulé) faute de réponse à temps.
        func markTimedOut(api: UsageAPI) {
            lock.withLock {
                for index in recorded.indices where recorded[index].api == api && !recorded[index].succeeded
                    && (recorded[index].failureCause == nil || recorded[index].failureCause == .cancelled) {
                    recorded[index].failureCause = .timeout
                }
            }
        }
    }

    /// Une destination possible pour un appel de correction.
    struct Route: Sendable {
        var api: UsageAPI
        var model: String
        var url: URL
        var key: String
        var provider: String
        /// Relais : ne sert que si un service placé avant n'a pas répondu.
        var isFallback: Bool
    }

    static let deepSeekURL = URL(string: "https://api.deepseek.com/chat/completions")!
    static let openAIURL = URL(string: "https://api.openai.com/v1/chat/completions")!
    static let xaiURL = URL(string: "https://api.x.ai/v1/chat/completions")!

    /// Services de correction dans l'ordre : le modèle choisi dans Fournisseurs s'il a sa clé (sinon le premier de
    /// l'ordre automatique), puis le relais choisi s'il a sa clé (aucun avec `.off`, l'ordre automatique avec
    /// `.automatic`), sans doublon. Quand DeepSeek vient d'échouer plusieurs fois, il passe en dernier, où qu'il soit,
    /// pour ne pas faire attendre chaque dictée.
    static func routes(_ speech: SpeechRequest) -> [Route] {
        let automatic = automaticRoutes(speech)
        var candidates = [modelRoute(speech.cleanupChoice, key: speech.chosenCleanupKey) ?? automatic.first].compactMap { $0 }
        switch speech.cleanupRelay {
        case .automatic: candidates += automatic
        case .off: break
        default: candidates += [modelRoute(speech.cleanupRelay, key: speech.relayCleanupKey)].compactMap { $0 }
        }
        var routes: [Route] = []
        for route in candidates where !routes.contains(where: { $0.api == route.api && $0.model == route.model }) {
            var placed = route
            placed.isFallback = !routes.isEmpty
            routes.append(placed)
        }
        if speech.cleanupPrimaryDown, let index = routes.firstIndex(where: { $0.api == .deepSeekCleanup }), index < routes.count - 1 {
            routes.append(routes.remove(at: index))
        }
        return routes
    }

    /// Un modèle choisi dans Fournisseurs, avec la clé de son fournisseur ; nil en automatique, sans relais ou sans clé.
    static func modelRoute(_ choice: CleanupChoice, key: String?) -> Route? {
        guard let key, !key.isEmpty, let account = choice.account, let model = choice.model,
              let provider = choice.providerName else { return nil }
        switch account {
        case CleanupModel.deepSeekAccount:
            return Route(api: .deepSeekCleanup, model: model, url: deepSeekURL, key: key, provider: provider, isFallback: false)
        case ProviderID.openAI.rawValue:
            return Route(api: .openAICleanup, model: model, url: openAIURL, key: key, provider: provider, isFallback: false)
        case ProviderID.xai.rawValue:
            return Route(api: .xaiCleanup, model: model, url: xaiURL, key: key, provider: provider, isFallback: false)
        case CleanupModel.anthropicAccount:
            return Route(api: .anthropicCleanup, model: model, url: AnthropicAPI.messagesURL, key: key, provider: provider,
                         isFallback: false)
        case CleanupModel.localAccount:
            // La « clé » du modèle local est l'adresse de son serveur ; il n'a pas de clé.
            guard let base = localBase(key) else { return nil }
            return Route(api: .localCleanup, model: model, url: base.appendingPathComponent("chat/completions"), key: "",
                         provider: provider, isFallback: false)
        default:
            return nil
        }
    }

    /// Adresse d'un serveur local compatible OpenAI (« http://localhost:11434/v1 »), sans « / » final ; nil si ce n'est
    /// pas une adresse http(s).
    public static func localBase(_ text: String) -> URL? {
        var trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasSuffix("/") { trimmed.removeLast() }
        guard let url = URL(string: trimmed), let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
              url.host?.isEmpty == false else { return nil }
        return url
    }

    /// Ordre automatique : DeepSeek, puis OpenAI (gpt-5.4-mini), puis le modèle du fournisseur vocal.
    static func automaticRoutes(_ speech: SpeechRequest) -> [Route] {
        var routes: [Route] = []
        if let key = speech.cleanupKey, !key.isEmpty {
            routes.append(Route(api: .deepSeekCleanup, model: CleanupModel.deepSeek, url: deepSeekURL, key: key, provider: "DeepSeek", isFallback: false))
        }
        if let key = speech.fallbackKey, !key.isEmpty {
            routes.append(Route(api: .openAICleanup, model: CleanupModel.openAIFallback, url: openAIURL, key: key, provider: "OpenAI", isFallback: !routes.isEmpty))
        } else if !speech.apiKey.isEmpty, routes.isEmpty || speech.provider == .xai {
            let xai = speech.provider == .xai
            routes.append(Route(
                api: xai ? .xaiCleanup : .openAICleanup,
                model: speech.provider.defaultCleanupModel,
                url: xai ? xaiURL : openAIURL,
                key: speech.apiKey,
                provider: speech.provider.displayName,
                isFallback: !routes.isEmpty
            ))
        }
        return routes
    }

    /// Délai d'un service de correction seul, puis de chacun quand un relais le suit.
    public static let singleRouteSeconds = 4.0
    public static let perRouteSeconds = 2.5
    /// Watchdog TTFT en streaming SSE lorsqu'un relais existe : bascule tôt au lieu d'attendre 2,5 s à l'aveugle.
    public static let ttftStallSeconds = 1.35
    /// Un modèle local charge ses poids au premier appel et calcule sur le Mac : plus de marge.
    public static let localRouteSeconds = 15.0

    /// La correction de cette dictée, en clair : services essayés dans l'ordre (« DeepSeek deepseek-flash ») et
    /// attente maximale avant d'insérer le texte brut (hors allongement des longues dictées).
    public static func plan(_ speech: SpeechRequest) -> (steps: [String], maxSeconds: Double) {
        let chain = Self.services(speech)
        let each = chain.count == 1 ? singleRouteSeconds : perRouteSeconds
        return (chain.map(\.label), each * Double(chain.count))
    }

    /// Les deux services au plus qu'une dictée essaie, dans l'ordre (Fournisseurs › Modèles, mots appris).
    public static func services(_ speech: SpeechRequest) -> [CleanupService] {
        routes(speech).prefix(2).map { CleanupService(provider: $0.provider, model: $0.model, isRelay: $0.isFallback) }
    }

    public static func clean(transcript: String, request: CorrectionRequest, speech: SpeechRequest, enabled: Bool) async -> CleanupOutcome {
        await clean(transcript: transcript, request: request, speech: speech, enabled: enabled,
                    transport: nil, streamTransport: liveStreamTransport)
    }

    /// Finition locale d'une correction réussie (complète ou reportée depuis le flux), sans nouvelle requête.
    /// L'anglais et le repli brut gardent leur comportement ; le ton détendu ne reçoit que le nettoyage de l'oral
    /// (élisions, « s'te plaît », « y'a », mots répétés).
    public static func completeWrittenGrammar(_ text: String, language: DictationLanguage, tone: DictationTone) -> String {
        let resolved = language == .auto ? TranscriptLanguage.guess(text) : language
        guard resolved == .french else { return text }
        // Toujours, ton détendu compris : « m'créer » → « me créer », « s'te plaît » → « s'il te plaît », « y'a » →
        // « y a », mots répétés retirés.
        // « s'te plaît » d'abord : l'élision écrirait sinon « se te plaît ».
        let expanded = WrittenGrammar.removeRepeatedWords(
            WrittenGrammar.expandOralElisions(WrittenGrammar.expandOralSpellings(text))
        )
        guard tone != .casual else { return expanded }
        return WrittenGrammar.joinAlternativeFragments(WrittenGrammar.completeImpersonalSubjects(expanded))
    }

    static func clean(transcript: String, request: CorrectionRequest, speech: SpeechRequest, enabled: Bool, transport: @escaping HTTPTransport) async -> CleanupOutcome {
        await clean(transcript: transcript, request: request, speech: speech, enabled: enabled,
                    transport: transport, streamTransport: nil)
    }

    static func clean(
        transcript: String,
        request: CorrectionRequest,
        speech: SpeechRequest,
        enabled: Bool,
        transport: HTTPTransport?,
        streamTransport: StreamTransport?
    ) async -> CleanupOutcome {
        if let selection = request.commandSelection {
            return await transform(selection: selection, request: request, speech: speech, enabled: enabled,
                                   transport: transport, streamTransport: streamTransport)
        }
        let original = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        let locallyFormatted = request.structureDictation ? DictationStructure.format(original) : original
        guard enabled, !original.isEmpty, !Task.isCancelled else { return CleanupOutcome(text: locallyFormatted) }
        let routes = Array(routes(speech).prefix(2))
        guard !routes.isEmpty else { return CleanupOutcome(text: locallyFormatted) }
        let requests = RequestLog()
        // Une longue dictée demande plus de jetons et plus de temps : la correction ne doit jamais la couper.
        let maxTokens = min(4_096, max(400, original.count / 2))
        let extraSeconds = Double(original.count) / 800
        let language = CorrectionPrompt.language(for: request)
        for (index, route) in routes.enumerated() {
            guard !Task.isCancelled else { break }
            let transition = fallback(for: index, routes: routes, speech: speech, stage: .correction)
            // Deux essais au plus : le texte brut reste inséré si aucun service ne répond à temps.
            let base = route.api == .localCleanup ? localRouteSeconds : routes.count == 1 ? singleRouteSeconds : perRouteSeconds
            let timeout = base + extraSeconds
            let hasNextFallback = index + 1 < routes.count && route.api != .localCleanup
            let ttftLimit = (streamTransport != nil && hasNextFallback) ? ttftStallSeconds : nil
            do {
                let reply = try await withTimeout(seconds: timeout) {
                    try await sendDispatch(
                        system: CorrectionPrompt.system(for: request),
                        user: CorrectionPrompt.userText(request),
                        route: route,
                        maxTokens: maxTokens,
                        includeReasoning: true,
                        language: language,
                        transport: transport,
                        streamTransport: streamTransport,
                        ttftTimeout: ttftLimit,
                        requests: requests,
                        fallback: transition,
                        requestTimeout: timeout
                    )
                }
                let fallback = index > 0 || route.isFallback ? route.provider : nil
                let corrected = CorrectionPrompt.dropEchoedHearings(
                    CorrectionPrompt.cleanModelOutput(reply.content, fallback: original),
                    hearings: request.localDivergences,
                    fallback: original
                )
                let faithful = FidelityGuard.check(
                    transcript: original,
                    corrected: corrected,
                    context: request.nearbyText,
                    dictionary: request.dictionary,
                    previousDictations: request.previousDictations + [
                        request.windowText,
                        request.textBeforeCursor.map { String($0.suffix(CorrectionRequest.cursorContextLimit)) }
                    ].compactMap { $0 },
                    alternative: request.alternativeTranscript,
                    otherHearings: request.localDivergences.map(\.local),
                    language: language,
                    keepRegister: request.tone != .polished
                )
                var failed = requests.events
                let usage = failed.popLast()
                let coherent = language == .french
                    ? ContinuationAgreement.reapply(in: faithful, after: request.textBeforeCursor)
                    : faithful
                // Le texte retenu, corrigé ou transcrit, prend le format des dates et des heures sans dépendre du modèle.
                let dated = DateTimeWriter.apply(coherent, format: request.dateFormat, english: language == .english)
                // Puis les montants, pourcentages, mesures et téléphones, au format choisi.
                let numbered = NumberWriter.apply(dated, format: request.numberFormat,
                                                  english: language == .english)
                let formatted = request.structureDictation ? DictationStructure.format(numbered) : numbered
                let settled = DictationStructure.collapseLoneItem(formatted, transcript: original)
                let finished = completeWrittenGrammar(settled, language: language, tone: request.tone)
                return CleanupOutcome(text: finished, usage: usage, failedUsages: failed, fallback: fallback)
            } catch {
                if isCancellation(error) { break }
                // Délai de Wispad dépassé : l'appel coupé compte comme « pas de réponse à temps ».
                if APIFailureCause.classify(error) == .timeout { requests.markTimedOut(api: route.api) }
            }
        }
        var failed = requests.events
        let last = failed.popLast()
        return CleanupOutcome(text: locallyFormatted, usage: last, failedUsages: failed)
    }

    /// Commande vocale sur une sélection : mêmes fournisseurs et mêmes relais que la correction, sans garde-fou de
    /// fidélité (c'est une réécriture voulue). Texte vide si personne ne répond : la sélection reste intacte.
    static func transform(selection: String, request: CorrectionRequest, speech: SpeechRequest, enabled: Bool, transport: @escaping HTTPTransport) async -> CleanupOutcome {
        await transform(selection: selection, request: request, speech: speech, enabled: enabled,
                        transport: transport, streamTransport: nil)
    }

    static func transform(
        selection: String,
        request: CorrectionRequest,
        speech: SpeechRequest,
        enabled: Bool,
        transport: HTTPTransport?,
        streamTransport: StreamTransport?
    ) async -> CleanupOutcome {
        guard enabled, !selection.isEmpty, !request.transcript.isEmpty, !Task.isCancelled else { return CleanupOutcome(text: "") }
        let routes = Array(routes(speech).prefix(2))
        guard !routes.isEmpty else { return CleanupOutcome(text: "") }
        let requests = RequestLog()
        let maxTokens = min(8_192, max(400, selection.count))
        let extraSeconds = Double(selection.count) / 400
        let language = CorrectionPrompt.language(for: request)
        for (index, route) in routes.enumerated() {
            guard !Task.isCancelled else { break }
            let transition = fallback(for: index, routes: routes, speech: speech, stage: .correction)
            let base = route.api == .localCleanup ? localRouteSeconds : (routes.count == 1 ? singleRouteSeconds : perRouteSeconds)
            let timeout = base * 2 + extraSeconds
            let hasNextFallback = index + 1 < routes.count && route.api != .localCleanup
            let ttftLimit = (streamTransport != nil && hasNextFallback) ? ttftStallSeconds : nil
            do {
                let reply = try await withTimeout(seconds: timeout) {
                    try await sendDispatch(
                        system: CorrectionPrompt.system(for: request),
                        user: CorrectionPrompt.userText(request),
                        route: route,
                        maxTokens: maxTokens,
                        includeReasoning: true,
                        language: language,
                        transport: transport,
                        streamTransport: streamTransport,
                        ttftTimeout: ttftLimit,
                        requests: requests,
                        fallback: transition,
                        requestTimeout: timeout
                    )
                }
                let text = CorrectionPrompt.cleanModelOutput(reply.content, fallback: selection)
                var failed = requests.events
                let usage = failed.popLast()
                return CleanupOutcome(text: text, usage: usage, failedUsages: failed, fallback: index > 0 || route.isFallback ? route.provider : nil)
            } catch {
                if isCancellation(error) { break }
                // Délai de Wispad dépassé : l'appel coupé compte comme « pas de réponse à temps ».
                if APIFailureCause.classify(error) == .timeout { requests.markTimedOut(api: route.api) }
            }
        }
        var failed = requests.events
        let last = failed.popLast()
        return CleanupOutcome(text: "", usage: last, failedUsages: failed)
    }

    /// La transition appartient à l'appel du relais, qu'il réussisse ou échoue.
    /// Sans clé principale configurée, le premier fournisseur disponible reste la route normale.
    static func fallback(for index: Int, routes: [Route], speech: SpeechRequest, stage: FallbackStage) -> APIFallback? {
        if index > 0 {
            return APIFallback(fromAPI: routes[index - 1].api, stage: stage, reason: .requestFailed)
        }
        if speech.cleanupPrimaryDown, !(speech.cleanupKey ?? "").isEmpty,
           routes[index].isFallback, routes[index].api != .deepSeekCleanup {
            return APIFallback(fromAPI: .deepSeekCleanup, stage: stage, reason: .servicePaused)
        }
        return nil
    }

    static func isCancellation(_ error: Error) -> Bool {
        Task.isCancelled || error is CancellationError || (error as? URLError)?.code == .cancelled
    }

    static func event(route: Route, started: Date, tokens: TokenUsage?, succeeded: Bool? = nil, fallback: APIFallback? = nil) -> UsageEvent {
        let latency = Int(Date().timeIntervalSince(started) * 1_000)
        let succeeded = succeeded ?? (tokens != nil)
        return UsageEvent(
            createdAt: started,
            api: route.api,
            model: route.model,
            tokens: tokens ?? TokenUsage(),
            // Un modèle local ne coûte rien.
            costUSD: route.api == .localCleanup ? 0 : tokens.flatMap { Pricing.tokenCost(model: route.model, tokens: $0, at: started) },
            latencyMs: latency,
            succeeded: succeeded,
            fallback: fallback
        )
    }

    struct Reply: Sendable {
        var content: String
        var tokens: TokenUsage?
    }

    private enum ResponseError: Error {
        case status(Int, requestID: String)
    }

    private final class StreamAttemptState: @unchecked Sendable {
        private let lock = NSLock()
        private var arrived = false
        private var latestTokens: TokenUsage?

        func markArrived() { lock.withLock { arrived = true } }
        var hasArrived: Bool { lock.withLock { arrived } }
        func setTokens(_ tokens: TokenUsage) { lock.withLock { latestTokens = tokens } }
        var tokens: TokenUsage? { lock.withLock { latestTokens } }
    }

    static func send(system: String, user: String, route: Route, maxTokens: Int, includeReasoning: Bool, allowTruncated: Bool = false,
                     language: DictationLanguage = .auto,
                     transport: @escaping HTTPTransport = httpTransport, requests: RequestLog = RequestLog(), fallback: APIFallback? = nil,
                     requestTimeout: TimeInterval = 8) async throws -> Reply {
        try await sendDispatch(
            system: system, user: user, route: route, maxTokens: maxTokens, includeReasoning: includeReasoning,
            allowTruncated: allowTruncated, language: language, transport: transport, streamTransport: nil,
            ttftTimeout: nil, requests: requests, fallback: fallback, requestTimeout: requestTimeout
        )
    }

    private static func sendDispatch(
        system: String, user: String, route: Route, maxTokens: Int, includeReasoning: Bool, allowTruncated: Bool = false,
        language: DictationLanguage, transport: HTTPTransport?, streamTransport: StreamTransport?, ttftTimeout: Double?,
        requests: RequestLog, fallback: APIFallback?, requestTimeout: TimeInterval
    ) async throws -> Reply {
        // Chez Claude, la réflexion se paie sur `max_tokens` : sans son réglage, un compte-rendu de réunion
        // pourrait sortir tronqué. Il part donc toujours ; le nouvel essai sans lui reste possible sur un refus.
        let effort = includeReasoning || route.api == .anthropicCleanup
            ? TextModelCatalog.reasoningEffort(api: route.api, model: route.model) : nil
        do {
            if let streamTransport {
                return try await sendStreamingAttempt(
                    system: system, user: user, route: route, maxTokens: maxTokens, reasoningEffort: effort,
                    allowTruncated: allowTruncated, language: language, streamTransport: streamTransport,
                    ttftTimeout: ttftTimeout, requests: requests, fallback: fallback, requestTimeout: requestTimeout
                )
            }
            return try await sendAttempt(
                system: system, user: user, route: route, maxTokens: maxTokens, reasoningEffort: effort,
                allowTruncated: allowTruncated, language: language, transport: transport ?? httpTransport,
                requests: requests, fallback: fallback, requestTimeout: requestTimeout
            )
        } catch ResponseError.status(400, let requestID) where effort != nil {
            // Compatibilité : un seul nouvel essai, uniquement si le paramètre envoyé peut être retiré.
            // Les deux tentatives gardent la même attribution de relais et leur propre usage.
            if let streamTransport {
                return try await sendStreamingAttempt(
                    system: system, user: user, route: route, maxTokens: maxTokens, reasoningEffort: nil,
                    allowTruncated: allowTruncated, language: language, streamTransport: streamTransport,
                    ttftTimeout: ttftTimeout, requests: requests, fallback: fallback, requestTimeout: requestTimeout, retryOf: requestID
                )
            }
            return try await sendAttempt(
                system: system, user: user, route: route, maxTokens: maxTokens, reasoningEffort: nil,
                allowTruncated: allowTruncated, language: language, transport: transport ?? httpTransport,
                requests: requests, fallback: fallback, requestTimeout: requestTimeout, retryOf: requestID
            )
        }
    }

    private static func buildChatRequest(
        system: String, user: String, route: Route, maxTokens: Int, reasoningEffort: String?,
        language: DictationLanguage, stream: Bool, requestTimeout: TimeInterval
    ) throws -> URLRequest {
        if route.api == .anthropicCleanup {
            var http = URLRequest(url: route.url)
            http.httpMethod = "POST"
            http.setValue("Bearer \(route.key)", forHTTPHeaderField: "Authorization")
            http.setValue("application/json", forHTTPHeaderField: "Content-Type")
            AnthropicAPI.prepare(&http)
            http.httpBody = try JSONSerialization.data(withJSONObject: AnthropicAPI.body(
                system: system, user: user, model: route.model, maxTokens: maxTokens, thinking: reasoningEffort, stream: stream
            ))
            http.timeoutInterval = requestTimeout
            return http
        }
        var body: [String: Any] = [
            "model": route.model,
            "messages": [
                ["role": "system", "content": system],
                ["role": "user", "content": user]
            ]
        ]
        switch route.api {
        case .deepSeekCleanup:
            body["max_tokens"] = maxTokens
            body["temperature"] = 0
            body["thinking"] = ["type": "disabled"]
        case .localCleanup:
            body["max_tokens"] = maxTokens
            body["temperature"] = 0
        case .xaiCleanup:
            body["max_tokens"] = maxTokens
            body["temperature"] = 0
            if let effort = reasoningEffort {
                body["reasoning_effort"] = effort
            }
        default:
            body["max_completion_tokens"] = maxTokens
            if let effort = reasoningEffort {
                body["reasoning_effort"] = effort
            }
        }
        if stream {
            body["stream"] = true
            if route.api != .localCleanup {
                body["stream_options"] = ["include_usage": true]
            }
        }
        var http = URLRequest(url: route.url)
        http.httpMethod = "POST"
        if !route.key.isEmpty {
            http.setValue("Bearer \(route.key)", forHTTPHeaderField: "Authorization")
        }
        if route.api == .xaiCleanup {
            http.setValue(grokConversationID(api: route.api, model: route.model, language: language),
                          forHTTPHeaderField: "x-grok-conv-id")
        }
        http.setValue("application/json", forHTTPHeaderField: "Content-Type")
        http.httpBody = try JSONSerialization.data(withJSONObject: body)
        http.timeoutInterval = requestTimeout
        return http
    }

    private static func sendAttempt(system: String, user: String, route: Route, maxTokens: Int, reasoningEffort: String?, allowTruncated: Bool,
                                    language: DictationLanguage, transport: @escaping HTTPTransport, requests: RequestLog, fallback: APIFallback?,
                                    requestTimeout: TimeInterval, retryOf: String? = nil) async throws -> Reply {
        try Task.checkCancellation()
        let http = try buildChatRequest(system: system, user: user, route: route, maxTokens: maxTokens,
                                        reasoningEffort: reasoningEffort, language: language, stream: false,
                                        requestTimeout: requestTimeout)
        try Task.checkCancellation()
        let id = requests.begin(route: route, fallback: fallback, retryOf: retryOf)
        var tokens: TokenUsage?
        do {
            let (data, response) = try await transport(http)
            let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            if route.api == .anthropicCleanup {
                let reply = AnthropicAPI.reply(object)
                tokens = reply.tokens
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                guard (200..<300).contains(status) else { throw ResponseError.status(status, requestID: id) }
                // Refus du modèle : rien à coller, le relais prend la dictée.
                guard let content = reply.text, reply.stopReason != "refusal" else {
                    throw SpeechError.failure(.badResponse, "Réponse de correction vide")
                }
                if !allowTruncated, reply.stopReason == "max_tokens" {
                    throw SpeechError.failure(.badResponse, "Correction tronquée")
                }
                requests.finish(id: id, route: route, tokens: tokens, succeeded: true)
                return Reply(content: content, tokens: tokens)
            }
            // L'usage est valide même quand le texte est tronqué, invalide ou refusé.
            tokens = TokenUsage.parse(object?["usage"] as? [String: Any])
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard (200..<300).contains(status) else { throw ResponseError.status(status, requestID: id) }
            guard let choices = object?["choices"] as? [[String: Any]],
                  let message = choices.first?["message"] as? [String: Any],
                  let content = message["content"] as? String else {
                throw SpeechError.failure(.badResponse, "Réponse de correction vide")
            }
            // Réponse coupée faute de jetons : la garder ferait perdre la fin de la dictée.
            if !allowTruncated, choices.first?["finish_reason"] as? String == "length" {
                throw SpeechError.failure(.badResponse, "Correction tronquée")
            }
            requests.finish(id: id, route: route, tokens: tokens, succeeded: true)
            return Reply(content: content, tokens: tokens)
        } catch {
            let cause: APIFailureCause
            if case ResponseError.status(let code, _) = error { cause = APIFailureCause.status(code) } else { cause = APIFailureCause.classify(error) }
            requests.finish(id: id, route: route, tokens: tokens, succeeded: false, cause: cause)
            throw error
        }
    }

    private static func sendStreamingAttempt(
        system: String, user: String, route: Route, maxTokens: Int, reasoningEffort: String?, allowTruncated: Bool,
        language: DictationLanguage, streamTransport: @escaping StreamTransport, ttftTimeout: Double?,
        requests: RequestLog, fallback: APIFallback?, requestTimeout: TimeInterval, retryOf: String? = nil
    ) async throws -> Reply {
        try Task.checkCancellation()
        let http = try buildChatRequest(system: system, user: user, route: route, maxTokens: maxTokens,
                                        reasoningEffort: reasoningEffort, language: language, stream: true,
                                        requestTimeout: requestTimeout)
        try Task.checkCancellation()
        let id = requests.begin(route: route, fallback: fallback, retryOf: retryOf)
        let state = StreamAttemptState()
        do {
            let reply: Reply = try await withThrowingTaskGroup(of: Reply?.self) { group in
                group.addTask {
                    let (lines, response) = try await streamTransport(http)
                    let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                    guard (200..<300).contains(status) else {
                        state.markArrived()
                        var rawError = ""
                        for try await line in lines {
                            rawError += line
                            if rawError.count > 65_536 { break }
                        }
                        if let obj = (try? JSONSerialization.jsonObject(with: Data(rawError.utf8))) as? [String: Any],
                           let parsed = TokenUsage.parse(obj["usage"] as? [String: Any]) {
                            state.setTokens(parsed)
                        }
                        throw ResponseError.status(status, requestID: id)
                    }
                    if route.api == .anthropicCleanup {
                        return try await readAnthropicStream(lines, state: state, allowTruncated: allowTruncated)
                    }
                    var assembled = ""
                    var finishReason: String?
                    var sawContent = false
                    for try await rawLine in lines {
                        try Task.checkCancellation()
                        let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard trimmed.hasPrefix("data:") else { continue }
                        let payload = trimmed.dropFirst(5).trimmingCharacters(in: .whitespaces)
                        if payload == "[DONE]" { break }
                        guard let data = payload.data(using: .utf8),
                              let chunk = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { continue }
                        if let parsed = TokenUsage.parse(chunk["usage"] as? [String: Any]) {
                            state.setTokens(parsed)
                        }
                        if let choices = chunk["choices"] as? [[String: Any]], let first = choices.first {
                            if let reason = first["finish_reason"] as? String, !reason.isEmpty {
                                finishReason = reason
                                state.markArrived()
                            }
                            let delta = first["delta"] as? [String: Any]
                            let message = first["message"] as? [String: Any]
                            if let piece = (delta?["content"] as? String) ?? (message?["content"] as? String) {
                                if !piece.isEmpty {
                                    state.markArrived()
                                    assembled += piece
                                }
                                sawContent = true
                            } else if let reasoning = delta?["reasoning_content"] as? String, !reasoning.isEmpty {
                                state.markArrived()
                            }
                        }
                    }
                    let finalTokens = state.tokens
                    guard sawContent else {
                        throw SpeechError.failure(.badResponse, "Réponse de correction vide")
                    }
                    if !allowTruncated, finishReason == "length" {
                        throw SpeechError.failure(.badResponse, "Correction tronquée")
                    }
                    return Reply(content: assembled, tokens: finalTokens)
                }
                if let ttftTimeout, ttftTimeout > 0 {
                    group.addTask {
                        try await Task.sleep(nanoseconds: UInt64(ttftTimeout * 1_000_000_000))
                        guard !state.hasArrived else { return nil }
                        throw SpeechError.failure(.timeout, "Délai du premier jeton dépassé")
                    }
                }
                while let result = try await group.next() {
                    if let completed = result {
                        group.cancelAll()
                        return completed
                    }
                }
                throw SpeechError.failure(.badResponse, "Réponse de correction vide")
            }
            requests.finish(id: id, route: route, tokens: reply.tokens, succeeded: true)
            return reply
        } catch {
            let cause: APIFailureCause
            if case ResponseError.status(let code, _) = error { cause = APIFailureCause.status(code) } else { cause = APIFailureCause.classify(error) }
            requests.finish(id: id, route: route, tokens: state.tokens, succeeded: false, cause: cause)
            throw error
        }
    }

    /// Flux de l'API Messages : le texte arrive en « text_delta », l'entrée dans « message_start », la sortie et la
    /// raison d'arrêt dans « message_delta ». Une réflexion compte comme un premier jeton : le modèle répond.
    private static func readAnthropicStream<Lines: AsyncSequence>(
        _ lines: Lines, state: StreamAttemptState, allowTruncated: Bool
    ) async throws -> Reply where Lines.Element == String {
        var assembled = ""
        var stopReason: String?
        var sawText = false
        var input: Int?, cacheRead = 0, cacheWrite = 0, output = 0
        for try await rawLine in lines {
            try Task.checkCancellation()
            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.hasPrefix("data:") else { continue }
            let payload = trimmed.dropFirst(5).trimmingCharacters(in: .whitespaces)
            guard let data = payload.data(using: .utf8),
                  let chunk = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { continue }
            var finished = false
            for event in AnthropicAPI.event(chunk) {
                switch event {
                case .text(let piece):
                    state.markArrived()
                    assembled += piece
                    sawText = true
                case .thinking:
                    state.markArrived()
                case .stop(let reason):
                    state.markArrived()
                    stopReason = reason
                case .usage(let newInput, let read, let write, let out):
                    if let newInput { input = newInput }
                    if let read { cacheRead = read }
                    if let write { cacheWrite = write }
                    if let out { output = out }
                    if let input {
                        // Écriture en cache comptée au tarif d'entrée, comme dans `TokenUsage.parseAnthropic`.
                        state.setTokens(TokenUsage(input: input, cachedInput: cacheRead, output: output)
                            .adding(TokenUsage(input: cacheWrite)))
                    }
                case .error(let type):
                    let cause: APIFailureCause
                    switch type {
                    case "overloaded_error", "api_error": cause = .serverError
                    case "rate_limit_error": cause = .rateLimited
                    default: cause = .refused
                    }
                    throw SpeechError.failure(cause, "Erreur du flux Anthropic : \(type)")
                case .done:
                    finished = true
                }
            }
            if finished { break }
        }
        if stopReason == "refusal" {
            throw SpeechError.failure(.badResponse, "Correction refusée par le modèle")
        }
        guard sawText else { throw SpeechError.failure(.badResponse, "Réponse de correction vide") }
        if !allowTruncated, stopReason == "max_tokens" {
            throw SpeechError.failure(.badResponse, "Correction tronquée")
        }
        return Reply(content: assembled, tokens: state.tokens)
    }

    static func withTimeout<T: Sendable>(
        seconds: Double,
        operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask { try await operation() }
            group.addTask {
                try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                throw SpeechError.failure(.timeout, "Correction trop lente")
            }
            guard let value = try await group.next() else {
                throw SpeechError.message("Correction vide")
            }
            group.cancelAll()
            return value
        }
    }
}

private extension Data {
    mutating func appendUTF8(_ string: String) {
        append(contentsOf: string.utf8)
    }
}
