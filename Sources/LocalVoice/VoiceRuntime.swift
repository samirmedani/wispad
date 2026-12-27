import CTranscribe
import Foundation
import os

/// Ce que le modèle a entendu dans un extrait, avec la place de chaque mot.
public struct Heard: Equatable, Sendable {
    public struct Word: Equatable, Sendable {
        public var text: String
        /// Secondes depuis le début de l'extrait.
        public var start: Double
        public var end: Double

        public init(_ text: String, start: Double, end: Double) {
            self.text = text
            self.start = start
            self.end = end
        }
    }

    public var text: String
    public var words: [Word]

    public init(text: String, words: [Word] = []) {
        self.text = text
        self.words = words
    }
}

/// Transcrit un morceau de parole. Un seul appel à la fois ; l'appelant choisit la file.
public protocol SpeechRecognizing: AnyObject, Sendable {
    /// - Parameters:
    ///   - samples: mono, 16 kHz, entre -1 et 1.
    ///   - language: code ISO 639-1, ou nil pour la deviner.
    ///   - isCancelled: relu pendant le calcul ; vrai : l'appel s'arrête et lève `VoiceRuntimeError.cancelled`.
    func transcribe(_ samples: [Float], language: String?, isCancelled: @escaping @Sendable () -> Bool) throws -> Heard
}

public enum VoiceRuntimeError: Error, Equatable, Sendable {
    /// Fichier absent, abîmé ou d'un format inconnu : à télécharger de nouveau.
    case unusableModel(String)
    case cancelled
    case failed(String)
}

/// Le moteur transcribe.cpp et son modèle, gardés en mémoire d'une dictée à l'autre. Les poids sont lus dans le fichier
/// par macOS, qui peut reprendre cette mémoire quand une autre app en a besoin.
public final class VoiceRuntime: SpeechRecognizing, @unchecked Sendable {
    /// Version attendue de la bibliothèque : son interface n'est pas encore figée d'une version à l'autre.
    static let libraryVersion = "0.6.0"

    private struct Handles {
        let model: OpaquePointer
        let session: OpaquePointer
    }

    /// nil une fois fermé. Lu et écrit seulement sous `lock` : la bibliothèque n'accepte qu'un calcul à la fois.
    private var handles: Handles?
    private let lock = NSLock()
    private let closing = OSAllocatedUnfairLock(initialState: false)

    private static let silenceLibrary: Void = {
        // Lu une fois, quand la bibliothèque découvre la carte graphique. Sans lui, un fil se réveille 200 fois par seconde tant
        // que Wispad est ouvert, même modèle fermé, pour garder ses poids en mémoire vive : 0,3 % du processeur, contre 15 ms de
        // moins au réveil (26 décembre 2026).
        setenv("GGML_METAL_NO_RESIDENCY", "1", 1)
        // Ses messages techniques n'ont rien à faire dans la console, et ne doivent jamais y porter de texte.
        transcribe_log_set({ _, _, _ in }, nil)
    }()

    public init(modelAt url: URL) throws {
        _ = Self.silenceLibrary
        guard OpenModels.shared.enter() else { throw VoiceRuntimeError.cancelled }
        var isOpen = false
        defer { if !isOpen { OpenModels.shared.leave() } }
        let version = String(cString: transcribe_version())
        guard version.hasPrefix(Self.libraryVersion) else {
            throw VoiceRuntimeError.failed("bibliothèque \(version), \(Self.libraryVersion) attendue")
        }
        var parameters = transcribe_model_load_params()
        transcribe_model_load_params_init(&parameters)
        var model: OpaquePointer?
        let status = transcribe_model_load_file(url.path, &parameters, &model)
        guard status == TRANSCRIBE_OK, let model else {
            throw VoiceRuntimeError.unusableModel(Self.describe(status))
        }
        var sessionParameters = transcribe_session_params()
        transcribe_session_params_init(&sessionParameters)
        var session: OpaquePointer?
        let opened = transcribe_session_init(model, &sessionParameters, &session)
        guard opened == TRANSCRIBE_OK, let session else {
            transcribe_model_free(model)
            throw VoiceRuntimeError.failed(Self.describe(opened))
        }
        // Après l'ouverture : ce qui est inscrit en dernier passe en premier, avant que la bibliothèque ne rende la carte graphique.
        _ = Self.closeAtExit
        guard OpenModels.shared.register(ObjectIdentifier(self), close: { [weak self] in self?.close() }) else {
            transcribe_session_free(session)
            transcribe_model_free(model)
            throw VoiceRuntimeError.cancelled
        }
        handles = Handles(model: model, session: session)
        isOpen = true
    }

    deinit { close() }

    /// Rend la mémoire. Un calcul en cours s'arrête ; les suivants échouent.
    public func close() {
        closing.withLock { $0 = true }
        lock.lock()
        defer { lock.unlock() }
        guard let handles else { return }
        self.handles = nil
        transcribe_session_free(handles.session)
        transcribe_model_free(handles.model)
        OpenModels.shared.leave(ObjectIdentifier(self))
    }

    private static let closeAtExit: Void = { atexit { OpenModels.shared.end() } }()

    /// Prépare la carte graphique avant même que le modèle soit là. La toute première fois, puis après une mise à jour de
    /// macOS ou du moteur, macOS traduit ses programmes : 7 secondes sur un M1 Pro. Il les garde ensuite (20 ms).
    public static func prepareGraphics() {
        _ = silenceLibrary
        _ = transcribe_device_count()
    }

