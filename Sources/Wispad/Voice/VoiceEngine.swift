import Foundation
import LocalVoice
import Observation
import os
import WispadCore

/// La voix sur ce Mac : fait venir le meilleur modèle, l'ouvre quand on dicte, et donne une session par dictée.
///
/// Rien n'est demandé à la personne. Une première installation dicte avec le modèle rapide pendant que le précis arrive ;
/// un téléchargement coupé reprend seul, là où il en était.
@MainActor
@Observable
final class VoiceEngine {
    enum Activity: Equatable {
        case idle
        case downloading(VoiceModel, received: Int64)
        case checking(VoiceModel)
        case stopped(VoiceModel, VoiceModelDownloadError)
    }

    /// Modèle des prochaines dictées ; nil : aucun n'est encore prêt.
    private(set) var active: VoiceModel?
    private(set) var activity: Activity = .idle
    /// Modèles entiers sur le disque, utilisés ou non.
    private(set) var installed: [VoiceModel] = []

    @ObservationIgnored let host: VoiceModelHost
    @ObservationIgnored private let store: VoiceModelStore
    @ObservationIgnored private let download: Download
    @ObservationIgnored private let memory: UInt64
    /// Place libre du disque, remplacée dans les tests.
    @ObservationIgnored private let freeSpace: (URL) -> Int64?
    @ObservationIgnored private let retryDelays: [Duration]

    /// Modèle ouvert sans erreur depuis le lancement.
    private(set) var proven: VoiceModel?
    /// Un modèle vient de s'ouvrir pour la première fois.
    @ObservationIgnored var whenProven: () -> Void = {}

    @ObservationIgnored private var wanted = false
    @ObservationIgnored private var choice: VoiceModel?
    /// Rien d'autre ne permet de dicter : le modèle rapide vient d'abord, quel que soit le réseau.
    @ObservationIgnored private var urgent = true
    /// « Télécharger quand même » : la personne accepte un réseau à données limitées.
    @ObservationIgnored private var insists = false
    /// Modèle entier que le moteur refuse sur ce Mac : jamais redemandé avant le prochain lancement.
    @ObservationIgnored private var unusable: Set<VoiceModel> = []
    @ObservationIgnored private var work: Task<Void, Never>?
    @ObservationIgnored private var fetching: VoiceModel?
    @ObservationIgnored private var failures = 0
    @ObservationIgnored private var preparesGraphics = false
    @ObservationIgnored private var memoryPressure: (any DispatchSourceMemoryPressure)?

    typealias Download = @Sendable (VoiceModel, _ automatic: Bool, _ progress: @escaping @Sendable (Int64) -> Void) async throws -> URL

    private static let log = Logger.wispad("voix")

    init(directory: URL, host: VoiceModelHost = VoiceModelHost(), memory: UInt64 = ProcessInfo.processInfo.physicalMemory,
         freeSpace: @escaping (URL) -> Int64? = VoiceModelStore.freeSpace,
         retryDelays: [Duration] = [.seconds(30), .seconds(60), .seconds(180), .seconds(600)], download: Download? = nil) {
        let store = VoiceModelStore(directory: directory)
        self.store = store
        self.host = host
        self.memory = memory
        self.freeSpace = freeSpace
        self.retryDelays = retryDelays
        self.download = download ?? { model, automatic, progress in
            try await VoiceModelDownload(store: store) {
                let configuration = Network.configuration()
                // Le modèle précis attend un réseau sans forfait ; le premier, celui qui permet de dicter, vient toujours.
                configuration.allowsExpensiveNetworkAccess = !automatic
                configuration.allowsConstrainedNetworkAccess = !automatic
                return configuration
            }.run(model, progress: progress)
        }
        installed = VoiceModel.all.filter(store.isReady)
    }

    /// Suit les réglages. Sans la voix sur ce Mac, rien n'est téléchargé, et ce qui l'était reste.
    func follow(enabled: Bool, choice: VoiceModel?, urgent: Bool = true) {
        let changed = enabled != wanted || choice != self.choice
        wanted = enabled
        self.choice = choice
        self.urgent = urgent
        if changed { (failures, insists) = (0, false) }
        update()
        guard enabled else { return }
        watchMemory()
        prepareGraphics()
    }

    /// Une fois par version de macOS et du moteur, pendant que le modèle arrive ou au lancement : jamais pendant une dictée.
    private func prepareGraphics() {
        guard !preparesGraphics, !store.graphicsAreReady else { return }
        preparesGraphics = true
        host.prepareGraphics { [store] in store.noteGraphicsReady() }
    }

    /// « Réessayer » : tout de suite, même sur un réseau à données limitées.
    func retry() {
        insists = true
        restart()
    }

    /// Le réseau est revenu : inutile d'attendre le prochain essai.
    func resume() {
        guard case .stopped(_, let error) = activity, error.solvesItself else { return }
        restart()
    }

