import AppKit
import AVFoundation
import Foundation
import os
import WispadCore

/// État de l'app, partagé par la dictée et par tous les écrans. Ce fichier ne garde que l'état et le lancement ; ce que l'app en
/// fait est rangé par sujet dans les extensions voisines (`AppModel+…`).
@MainActor
@Observable
final class AppModel {
    // MARK: - Composants

    let dependencies: AppDependencies
    let store: HistoryStore
    let backup: HistoryBackup
    /// Base abîmée remplacée à ce lancement ; nil : rien d'anormal.
    let historyRescue: HistoryBackup.Rescue?
    let sync: SyncController
    /// La voix sur ce Mac : téléchargement du modèle, état, sessions de dictée.
    let voice: VoiceEngine
    let coordinator: DictationCoordinator
    let historyPlayer: HistoryAudioPlayer
    let overlay = OverlayController()
    /// Installation en un clic d'une release (téléchargement, signature, remplacement, relance).
    let updater = UpdateInstaller()
    /// Rangement dans Applications, pour un Wispad ouvert depuis son disque, les Téléchargements ou un dossier protégé.
    let mover = AppMover()
    /// Vidé à la fermeture de l'app.
    let settingsWriter = SettingsWriter()
    let persistsSettings: Bool
    let supportURL: URL
    weak var hotkeys: (any HotkeyControl)?

    var onOpen: ((Destination) -> Void)?
    var onClose: ((Destination) -> Void)?
    var dockIconChanged: (() -> Void)?

    // MARK: - Réglages et messages

    var settings: AppSettings {
        // L'écoute du clavier, sur son propre fil, lit une copie du raccourci.
        didSet { hotkeys?.refreshConfig() }
    }
    var statusBanner: String?
    /// Configuration guidée affichée à la place de la fenêtre principale : au premier lancement, ou rejouée
    /// depuis Réglages. Nil une fois terminée.
    var onboarding: OnboardingController?
    /// Issue de la dernière dictée terminée, lue par l'essai du premier lancement.
    var lastCompletion: DictationCompletion?

    // MARK: - Dictées

    var history: [DictationRecord] = [] {
        didSet {
            historyDaysCache = nil
            dayDigestCache = nil
            insightsInputsRevision &+= 1
            historyRevision &+= 1
            refreshTermScores()
        }
    }
    /// Change à chaque relecture de l'historique : les statistiques se recalculent alors en arrière-plan.
    private(set) var historyRevision = 0
    /// Calculés à la demande, oubliés dès que l'historique change.
    @ObservationIgnored var historyDaysCache: [DayGroup]?
    @ObservationIgnored var dayDigestCache: (day: Date, digest: DayDigest)?
    /// Rafraîchit uniquement un détail ouvert, sans lecture supplémentaire dans la liste.
    var traceRevision = 0
    /// Dictée dont la suppression attend une confirmation.
    var pendingDeletion: DictationRecord?
    /// Ménage de chaque jour (`startUpkeep`).
    @ObservationIgnored var upkeep: Task<Void, Never>?
    /// Effacement prévu après un changement de conservation.
    @ObservationIgnored var retentionPurge: Task<Void, Never>?
    /// Copie saine à refaire après une suppression.
    @ObservationIgnored var backupRenewal: Task<Void, Never>?

    var audioDirectory: URL {
        supportURL.appendingPathComponent("Audio", isDirectory: true)
    }

    /// Dictées signalées comme mal écrites, pour le banc d'essai. Restent sur ce Mac.
    var reportsDirectory: URL {
        supportURL.appendingPathComponent("benchmarks", isDirectory: true)
            .appendingPathComponent(ErrorReportArchive.folderName, isDirectory: true)
    }

    // MARK: - Dictionnaire

