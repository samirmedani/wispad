import Foundation
import os
import WispadCore

/// Une dictée transcrite sur le Mac, pendant qu'on parle. Chaque pause fait transcrire la fenêtre en cours ; à la fin, il
/// ne reste que les derniers mots, ou rien.
///
/// `append` se fait sur le fil du micro et ne bloque pas. Le calcul tourne sur la file du moteur, un à la fois : une
/// demande plus récente remplace celle qui attend, et interrompt celle qui tourne si elle ne sert plus.
public final class LocalTranscriber: @unchecked Sendable {
    /// Le niveau se lit par tranches de 20 ms, quelle que soit la taille des paquets.
    private static let frame = 320
    /// Silence ajouté de part et d'autre de chaque extrait. On parle souvent dès l'appui et on relâche sur le dernier
    /// mot : sans cette marge, le modèle se trompe sur ces mots-là (3,0 % d'erreurs contre 2,2 %).
    private static let margin = 0.5

    private struct State {
        var windows: SpeechWindows
        var meter = LevelMeter()
        /// Son qui peut encore servir ; `dropped` : échantillons figés, déjà oubliés, qui le précédaient.
        var samples: [Int16] = []
        var dropped = 0
        var received: Int { dropped + samples.count }
        /// Phrases figées, puis texte de la fenêtre en cours.
        var frozen: [String] = []
        var current = ""
        /// Silences après les phrases figées, puis après celles de la fenêtre en cours.
        var frozenPauses: [SpokenPauses.Mark] = []
        var currentPauses: [SpokenPauses.Mark] = []
        var frozenWords = 0
        /// Demande en attente, demande en cours. Chaque numéro n'est rendu qu'une fois.
        var waiting: Range<Int>?
        var running: (range: Range<Int>, id: Int)?
        var serial = 0
        var scheduled = false
        var closing = false
        var cancelled = false
        var failure: Error?
        var end: CheckedContinuation<String, Error>?
    }

    private let state: OSAllocatedUnfairLock<State>
    private let recognizer: any SpeechRecognizing
    private let queue: DispatchQueue
    private let language: String?
    private let likelyLanguage: String?

    /// Texte entendu jusqu'ici ; `settled` : tout ce qui a été dit est écrit (la personne marque une pause).
    public var onText: (@Sendable (_ text: String, _ settled: Bool) -> Void)?

    /// - Parameters:
    ///   - language: langue choisie, ou nil pour la deviner.
    ///   - likelyLanguage: langue de la personne, donnée au modèle quand l'extrait est trop court pour deviner.
    public init(recognizer: any SpeechRecognizing, queue: DispatchQueue, language: String?, likelyLanguage: String? = nil,
                limits: SpeechWindows.Limits = .init()) {
        self.recognizer = recognizer
        self.queue = queue
        self.language = language
        self.likelyLanguage = likelyLanguage
        var state = State(windows: SpeechWindows(limits: limits))
        state.samples.reserveCapacity(16_000 * 30)
        self.state = OSAllocatedUnfairLock(initialState: state)
    }

    /// PCM 16 bits mono à 16 kHz.
    public func append(_ pcm: Data) {
        let count = pcm.count / 2
        guard count > 0 else { return }
        let schedule = state.withLock { state -> Bool in
            guard !state.closing, !state.cancelled else { return false }
            pcm.withUnsafeBytes { raw in
                for index in 0..<count {
                    state.samples.append(Int16(littleEndian: raw.loadUnaligned(fromByteOffset: index * 2, as: Int16.self)))
                }
            }
            var window: Range<Int>?
            while state.received - state.windows.total >= Self.frame { window = Self.listen(Self.frame, in: &state) ?? window }
            return window.map { Self.request($0, in: &state) } ?? false
        }
        if schedule { queue.async { self.work() } }
    }