    private func restart() {
        failures = 0
        cancelWork()
        update()
    }

    func remove(_ model: VoiceModel) {
        if fetching == model { cancelWork() }
        if active == model { host.use(nil) }
        store.remove(model)
        update()
    }

    /// Dès l'appui : le modèle s'ouvre pendant que la personne commence à parler.
    func prepare() {
        guard let active else { return }
        host.prepare { [weak self] result in
            Task { @MainActor in self?.opened(active, result) }
        }
    }

    func session(language: String?, likely: String?) -> LocalVoiceSession? {
        guard active != nil else { return nil }
        prepare()
        return LocalVoiceSession(recognizer: host, queue: host.queue, language: language, likelyLanguage: likely)
    }

    /// Un enregistrement de l'historique.
    func transcribe(pcm: Data, language: String?, likely: String?) async throws -> String {
        guard active != nil else { throw VoiceRuntimeError.unusableModel("absent") }
        return try await LocalTranscriber.transcribe(pcm: pcm, recognizer: host, queue: host.queue, language: language,
                                                     likelyLanguage: likely)
    }

    // MARK: - Modèles

    private func update() {
        installed = VoiceModel.all.filter(store.isReady)
        let plan = VoiceModelPlan(choice: choice, ready: Set(installed).subtracting(unusable), proven: proven,
                                  urgent: urgent || !unusable.isEmpty, memory: memory,
                                  freeSpace: freeSpace(store.directory.deletingLastPathComponent()))
        if active != plan.active { active = plan.active }
        host.use(plan.active.map(store.url))
        for old in plan.leftovers {
            store.remove(old)
            installed.removeAll { $0 == old }
        }
        // Son fichier vient d'arriver : la tâche du téléchargement finit seule, puis ouvre le modèle.
        if let fetching, store.isReady(fetching) { return }
        let next = wanted ? plan.downloads.first { !unusable.contains($0) } : nil
        guard next != fetching else { return }
        cancelWork()
        guard let next else {
            if activity != .idle { activity = .idle }
            return
        }
        fetch(next, automatic: !insists && (!urgent || plan.active != nil && choice == nil))
    }

    private func fetch(_ model: VoiceModel, automatic: Bool) {
        fetching = model
        activity = .downloading(model, received: store.received(model))
        let download = download
        work = Task { [weak self] in
            do {
                _ = try await download(model, automatic) { received in
                    Task { @MainActor in self?.note(received, of: model) }
                }
                guard let self, !Task.isCancelled else { return }
                Self.log.notice("modèle prêt : \(model.id, privacy: .public)")
                (self.failures, self.insists) = (0, false)
                self.fetching = nil
                self.activity = .idle
                self.update()
                self.prepare()
            } catch {
                guard let self, !Task.isCancelled, !(error is CancellationError) else { return }
                await self.stopped(model, error as? VoiceModelDownloadError ?? .interrupted)
            }
        }
    }

    private func note(_ received: Int64, of model: VoiceModel) {
        guard fetching == model else { return }
        switch activity {
        case .downloading(model, let before) where received < before: return
        case .downloading(model, _): activity = received >= model.bytes ? .checking(model) : .downloading(model, received: received)
        default: return
        }
    }

    /// Réseau perdu ou source en panne : nouvel essai seul, de plus en plus espacé. Disque plein : quand la personne le demande.
    private func stopped(_ model: VoiceModel, _ error: VoiceModelDownloadError) async {
        Self.log.error("téléchargement interrompu : \(String(describing: error), privacy: .public)")
        activity = .stopped(model, error)
        guard error.solvesItself else { return }
        let delay = retryDelays[min(failures, retryDelays.count - 1)]
        failures += 1
        try? await Task.sleep(for: delay)
        guard !Task.isCancelled, fetching == model else { return }
        fetching = nil
        update()
    }

    private func cancelWork() {
        work?.cancel()
        work = nil
        fetching = nil
    }

    private func opened(_ model: VoiceModel, _ result: Result<URL, any Error>) {
        guard active == model else { return }
        switch result {
        case .success:
            guard proven != model else { return }
            proven = model
            update()
            whenProven()
        case .failure(let error):
            guard case VoiceRuntimeError.unusableModel = error else { return }
            Self.log.error("modèle refusé : \(model.id, privacy: .public)")
            Task { [store] in
                // Fichier abîmé depuis sa vérification : il revient. Intact, c'est ce Mac qui ne sait pas l'ouvrir.
                if (try? await store.isIntact(model)) == true { unusable.insert(model) } else { store.remove(model) }
                update()
            }
        }
    }

    private func watchMemory() {
        guard memoryPressure == nil else { return }
        let source = DispatchSource.makeMemoryPressureSource(eventMask: .critical, queue: host.queue)
        source.setEventHandler { [host] in host.release() }
        source.activate()
        memoryPressure = source
    }
}