    var dictionary: [DictionaryEntry] = [] {
        didSet {
            insightsInputsRevision &+= 1
            refreshTermScores(now: true)
        }
    }
    /// Utilité de chaque mot, quand le dictionnaire dépasse ce qu'un service accepte ; vide sinon.
    @ObservationIgnored var termScores: [String: Double] = [:]
    @ObservationIgnored var termScoresTask: Task<Void, Never>?
    @ObservationIgnored var termScoresDate = Date.distantPast
    /// Mots appris seuls depuis le lancement, du plus récent au plus ancien : le menu propose de les retirer.
    var recentlyLearned: [String] = []
    /// Jugement en cours sur des mots corrigés (exposé pour les tests).
    var learning: Task<Void, Never>?
    /// Noms réparés que le juge a écartés depuis le lancement : ils ne lui sont pas resoumis à chaque dictée.
    @ObservationIgnored var judgedOut: Set<String> = []
    /// Suggestions et usage de l'écran Dictionnaire, calculés hors du fil principal (`refreshDictionaryInsights`).
    var dictionaryInsights = DictionaryInsights.Report()
    /// Change avec l'historique, le dictionnaire ou les refus : l'écran Dictionnaire recalcule alors ses suggestions.
    var insightsInputsRevision = 0
    /// Réparations déjà extraites de chaque dictée récente : seules les nouvelles dictées sont analysées.
    @ObservationIgnored var insightFixes: [String: [DictionaryInsights.Fix]] = [:]
    /// Calcul en cours des suggestions (exposé pour les tests).
    @ObservationIgnored var insightsTask: Task<Void, Never>?
    /// Entrées du dernier calcul des suggestions, fini ou en cours : revenir sur l'écran Dictionnaire sans rien
    /// changer ne relance pas l'analyse de tout l'historique (près d'une seconde de calcul pour 3 000 dictées).
    @ObservationIgnored var insightsRequestedRevision: Int?

    // MARK: - Clés API

    /// Dernière lecture des clés : sert aussi à rafraîchir l'interface quand elles changent.
    /// Clés relues, ajoutées ou supprimées : un relais pas encore choisi prend le premier possible.
    var keysLoadedAt: Date? {
        didSet { settleRelays() }
    }
    /// Le coffre (ou le fichier des clés) a répondu à la dernière lecture.
    var keysReachable = true
    /// Commande de coffre réglée hors de Wispad, à confirmer dans Moteurs avant qu'elle ne serve.
    var keyCommandToConfirm: KeyCommand?
    /// Relecture des clés en cours : une dictée qui attend sa clé la rejoint au lieu d'en relancer une.
    @ObservationIgnored var keyRefresh: (token: UUID, task: Task<Void, Never>)?
    /// Raccourcies par les tests.
    @ObservationIgnored var keyRefreshLimit = AppModel.keyRefreshSeconds
    @ObservationIgnored var firstKeysLimit = AppModel.firstKeysSeconds
    var verifyingKeys: Set<String> = []
    /// Dernière vérification de chaque clé chez son fournisseur, par compte (jamais la clé elle-même).
    var keyChecks: [String: KeyCheck] = [:]
    /// Clé en cours d'ajout : jamais enregistrée avant sa vérification.
    var newKeyDraft = ""
    /// Fournisseur choisi à la main, pour une clé que sa forme ne désigne pas.
    var newKeyAccount: String?
    var addingKey = false
    /// Dernier message de la liste des clés (ajout, suppression). Jamais la clé elle-même.
    var keysMessage: String?

    // MARK: - Services en ligne