    private static func listen(_ count: Int, in state: inout State) -> Range<Int>? {
        let start = state.windows.total - state.dropped
        let level = state.samples.withUnsafeBufferPointer { state.meter.rms(UnsafeBufferPointer(rebasing: $0[start..<(start + count)])) }
        return state.windows.note(count: count, rms: level)
    }

    /// Fin de la dictée : le texte entier. Rien à attendre si la dernière pause a déjà tout couvert.
    public func finish() async throws -> String {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                enum Next { case answer(Result<String, Error>), schedule, wait }
                let next = state.withLock { state -> Next in
                    if state.cancelled { return .answer(.failure(CancellationError())) }
                    state.closing = true
                    let rest = state.received - state.windows.total
                    let paused = rest > 0 ? Self.listen(rest, in: &state) : nil
                    if let window = state.windows.close() ?? paused {
                        state.end = continuation
                        return Self.request(window, in: &state) ? .schedule : .wait
                    }
                    guard state.waiting == nil, state.running == nil else {
                        state.end = continuation
                        return .wait
                    }
                    return .answer(Self.outcome(state))
                }
                switch next {
                case .answer(let result): continuation.resume(with: result)
                case .schedule: queue.async { self.work() }
                case .wait: break
                }
            }
        } onCancel: {
            self.cancel()
        }
    }

    public func cancel() {
        let end = state.withLock { state -> CheckedContinuation<String, Error>? in
            state.cancelled = true
            state.waiting = nil
            state.samples.removeAll()
            defer { state.end = nil }
            return state.end
        }
        end?.resume(throwing: CancellationError())
    }

    /// Range la demande ; vrai s'il faut réveiller la file.
    private static func request(_ window: Range<Int>, in state: inout State) -> Bool {
        state.waiting = window
        guard !state.scheduled else { return false }
        state.scheduled = true
        return true
    }

    private func work() {
        while let (id, window, samples) = next() {
            let seconds = Double(window.count) / SpeechWindows.sampleRate
            let language = language ?? (seconds < VoiceModel.languageGuessSeconds ? likelyLanguage : nil)
            let result = Result {
                try recognizer.transcribe(samples, language: language) { [state] in
                    state.withLock { $0.cancelled || Self.supersedes($0, id: id) }
                }.shifted(by: -Self.margin)
            }
            deliver(result, window: window, id: id)
        }
    }

    private func next() -> (Int, Range<Int>, [Float])? {
        state.withLock { state in
            guard !state.cancelled, let window = state.waiting, window.lowerBound >= state.dropped, window.upperBound <= state.received else {
                state.scheduled = false
                state.running = nil
                return nil
            }
            state.waiting = nil
            state.serial += 1
            state.running = (window, state.serial)
            let silence = [Float](repeating: 0, count: Int(Self.margin * SpeechWindows.sampleRate))
            return (state.serial, window, silence + state.samples[(window.lowerBound - state.dropped)..<(window.upperBound - state.dropped)].map { Float($0) / 32_768 } + silence)
        }
    }

    /// Une demande plus récente reprend tout ce que calcule celle qui tourne : autant l'arrêter. Sauf si la fenêtre est
    /// assez longue pour être figée : son résultat raccourcira la suivante.
    private static func supersedes(_ state: State, id: Int) -> Bool {
        guard let running = state.running, running.id == id, state.waiting != nil else { return false }
        return Double(running.range.count) / SpeechWindows.sampleRate < state.windows.limits.freeze
    }

    private func deliver(_ result: Result<Heard, Error>, window: Range<Int>, id: Int) {
        let pauses = (try? result.get()).map(SpeechWindows.pauses) ?? []
        let (end, outcome, heard): (CheckedContinuation<String, Error>?, Result<String, Error>, (String, Bool)?) = state.withLock { state in
            guard !state.cancelled else { return (nil, .failure(CancellationError()), nil) }
            state.running = nil
            var heard: (String, Bool)?
            switch result {
            case .success(let said):
                state.failure = nil
                state.current = said.text
                state.currentPauses = pauses
                if let cut = state.windows.split(said, window: window) {
                    state.frozen.append(cut.done)
                    state.current = cut.rest
                    Self.freezePauses(words: SpokenPauses.words(in: cut.done).count, in: &state)
                    state.windows.freeze(at: cut.at)
                    Self.forget(before: cut.at, in: &state)
                    // Une demande déjà rangée partait de l'ancienne fenêtre : elle repart de la nouvelle.
                    if let waiting = state.waiting, waiting.upperBound > cut.at {
                        state.waiting = max(waiting.lowerBound, cut.at)..<waiting.upperBound
                    }
                }
                heard = (Self.text(state), state.waiting == nil && (state.windows.lastSound ?? 0) <= window.upperBound)
            case .failure(VoiceRuntimeError.cancelled):
                break
            case .failure(let error):
                state.failure = error
            }
            guard state.closing, state.waiting == nil else { return (nil, .success(""), heard) }
            defer { state.end = nil }
            return (state.end, Self.outcome(state), heard)
        }
        if let heard { onText?(heard.0, heard.1) }
        end?.resume(with: outcome)
    }

    /// Les silences d'une phrase figée le sont aussi ; ceux d'après se comptent depuis la nouvelle fenêtre.
    private static func freezePauses(words: Int, in state: inout State) {
        state.frozenPauses += state.currentPauses.filter { $0.words <= words }.map { .init(words: $0.words + state.frozenWords, seconds: $0.seconds) }
        state.currentPauses = state.currentPauses.filter { $0.words > words }.map { .init(words: $0.words - words, seconds: $0.seconds) }
        state.frozenWords += words
    }

    /// Silences entre les phrases du texte entendu jusqu'ici.
    public var pauses: SpokenPauses {
        state.withLock { state in
            SpokenPauses(heard: Self.text(state), marks: state.frozenPauses + state.currentPauses.map { .init(words: $0.words + state.frozenWords, seconds: $0.seconds) })
        }
    }

    /// Une phrase figée ne sera plus jamais écoutée : une longue dictée ne garde en mémoire que sa dernière minute.
    private static func forget(before sample: Int, in state: inout State) {
        guard sample - state.dropped >= Int(30 * SpeechWindows.sampleRate) else { return }
        state.samples.removeFirst(sample - state.dropped)
        state.dropped = sample
    }

    private static func outcome(_ state: State) -> Result<String, Error> {
        if let failure = state.failure { return .failure(failure) }
        return .success(text(state))
    }

    private static func text(_ state: State) -> String {
        (state.frozen + [state.current]).filter { !$0.isEmpty }.joined(separator: " ")
    }
}