    /// Un premier calcul termine cette préparation avec le modèle ouvert.
    public func warmUp() {
        var seed: UInt32 = 1
        let breath = (0..<16_000).map { _ -> Float in
            seed = seed &* 1_664_525 &+ 1_013_904_223
            return (Float(seed >> 16) / 65_535 - 0.5) * 0.002
        }
        _ = try? transcribe(breath, language: "fr", isCancelled: { false })
    }

    public func transcribe(_ samples: [Float], language: String?, isCancelled: @escaping @Sendable () -> Bool) throws -> Heard {
        lock.lock()
        defer { lock.unlock() }
        guard let session = handles?.session else { throw VoiceRuntimeError.cancelled }
        let stop = StopQuestion { [closing] in closing.withLock { $0 } || isCancelled() }
        transcribe_set_abort_callback(session, { context in
            context.map { Unmanaged<StopQuestion>.fromOpaque($0).takeUnretainedValue().ask() } ?? false
        }, Unmanaged.passUnretained(stop).toOpaque())
        defer { transcribe_set_abort_callback(session, nil, nil) }

        var parameters = transcribe_run_params()
        transcribe_run_params_init(&parameters)
        // La place des mots permet de figer une phrase finie sans couper la suivante. Elle ne coûte rien de mesurable.
        parameters.timestamps = TRANSCRIBE_TIMESTAMPS_WORD
        // Sans les « euh » ni les mots bégayés : le texte se colle tel quel.
        parameters.transcript_style = TRANSCRIBE_TRANSCRIPT_STYLE_CLEAN
        let status = withExtendedLifetime(stop) {
            Self.withCString(language) { code in
                parameters.language = code
                return samples.withUnsafeBufferPointer {
                    transcribe_run(session, $0.baseAddress, Int32($0.count), &parameters)
                }
            }
        }
        switch status {
        case TRANSCRIBE_OK, TRANSCRIBE_ERR_OUTPUT_TRUNCATED, TRANSCRIBE_ERR_OUTPUT_REPETITION:
            // Coupé ou bouclé : ce qui précède reste juste.
            return Self.heard(session)
        case TRANSCRIBE_ERR_ABORTED:
            throw VoiceRuntimeError.cancelled
        default:
            throw VoiceRuntimeError.failed(Self.describe(status))
        }
    }

    private static func heard(_ session: OpaquePointer) -> Heard {
        let words = (0..<max(0, transcribe_n_words(session))).compactMap { index -> Heard.Word? in
            var word = transcribe_word()
            transcribe_word_init(&word)
            guard transcribe_get_word(session, index, &word) == TRANSCRIBE_OK, let text = word.text else { return nil }
            return Heard.Word(String(cString: text).trimmingCharacters(in: .whitespaces),
                              start: Double(word.t0_ms) / 1000, end: Double(word.t1_ms) / 1000)
        }
        return Heard(text: String(cString: transcribe_full_text(session)).trimmingCharacters(in: .whitespacesAndNewlines),
                     words: words)
    }

    private static func describe(_ status: transcribe_status) -> String {
        String(cString: transcribe_status_string(Int32(bitPattern: status.rawValue)))
    }

    private static func withCString<R>(_ text: String?, _ body: (UnsafePointer<CChar>?) -> R) -> R {
        guard let text else { return body(nil) }
        return text.withCString { body($0) }
    }
}

/// Les modèles ouverts dans ce processus, y compris ceux qui s'ouvrent ou se ferment sur un autre fil.
///
/// La bibliothèque interrompt brutalement l'app si elle se termine avec un modèle encore ouvert : macOS afficherait
/// « Wispad a quitté de façon imprévue ». Tout est donc rendu juste avant, quelle que soit la sortie.
final class OpenModels: @unchecked Sendable {
    static let shared = OpenModels()

    private let condition = NSCondition()
    private var count = 0
    private var isEnding = false
    private var closers: [ObjectIdentifier: () -> Void] = [:]

    /// Avant d'ouvrir un modèle ; faux : l'app se termine, il ne s'ouvre plus.
    func enter() -> Bool {
        condition.withLock {
            if !isEnding { count += 1 }
            return !isEnding
        }
    }

    /// Une fois ouvert ; faux : l'app s'est terminée entre-temps, c'est à l'appelant de le rendre.
    func register(_ id: ObjectIdentifier, close: @escaping () -> Void) -> Bool {
        condition.withLock {
            if !isEnding { closers[id] = close }
            return !isEnding
        }
    }

    /// Une fois rendu, ou jamais ouvert.
    func leave(_ id: ObjectIdentifier? = nil) {
        condition.withLock {
            count -= 1
            if let id { closers[id] = nil }
            condition.broadcast()
        }
    }

    /// Rend tout, et attend ceux qu'un autre fil est en train de rendre.
    func end(patience: TimeInterval = 5) {
        let closers = condition.withLock {
            isEnding = true
            return Array(self.closers.values)
        }
        closers.forEach { $0() }
        condition.withLock {
            let limit = Date(timeIntervalSinceNow: patience)
            while count > 0, condition.wait(until: limit) {}
        }
    }
}

private final class StopQuestion {
    let ask: @Sendable () -> Bool
    init(_ ask: @escaping @Sendable () -> Bool) { self.ask = ask }
}
