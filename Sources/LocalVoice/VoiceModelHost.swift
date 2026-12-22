import Foundation

/// Un moteur qu'on peut refermer.
public protocol ClosableRecognizer: SpeechRecognizing {
    /// Prépare la carte graphique, pour que le premier vrai calcul soit aussi rapide que les suivants.
    func warmUp()
    func close()
}

extension VoiceRuntime: ClosableRecognizer {}

/// Ouvre le modèle quand une dictée commence et le referme après un moment sans dictée. Le rouvrir prend un dixième de
/// seconde pendant qu'on parle déjà ; ouvert, il réveille le processeur en permanence (0,5 %, mesuré).
///
/// Tout se passe sur `queue`, y compris les transcriptions (`LocalTranscriber`).
public final class VoiceModelHost: SpeechRecognizing, @unchecked Sendable {
    public let queue: DispatchQueue
    private let open: @Sendable (URL) throws -> any ClosableRecognizer
    private let graphics: @Sendable () -> Void
    private let restAfter: Double

    // Sur `queue`.
    private var file: URL?
    private var current: (file: URL, recognizer: any ClosableRecognizer)?
    private var rest: DispatchWorkItem?

    public init(queue: DispatchQueue = DispatchQueue(label: "wispad.voix", qos: .userInitiated), restAfter: Double = 90,
                graphics: @escaping @Sendable () -> Void = { VoiceRuntime.prepareGraphics() },
                open: @escaping @Sendable (URL) throws -> any ClosableRecognizer = { try VoiceRuntime(modelAt: $0) }) {
        self.queue = queue
        self.restAfter = restAfter
        self.graphics = graphics
        self.open = open
    }

    /// Sans modèle : la première dictée n'attendra pas la carte graphique.
    public func prepareGraphics(_ done: @escaping @Sendable () -> Void) {
        queue.async {
            self.graphics()
            done()
        }
    }

    /// Fichier du modèle des prochaines transcriptions ; nil : aucun.
    public func use(_ file: URL?) {
        queue.async {
            guard self.file != file else { return }
            self.file = file
            self.shut()
        }
    }

    /// Ouvre le modèle d'avance. `done` dit, sur la file du moteur, s'il tourne sur ce Mac.
    public func prepare(_ done: (@Sendable (Result<URL, any Error>) -> Void)? = nil) {
        queue.async {
            // Calculé avant l'appel : `done?(…)` n'évaluerait rien sans personne pour écouter.
            let result = Result {
                let wasOpen = self.current != nil
                let recognizer = try self.recognizer()
                if !wasOpen { recognizer.warmUp() }
                return self.current!.file
            }
            done?(result)
        }
    }

    /// La mémoire manque : le modèle se rouvrira à la prochaine dictée.
    public func release() { queue.async { self.shut() } }

    public func transcribe(_ samples: [Float], language: String?, isCancelled: @escaping @Sendable () -> Bool) throws -> Heard {
        dispatchPrecondition(condition: .onQueue(queue))
        return try recognizer().transcribe(samples, language: language, isCancelled: isCancelled)
    }

    private func recognizer() throws -> any ClosableRecognizer {
        scheduleRest()
        if let current { return current.recognizer }
        guard let file else { throw VoiceRuntimeError.unusableModel("absent") }
        let recognizer = try open(file)
        current = (file, recognizer)
        return recognizer
    }

    private func scheduleRest() {
        rest?.cancel()
        let item = DispatchWorkItem { [weak self] in self?.shut() }
        rest = item
        queue.asyncAfter(deadline: .now() + restAfter, execute: item)
    }

    private func shut() {
        rest?.cancel()
        rest = nil
        current?.recognizer.close()
        current = nil
    }
}