extension LocalTranscriber {
    /// Un enregistrement entier, déjà fini. Rien ne presse : le modèle écoute de longs passages, une seule fois chacun.
    public static func transcribe(pcm: Data, recognizer: any SpeechRecognizing, queue: DispatchQueue, language: String?,
                                  likelyLanguage: String? = nil) async throws -> String {
        var limits = SpeechWindows.Limits()
        limits.worthListening = 12
        let transcriber = LocalTranscriber(recognizer: recognizer, queue: queue, language: language,
                                           likelyLanguage: likelyLanguage, limits: limits)
        let packet = 2 * Int(SpeechWindows.sampleRate)
        var offset = pcm.startIndex
        while offset < pcm.endIndex {
            try Task.checkCancellation()
            let end = min(offset + packet, pcm.endIndex)
            transcriber.append(pcm[offset..<end])
            // Chaque passage est fini avant de lire la suite : une phrase figée raccourcit le suivant.
            await withCheckedContinuation { done in queue.async { done.resume() } }
            offset = end
        }
        return try await transcriber.finish()
    }
}

private extension Heard {
    func shifted(by seconds: Double) -> Heard {
        Heard(text: text, words: words.map { Word($0.text, start: max(0, $0.start + seconds), end: max(0, $0.end + seconds)) })
    }
}