    /// Services qui viennent d'échouer : la dictée passe par leur relais pendant quelques minutes.
    var health = ServiceHealth() {
        didSet { serviceWatch.follow(health.probeable()) }
    }
    @ObservationIgnored private lazy var serviceWatch = ServiceWatch(wait: dependencies.waitBeforeProbe) { [weak self] in
        guard let self else { return false }
        // Une clé refusée ou une attente annoncée par le service ne se redemande qu'à la main.
        await checkDownServices(health.probeable())
        return !health.probeable().isEmpty
    }
    /// Appels API, du plus récent au plus ancien.
    var usage: [UsageEvent] = []
    /// Le même journal, lu sans y abonner l'écran qui le demande.
    var unobservedUsage: [UsageEvent] { _usage }
    /// Appels déjà comptés à l'écran mais dont l'écriture SQLite doit être réessayée.
    var pendingUsage: [String: UsageEvent] = [:]
    var usageLoadFailed = false
    /// Durée normale de chaque modèle de relecture, d'après les derniers appels.
    @ObservationIgnored var measuredPaces: (latest: String?, paces: [String: CleanupPace]) = (nil, [:])
    /// Modèles qui ont refusé leur réglage de réflexion depuis le lancement.
    @ObservationIgnored var refusedReasoning: Set<String> = []
    var deepSeekBalance: String?
    var xaiAccount: XAIAccountStatus?
    /// Crédit réel et consommation récente chez xAI, lus avec la clé de gestion facultative.
    var xaiBilling: XAIBilling?
    /// Dernière lecture complète des soldes : l'écran des services ne les relit qu'au-delà de 5 minutes, ou plus
    /// tôt si les clés ont été relues depuis.
    var balancesLoadedAt: Date?

    // MARK: - Voix

    /// Lecture en cours pour adapter Wispad à la voix de la personne ; nil : fermée.
    var voiceFitting: VoiceFitting?

    // MARK: - Raccourcis

    /// Enregistrement d'un raccourci dans Réglages : les raccourcis actuels sont suspendus et la fenêtre lit les touches.
    var isRecordingShortcut = false {
        didSet { shortcutRecordingChanged() }
    }
    var isRecordingPasteShortcut = false {
        didSet { shortcutRecordingChanged() }
    }
    /// Pourquoi la dernière combinaison proposée a été refusée, pour la dictée et pour « Coller la dernière dictée ».
    var shortcutProblem: String?
    var pasteShortcutProblem: String?
    @ObservationIgnored let shortcutRecorder = ShortcutRecorder()
    /// Jusqu'où porte le raccourci choisi ; nil tant que l'écoute du clavier n'a pas démarré.
    var keyboardReach: KeyboardReach?
    /// Combinaison qui dicte à la place du raccourci choisi, quand il ne porte pas hors de Wispad.
    var plainShortcut: PasteShortcut?

    // MARK: - Autorisations

    var microphoneStatus: AVAuthorizationStatus = .notDetermined
    /// Ce que macOS laisse Wispad faire dans les autres apps.
    var keyboardPermissions = KeyboardPermissions()
    /// Au moins une lecture faite : avant elle, « pas d'accès » ne veut encore rien dire.
    var permissionsKnown = false
    /// Pourquoi le raccourci ne répond pas alors que tout est autorisé, vérifié toutes les 3 s ; nil quand il répond.
    private(set) var secureInput: SecureInputState?
    /// Ordre des lectures d'autorisation affichées, ici et à l'accueil : une réponse lente n'efface
    /// jamais une valeur donnée par une lecture partie après elle.
    @ObservationIgnored var permissionOrder = PermissionReadOrder()
    /// Lecture hors du fil principal en route : les demandes faites pendant ce temps n'en lancent pas d'autre, mais une
    /// seule relecture, juste après elle.
    @ObservationIgnored var readingPermissions = false
    @ObservationIgnored var permissionsRereadRequested = false

    // MARK: - Mises à jour

    /// Release dont la fenêtre de mise à jour est ouverte : notes de version, installation et son avancement.
    var updateSheet: ReleaseInfo?
    /// Recherche à la main en cours : la version trouvée s'ouvre dans sa fenêtre, pas dans la bulle.
    @ObservationIgnored var checkingForUpdates = false
    /// Versions publiées avant celle qui tourne, proposées dans Réglages › À propos ; nil tant que GitHub
    /// ne les a pas rendues.
    var previousReleases: [ReleaseInfo]?
    /// Fichier de configuration ouvert, montré avant d'être appliqué (Réglages › Synchro, Finder, agent).
    var pendingConfigurationImport: ConfigurationImport?
    var readyForUpdate: Bool { coordinator.phase == .idle }

    // MARK: - Lancement

    init(supportDirectory: URL? = nil, settings initialSettings: AppSettings? = nil, dependencies: AppDependencies = AppDependencies(), historyPlayer: HistoryAudioPlayer = HistoryAudioPlayer()) throws {
        self.dependencies = dependencies
        self.historyPlayer = historyPlayer
        persistsSettings = supportDirectory == nil
        supportURL = try supportDirectory ?? AppPaths.supportDirectory()
        backup = HistoryBackup(database: supportURL.appendingPathComponent(AppIdentity.databaseName))
        (store, historyRescue) = try backup.open()
        sync = SyncController(supportURL: supportURL, persists: persistsSettings)
        sync.attach(store)
        voice = dependencies.makeVoice(supportURL.appendingPathComponent("VoiceModels", isDirectory: true))
        settings = initialSettings ?? AppSettings.load()
        coordinator = DictationCoordinator()
        coordinator.model = self
        voice.whenProven = { [weak self] in self?.finishVoiceMove() }
        reload()
        purgeAudio()
        if persistsSettings {
            refreshPermissions()
            // Habitudes de saisie (empreintes de champs, sans texte) : gardées d'un lancement à l'autre.
            ProbableInputMemory.shared.configure(directory: supportURL)
        }
        if !settings.onboardingCompleted {
            onboarding = OnboardingController(model: self, step: OnboardingFlow.resumeStep(saved: settings.onboardingResume))
        }
    }

    /// Lecture complète, au lancement seulement : ensuite chaque écran ne relit que sa table, et la
    /// consommation est tenue à jour en mémoire par `recordUsage`.
    func reload() {
        reloadHistory()
        reloadDictionary()
        reloadUsage()
    }

    // MARK: - Écritures

    static let storageLog = Logger.wispad("stockage")

    /// Écriture locale dont l'échec ne doit pas interrompre l'action : journalisée (sans texte, sans chemin)
    /// pour qu'un problème chez un utilisateur se voie dans le diagnostic, au lieu d'être ignorée.
    @discardableResult
    func persist(_ action: String, _ work: () throws -> Void) -> Bool {
        do {
            try work()
            return true
        } catch {
            Self.storageLog.error("échec de l'écriture locale : \(action, privacy: .public)")
            return false
        }
    }

    /// Une suppression qui échoue se dit : les données sont encore là.
    func confirmDeletion(_ action: String, _ work: () throws -> Void) -> Bool {
        guard persist(action, work) else {
            statusBanner = String(localized: "Suppression impossible. Les données sont conservées. Réessaie dans un instant.")
            return false
        }
        return true
    }

    /// Appelable à chaque frappe : l'écriture se fait en arrière-plan (`SettingsWriter`).
    func saveSettings() {
        if persistsSettings { settingsWriter.save(settings) }
        if sync.noteSettingsChanged(settings) {
            sync.scheduleSyncIfEnabled(model: self)
        }
    }

    /// Choix d'affichage (période, section, partie dépliée) : écrit seulement s'il change.
    func setDisplayChoice<Value: Equatable>(_ keyPath: WritableKeyPath<AppSettings, Value>, _ value: Value) {
        guard settings[keyPath: keyPath] != value else { return }
        settings[keyPath: keyPath] = value
        saveSettings()
    }

    func secureInputChanged(_ state: SecureInputState?) {
        let app = state?.pid.flatMap { NSRunningApplication(processIdentifier: $0) }
        secureInput = state.map { SecureInputState(pid: $0.pid, appName: app?.localizedName) }
    }

    func copy(_ text: String) {
        dependencies.copyText(text)
        statusBanner = String(localized: "Texte copié.")
    }
}
