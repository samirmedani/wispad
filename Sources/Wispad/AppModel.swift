import AppKit
import AVFoundation
import Foundation
import os
import WispadCore

@MainActor
@Observable
final class AppModel {
    var settings: AppSettings {
        // L'écoute du clavier, sur son propre fil, lit une copie du raccourci.
        didSet { hotkeys?.refreshConfig() }
    }
    var history: [DictationRecord] = [] {
        // Le cache des lignes ne garde ni dictée supprimée ni copie de l'historique relu.
        didSet {
            HistoryRowCache.shared.follow(history, previous: oldValue)
            historyDerived.removeAll()
            insightsInputsRevision &+= 1
            historyRevision &+= 1
        }
    }
    /// Calculs dérivés de l'historique (barre latérale, Accueil, regroupement par jour) : évite de tout reparcourir
    /// sur le fil principal à chaque clic d'onglet, survol ou redimensionnement.
    @ObservationIgnored private var historyDerived: [String: Any] = [:]
    /// Change à chaque relecture de l'historique : le Profil se recalcule alors en arrière-plan (`ProfileLoader`).
    private(set) var historyRevision = 0
    var dictionary: [DictionaryEntry] = [] {
        didSet { insightsInputsRevision &+= 1 }
    }
    /// Notes de réunion (style Granola), synchronisables en texte seul.
    var meetings: [MeetingRecord] = []
    /// Enregistrement de réunion actif (porté par AppModel pour survivre au changement d'onglet).
    @ObservationIgnored private let meetingRecorder = MeetingAudioRecorder()
    private(set) var recordingMeetingID: String?
    private(set) var recordingMeetingMode: MeetingAudioRecorder.SourceMode = .micOnly
    private(set) var recordingMeetingStartedAt: Date?
    private(set) var transcribingMeetingID: String?
    private(set) var meetingTranscribeProgress: String?
    var pendingMeetingAudio: [String: [MeetingTake]] = [:]
    var unassignedMeetingAudio: [MeetingTake] = []
    var unsavedMeetingDrafts: [String: MeetingRecord] = [:]
    @ObservationIgnored var currentMeetingDraft: MeetingRecord?
    var enhancingMeetingID: String?
    var readyForUpdate: Bool {
        coordinator.phase == .idle && !isRecordingMeeting && transcribingMeetingID == nil &&
            enhancingMeetingID == nil && currentMeetingDraft == nil && unsavedMeetingDrafts.isEmpty
    }
    var meetingFeedback: String?
    var isRecordingMeeting: Bool { recordingMeetingID != nil }
    /// Suggestions et usage de l'écran Dictionnaire, calculés hors du fil principal (`refreshDictionaryInsights`).
    private(set) var dictionaryInsights = DictionaryInsights.Report()
    /// Change avec l'historique, le dictionnaire ou les refus : l'écran Dictionnaire recalcule alors ses suggestions.
    private(set) var insightsInputsRevision = 0
    /// Réparations déjà extraites de chaque dictée récente : seules les nouvelles dictées sont analysées.
    @ObservationIgnored private var insightFixes: [String: [DictionaryInsights.Fix]] = [:]
    /// Calcul en cours des suggestions (exposé pour les tests).
    @ObservationIgnored private(set) var insightsTask: Task<Void, Never>?
    /// Entrées du dernier calcul des suggestions, fini ou en cours : revenir sur l'écran Dictionnaire sans rien
    /// changer ne relance pas l'analyse de tout l'historique (près d'une seconde de calcul pour 3 000 dictées).
    @ObservationIgnored private var insightsRequestedRevision: Int?
    /// Noms réparés que le juge a écartés depuis le lancement : ils ne lui sont pas resoumis à chaque dictée.
    @ObservationIgnored private var judgedOut: Set<String> = []
    /// Appels API, du plus récent au plus ancien.
    var usage: [UsageEvent] = [] {
        didSet { usageDerived.removeAll() }
    }
    /// Calculs de Consommation déjà faits pour ces appels (période et minute) : l'écran se redessine sans tout refaire.
    @ObservationIgnored private var usageDerived: [String: Any] = [:]
    /// Appels déjà comptés à l'écran mais dont l'écriture SQLite doit être réessayée.
    private var pendingUsage: [String: UsageEvent] = [:]
    private(set) var usageLoadFailed = false
    var unsavedUsageCount: Int { pendingUsage.count }
    var usageStorageWarning: String? {
        if usageLoadFailed {
            return String(localized: "La consommation sauvegardée n'a pas pu être relue. Les montants affichés peuvent être incomplets.")
        }
        guard !pendingUsage.isEmpty else { return nil }
        return pendingUsage.count == 1
            ? String(localized: "1 appel compté à l'écran mais non sauvegardé. Ces données seront perdues si l'app quitte avant leur sauvegarde.")
            : String(localized: "\(pendingUsage.count) appels comptés à l'écran mais non sauvegardés. Ces données seront perdues si l'app quitte avant leur sauvegarde.")
    }
    /// Rafraîchit uniquement un détail ouvert, sans lecture supplémentaire dans la liste.
    var traceRevision = 0
    var deepSeekBalance: String?
    var xaiAccount: XAIAccountStatus?
    /// Crédit réel et consommation récente chez xAI, lus avec la clé de gestion facultative.
    var xaiBilling: XAIBilling?
    /// Dernière lecture des clés : sert aussi à rafraîchir l'interface quand elles changent.
    /// Clés relues, ajoutées ou supprimées : un relais pas encore choisi prend le premier possible.
    var keysLoadedAt: Date? {
        didSet { settleRelays() }
    }
    /// Le coffre (ou le fichier des clés) a répondu à la dernière lecture.
    var keysReachable = true
    var statusBanner: String?
    /// Historique ouvert sur les dictées d'un sujet ou d'un mot du cerveau ; nil : toutes les dictées.
    var historyFilter: HistoryFilter?
    /// Section affichée, retrouvée au lancement suivant (`AppSettings.lastSection`).
    var selectedSection: AppSection = .home {
        didSet {
            if selectedSection != .home {
                historyPlayer.close()
                // Le filtre d'un sujet ne vaut que pour l'ouverture depuis le cerveau.
                historyFilter = nil
            }
            rememberLastSection(selectedSection)
        }
    }

    /// Dernière section ouverte, pour le prochain lancement seulement : écrite sans prévenir les écrans. Passer par
    /// `settings` réveillait tout écran qui lit un réglage, à chaque changement de section (environ 45 ms).
    private func rememberLastSection(_ section: AppSection) {
        guard _settings.lastSection != section else { return }
        _settings.lastSection = section
        saveSettings()
    }
    /// Arrivées sur Réglages et Consommation : ces écrans, gardés en vie, relancent ce qu'ils faisaient à leur
    /// apparition (autorisations, soldes). Un compteur par écran : arriver ailleurs ne les recalcule pas.
    private(set) var settingsVisits = 0
    private(set) var usageVisits = 0

    func noteSectionShown(_ section: AppSection) {
        // Hors de la mise à jour de la vue qui l'annonce.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            switch section {
            case .settings: settingsVisits += 1
            case .profile: usageVisits += 1
            default: break
            }
        }
    }

    /// Ouvre Statistiques directement sur l'onglet Consommation.
    func openUsage() {
        setDisplayChoice(\.statsTab, .usage)
        open(.profile)
    }

    var isRecordingShortcut = false {
        didSet { hotkeys?.refreshConfig() }
    }
    /// Enregistrement de « Coller la dernière dictée » dans Réglages : le raccourci actuel est suspendu.
    var isRecordingPasteShortcut = false {
        didSet { hotkeys?.refreshConfig() }
    }
    /// Pourquoi la dernière combinaison proposée pour « Coller la dernière dictée » a été refusée.
    var pasteShortcutProblem: String?
    @ObservationIgnored private var pasteShortcutMonitor: Any?
    var microphoneStatus: AVAuthorizationStatus = .notDetermined
    var accessibilityTrusted = false
    var inputMonitoringTrusted = false
    /// Services qui viennent d'échouer : la dictée passe par leur relais pendant quelques minutes.
    var health = ServiceHealth()

    let dependencies: AppDependencies
    private let persistsSettings: Bool
    let store: HistoryStore
    let sync: SyncController
    let coordinator: DictationCoordinator
    let historyPlayer: HistoryAudioPlayer
    let overlay = OverlayController()
    let supportURL: URL
    weak var hotkeys: (any HotkeyControl)?
    var onOpenWindow: ((AppSection) -> Void)?

    var audioDirectory: URL {
        supportURL.appendingPathComponent("Audio", isDirectory: true)
    }

    /// Dictées signalées comme mal écrites, pour le banc d'essai. Restent sur ce Mac.
    var reportsDirectory: URL {
        supportURL.appendingPathComponent("benchmarks", isDirectory: true)
            .appendingPathComponent(ErrorReportArchive.folderName, isDirectory: true)
    }

    init(supportDirectory: URL? = nil, settings initialSettings: AppSettings? = nil, dependencies: AppDependencies = AppDependencies(), historyPlayer: HistoryAudioPlayer = HistoryAudioPlayer()) throws {
        self.dependencies = dependencies
        self.historyPlayer = historyPlayer
        persistsSettings = supportDirectory == nil
        supportURL = try supportDirectory ?? AppPaths.supportDirectory()
        store = try HistoryStore(path: supportURL.appendingPathComponent(AppIdentity.databaseName).path)
        sync = SyncController(supportURL: supportURL, persists: persistsSettings)
        settings = initialSettings ?? AppSettings.load()
        coordinator = DictationCoordinator()
        coordinator.model = self
        selectedSection = settings.lastSection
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

    func saveSettings() {
        if persistsSettings { settings.save() }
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

    // MARK: - Raccourci « Coller la dernière dictée »

    /// Clic sur « Modifier » : la prochaine combinaison tapée dans la fenêtre devient le raccourci. Le raccourci
    /// actuel est suspendu pendant ce temps, pour pouvoir le retaper.
    func startRecordingPasteShortcut() {
        guard !isRecordingPasteShortcut else { return }
        isRecordingShortcut = false
        pasteShortcutProblem = nil
        isRecordingPasteShortcut = true
        pasteShortcutMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            let keyCode = Int(event.keyCode)
            let flags = UInt64(event.modifierFlags.intersection(.deviceIndependentFlagsMask).rawValue)
            MainActor.assumeIsolated { _ = self?.recordPasteShortcut(keyCode: keyCode, flags: flags) }
            // Avalée : la combinaison essayée ne déclenche rien dans la fenêtre.
            return nil
        }
    }

    func stopRecordingPasteShortcut() {
        if let monitor = pasteShortcutMonitor { NSEvent.removeMonitor(monitor) }
        pasteShortcutMonitor = nil
        if isRecordingPasteShortcut { isRecordingPasteShortcut = false }
    }

    /// Combinaison tapée pendant l'enregistrement. Échap seul annule ; une combinaison refusée laisse
    /// l'enregistrement ouvert avec la raison. Vrai si le raccourci a été enregistré.
    @discardableResult
    func recordPasteShortcut(keyCode: Int, flags: UInt64) -> Bool {
        let modifiers = flags & PasteShortcut.modifierMask
        if keyCode == HotkeyLogic.escapeKeyCode, modifiers == 0 {
            pasteShortcutProblem = nil
            stopRecordingPasteShortcut()
            return false
        }
        let candidate = PasteShortcut(keyCode: keyCode, modifiers: modifiers)
        let problem: PasteShortcutProblem?
        if flags & ModifierMask.function != 0, !PasteShortcutRules.carriesFunctionFlag(keyCode) {
            problem = .functionKey
        } else {
            problem = PasteShortcutRules.problem(
                candidate,
                system: dependencies.systemShortcuts(),
                dictation: (settings.keyCode, settings.modifierFlags)
            )
        }
        if let problem {
            pasteShortcutProblem = PasteShortcutText.message(for: problem, shortcut: KeyLabels.describe(candidate))
            return false
        }
        pasteShortcutProblem = nil
        settings.pasteLastShortcut = candidate
        saveSettings()
        stopRecordingPasteShortcut()
        return true
    }

    func resetPasteShortcut() {
        stopRecordingPasteShortcut()
        pasteShortcutProblem = nil
        settings.pasteLastShortcut = .standard
        saveSettings()
    }

    func setPasteShortcutEnabled(_ enabled: Bool) {
        stopRecordingPasteShortcut()
        pasteShortcutProblem = nil
        settings.pasteLastShortcut.enabled = enabled
        saveSettings()
    }

    /// Lecture complète, au lancement seulement : ensuite chaque écran ne relit que sa table, et la
    /// consommation est tenue à jour en mémoire par recordUsage.
    func reload() {
        reloadHistory()
        reloadDictionary()
        reloadMeetings()
        reloadUsage()
    }

    func reloadUsage() {
        do {
            let stored = try store.usageEvents()
            let storedIDs = Set(stored.map(\.id))
            pendingUsage = pendingUsage.filter { !storedIDs.contains($0.key) }
            usage = (stored + Array(pendingUsage.values)).sorted { $0.createdAt > $1.createdAt }
            usageLoadFailed = false
        } catch {
            usageLoadFailed = true
        }
    }

    func reloadHistory() {
        do { history = try store.dictations() } catch { Self.storageLog.error("lecture de l'historique impossible") }
        if let id = historyPlayer.recordID, history.first(where: { $0.id == id })?.audioPath == nil {
            historyPlayer.close()
        }
    }

    /// Ajoute ou remplace une dictée en mémoire sans relire toute la table SQLite, en gardant l'ordre chronologique décroissant.
    func upsertHistoryRecord(_ record: DictationRecord) {
        var updated = history
        if let existing = updated.firstIndex(where: { $0.id == record.id }) {
            updated[existing] = record
        } else {
            let index = updated.firstIndex { $0.createdAt <= record.createdAt } ?? updated.endIndex
            updated.insert(record, at: index)
        }
        history = updated
        if let id = historyPlayer.recordID, id == record.id, record.audioPath == nil {
            historyPlayer.close()
        }
    }

    func updateHistoryDelivery(
        id: String,
        status: String,
        targetApp: String?,
        targetBundle: String?,
        usageCategory: String?,
        preserveUnknownTarget: Bool = true
    ) {
        guard let index = history.firstIndex(where: { $0.id == id }) else { return }
        var updated = history[index]
        updated.insertionStatus = status
        if !preserveUnknownTarget || targetApp != nil { updated.targetApp = targetApp }
        if !preserveUnknownTarget || targetBundle != nil { updated.targetBundle = targetBundle }
        if !preserveUnknownTarget || usageCategory != nil { updated.usageCategory = usageCategory }
        history[index] = updated
    }

    func updateHistoryTranscript(id: String, finalText: String, rawText: String, wordCount: Int, status: String) {
        guard let index = history.firstIndex(where: { $0.id == id }) else { return }
        var updated = history[index]
        updated.finalText = finalText
        updated.rawText = rawText
        updated.wordCount = wordCount
        updated.insertionStatus = status
        history[index] = updated
    }

    private func clearAudioInHistory(ids: [String]) {
        let victimSet = Set(ids)
        guard !victimSet.isEmpty else { return }
        var updated = history
        var changed = false
        for index in updated.indices where victimSet.contains(updated[index].id) {
            if updated[index].audioPath != nil || updated[index].audioExpiresAt != nil {
                updated[index].audioPath = nil
                updated[index].audioExpiresAt = nil
                changed = true
            }
        }
        if changed { history = updated }
        if let id = historyPlayer.recordID, victimSet.contains(id) {
            historyPlayer.close()
        }
    }

    func reloadDictionary() {
        do { dictionary = try store.dictionary() } catch { Self.storageLog.error("lecture du dictionnaire impossible") }
    }

    func reloadMeetings() {
        do {
            meetings = try store.meetings()
            restoreMeetingAudio()
        } catch {
            Self.storageLog.error("lecture des réunions impossible")
        }
    }

    @discardableResult
    func saveMeeting(_ meeting: MeetingRecord) -> Bool {
        guard persist("enregistrement d'une réunion", { try store.upsertMeeting(meeting) }) else {
            if meetings.contains(where: { $0.id == meeting.id }) { unsavedMeetingDrafts[meeting.id] = meeting }
            meetingFeedback = String(localized: "L'enregistrement local a échoué.")
            return false
        }
        if unsavedMeetingDrafts.removeValue(forKey: meeting.id) != nil { meetingFeedback = nil }
        if let index = meetings.firstIndex(where: { $0.id == meeting.id }) {
            meetings[index] = meeting
        } else {
            reloadMeetings()
        }
        sync.scheduleSyncIfEnabled(model: self)
        return true
    }

    @discardableResult
    func deleteMeeting(_ meeting: MeetingRecord) -> Bool {
        guard recordingMeetingID != meeting.id, transcribingMeetingID != meeting.id,
              enhancingMeetingID != meeting.id else { return false }
        guard confirmDeletion("suppression d'une réunion", { try store.deleteMeeting(id: meeting.id) }) else {
            meetingFeedback = statusBanner
            return false
        }
        unsavedMeetingDrafts.removeValue(forKey: meeting.id)
        if currentMeetingDraft?.id == meeting.id { currentMeetingDraft = nil }
        meetingFeedback = nil
        reloadMeetings()
        sync.scheduleSyncIfEnabled(model: self)
        return true
    }

    func startMeetingRecording(for meetingID: String, includeSystemAudio: Bool) async {
        guard recordingMeetingID == nil, transcribingMeetingID == nil, updater.phase != .relaunching else { return }
        guard coordinator.phase == .idle else {
            meetingFeedback = String(localized: "Termine la dictée en cours avant d'enregistrer une réunion.")
            return
        }
        let granted = await dependencies.requestMicrophone()
        guard granted else {
            meetingFeedback = String(localized: "Autorise le microphone dans Réglages pour enregistrer une réunion.")
            openSettings(.permissions)
            return
        }
        guard coordinator.phase == .idle, recordingMeetingID == nil, transcribingMeetingID == nil, updater.phase != .relaunching,
              meetings.contains(where: { $0.id == meetingID }) else { return }
        meetingFeedback = nil
        let take = MeetingTake(directory: meetingDirectory)
        guard persist("préparation de la prise", { try store.registerMeetingAudio(take.id, meetingID: meetingID) }) else {
            meetingFeedback = String(localized: "L'enregistrement local a échoué.")
            return
        }
        do {
            recordingMeetingMode = try meetingRecorder.start(url: take.url, includeSystemAudio: includeSystemAudio)
            recordingMeetingID = meetingID
            recordingMeetingStartedAt = Date()
            coordinator.onChange?()
        } catch {
            restoreMeetingAudio()
            meetingFeedback = error.localizedDescription
        }
    }

    func stopMeetingRecording() async {
        guard let meetingID = recordingMeetingID else { return }
        let result = meetingRecorder.stop()
        recordingMeetingID = nil
        recordingMeetingStartedAt = nil
        coordinator.onChange?()
        restoreMeetingAudio()
        guard let url = result.url, let take = pendingMeetingAudio[meetingID]?.first(where: { $0.url == url }) else {
            meetingFeedback = String(localized: "Aucun audio exploitable pour cette prise.")
            return
        }
        await transcribeMeetingAudio(take: take, for: meetingID)
    }

    func retryMeetingTranscription(for meetingID: String) async {
        guard !isRecordingMeeting, transcribingMeetingID == nil, updater.phase != .relaunching, let take = pendingMeetingAudio[meetingID]?.first else { return }
        await transcribeMeetingAudio(take: take, for: meetingID)
    }

    private func transcribeMeetingAudio(take: MeetingTake, for meetingID: String) async {
        let url = take.url
        guard MeetingTake(file: url) != nil, let duration = WAVStream.repair(url: url) else {
            meetingFeedback = String(localized: "Aucun audio exploitable pour cette prise.")
            return
        }
        let speech = speechRequest(context: nil)
        guard !speech.apiKey.isEmpty else {
            meetingFeedback = String(localized: "Ajoute une clé API (xAI ou OpenAI) dans Fournisseurs pour transcrire. L'audio est conservé.")
            return
        }
        transcribingMeetingID = meetingID
        coordinator.onChange?()
        meetingTranscribeProgress = String(localized: "Transcription en cours…")
        meetingFeedback = nil
        let began = Date()
        defer {
            transcribingMeetingID = nil
            coordinator.onChange?()
            meetingTranscribeProgress = nil
        }
        do {
            let transcriptText = try await BatchTranscriber.transcribeChunked(
                fileURL: url,
                request: speech,
                onProgress: { [weak self] done, total in
                    Task { @MainActor [weak self] in
                        guard let self, self.transcribingMeetingID == meetingID, total > 1 else { return }
                        self.meetingTranscribeProgress = String(localized: "Transcription (\(done)/\(total))…")
                    }
                }
            )
            let latencyMs = max(0, Int(Date().timeIntervalSince(began) * 1_000))
            recordUsage(UsageEvent.transcription(
                provider: speech.provider,
                streaming: false,
                model: speech.liveModel,
                billedModel: speech.fileModel,
                audioSeconds: duration,
                latencyMs: latencyMs,
                succeeded: true
            ))
            commitMeetingTranscript(transcriptText, take: take, duration: duration, meetingID: meetingID)
        } catch {
            let latencyMs = max(0, Int(Date().timeIntervalSince(began) * 1_000))
            recordUsage(UsageEvent.transcription(
                provider: speech.provider,
                streaming: false,
                model: speech.liveModel,
                billedModel: speech.fileModel,
                audioSeconds: duration,
                latencyMs: latencyMs,
                succeeded: false,
                failureCause: APIFailureCause.classify(error)
            ))
            meetingFeedback = String(localized: "Échec de la transcription : l'audio est conservé, tu peux réessayer.")
        }
    }

    func saveMeetingDraftsForTermination() {
        var drafts = unsavedMeetingDrafts
        if let draft = currentMeetingDraft { drafts[draft.id] = draft }
        for (id, draft) in drafts {
            guard var latest = meetings.first(where: { $0.id == id }) else { continue }
            latest.title = draft.title
            latest.userNotes = draft.userNotes
            latest.enhancedNotes = draft.enhancedNotes
            latest.updatedAt = Date()
            saveMeeting(latest)
        }
    }

    func stopActiveMeetingRecordingForTermination() {
        guard recordingMeetingID != nil else { return }
        _ = meetingRecorder.stop()
        recordingMeetingID = nil
        recordingMeetingStartedAt = nil
    }

    /// Jugement en cours sur des mots corrigés (exposé pour les tests).
    private(set) var learning: Task<Void, Never>?

    /// Mots corrigés juste après une dictée : le modèle de correction décide lesquels méritent le dictionnaire,
    /// pour qu'une retouche sans intérêt (mot courant, faute de frappe) n'y entre pas.
    func considerLearning(_ candidates: [CorrectionLearner.Candidate], dictated: String, speech: SpeechRequest, traceID: String? = nil) {
        guard settings.learnCorrections, !candidates.isEmpty else { return }
        let previous = learning
        learning = Task {
            await previous?.value
            guard !Task.isCancelled, settings.learnCorrections,
                  let refused = try? store.refusedTerms() else { return }
            // La file précédente a pu ajouter ou refuser un terme pendant notre attente.
            var seen = Set<String>()
            let fresh = candidates.filter { candidate in
                let term = candidate.corrected.trimmingCharacters(in: .whitespacesAndNewlines)
                return !term.isEmpty && seen.insert(term.lowercased()).inserted
                    && !dictionary.contains { $0.term.caseInsensitiveCompare(term) == .orderedSame }
                    && !refused.contains { $0.caseInsensitiveCompare(term) == .orderedSame }
            }
            guard !fresh.isEmpty else { return }
            let judgement = await dependencies.judgeTerms(fresh, dictated, speech)
            for usage in judgement.usages { recordUsage(usage) }
            if let traceID {
                if (try? store.appendTraceCalls(id: traceID, calls: judgement.usages.map(DictationAPICall.init))) != nil {
                    traceRevision += 1
                }
            }
            guard !Task.isCancelled, settings.learnCorrections else { return }
            // Une réponse ne peut introduire un terme qui n'avait pas été proposé.
            learn(judgement.kept.filter { kept in fresh.contains { $0.corrected == kept.term } }, source: .fieldCorrection, candidates: fresh)
        }
    }

    /// Noms que la correction vient de réparer (« revenu quatre » → « RevenueCat ») : ceux qu'elle avait déjà réparés
    /// dans une autre dictée récente passent par le même juge que les mots corrigés à la main, puis sont appris.
    /// L'analyse de l'historique tourne hors du fil principal ; seules les nouvelles dictées sont analysées.
    func considerRepeatedFixes(raw: String, final: String, dictationID: String, speech: SpeechRequest, traceID: String? = nil) {
        guard settings.learnCorrections, raw != final else { return }
        let previous = learning
        learning = Task {
            await previous?.value
            guard !Task.isCancelled, settings.learnCorrections,
                  let refused = try? store.refusedTerms() else { return }
            let cutoff = Date().addingTimeInterval(-DictionaryInsights.window)
            let recent: [DictionaryInsights.Dictation] = history.compactMap { record in
                guard record.createdAt >= cutoff, !record.finalText.isEmpty else { return nil }
                return DictionaryInsights.Dictation(record)
            }
            let known = insightFixes
            // Même une longue dictée s'analyse hors du fil principal : la bulle ne doit pas saccader.
            let (index, fixes) = await Task.detached(priority: .utility) {
                let index = DictionaryInsights.fixIndex(recent, known: known)
                return (index, index[dictationID] ?? DictionaryInsights.fixes(raw: raw, final: final))
            }.value
            guard !Task.isCancelled, settings.learnCorrections else { return }
            insightFixes = index
            guard !fixes.isEmpty else { return }
            let ready = DictionaryInsights.learnable(fixes, currentID: dictationID, recent: recent, fixes: index,
                                                     dictionary: dictionary, refused: refused)
                .filter { !judgedOut.contains(DictionaryInsights.key($0.written)) }
            guard !ready.isEmpty else { return }
            let candidates = ready.prefix(CorrectionLearner.maxTermsPerDictation)
                .map { CorrectionLearner.Candidate(heard: $0.heard, corrected: $0.written) }
            let judgement = await dependencies.judgeTerms(candidates, raw, speech)
            for usage in judgement.usages { recordUsage(usage) }
            if let traceID, !judgement.usages.isEmpty {
                if (try? store.appendTraceCalls(id: traceID, calls: judgement.usages.map(DictationAPICall.init))) != nil {
                    traceRevision += 1
                }
            }
            guard !Task.isCancelled, settings.learnCorrections else { return }
            let kept = judgement.kept.filter { kept in candidates.contains { $0.corrected == kept.term } }
            // Un juge qui a répondu a tranché : ses refus valent jusqu'au prochain lancement. Sans réponse, rien n'est noté.
            if judgement.usages.contains(where: \.succeeded) {
                for candidate in candidates where !kept.contains(where: { $0.term == candidate.corrected }) {
                    judgedOut.insert(DictionaryInsights.key(candidate.corrected))
                }
            }
            learn(kept, source: .repeatedFix, candidates: candidates)
        }
    }

    /// Mots appris seuls depuis le lancement, du plus récent au plus ancien : le menu propose de les retirer.
    private(set) var recentlyLearned: [String] = []

    /// Noms de la dictée qui vient de finir écrits de plusieurs façons dans les dictées récentes (« Testflight » puis
    /// « TestFlight ») : la graphie marquée passe par le même juge, puis est apprise, comme un nom réparé. L'analyse,
    /// limitée aux dictées qui contiennent ces noms, tourne hors du fil principal.
    func considerSpellings(final: String, dictationID: String, speech: SpeechRequest, traceID: String? = nil) {
        guard settings.learnCorrections, !final.isEmpty else { return }
        let previous = learning
        learning = Task {
            await previous?.value
            guard !Task.isCancelled, settings.learnCorrections,
                  let refused = try? store.refusedTerms() else { return }
            let cutoff = Date().addingTimeInterval(-DictionaryInsights.window)
            var recent: [DictionaryInsights.Dictation] = history.compactMap { record in
                guard record.createdAt >= cutoff, !record.finalText.isEmpty else { return nil }
                return DictionaryInsights.Dictation(record)
            }
            if !recent.contains(where: { $0.id == dictationID }) {
                recent.append(DictionaryInsights.Dictation(id: dictationID, date: Date(), raw: final, final: final))
            }
            let entries = dictionary
            let found = await Task.detached(priority: .utility) {
                DictionaryInsights.learnableSpellings(final: final, recent: recent, dictionary: entries, refused: refused)
            }.value
            let ready = found.filter { !judgedOut.contains(DictionaryInsights.key($0.written)) }
            guard !Task.isCancelled, settings.learnCorrections, !ready.isEmpty else { return }
            let candidates = ready.map { CorrectionLearner.Candidate(heard: $0.heard, corrected: $0.written) }
            let judgement = await dependencies.judgeTerms(candidates, final, speech)
            for usage in judgement.usages { recordUsage(usage) }
            if let traceID, !judgement.usages.isEmpty {
                if (try? store.appendTraceCalls(id: traceID, calls: judgement.usages.map(DictationAPICall.init))) != nil {
                    traceRevision += 1
                }
            }
            guard !Task.isCancelled, settings.learnCorrections else { return }
            let kept = judgement.kept.filter { kept in candidates.contains { $0.corrected == kept.term } }
            if judgement.usages.contains(where: \.succeeded) {
                for candidate in candidates where !kept.contains(where: { $0.term == candidate.corrected }) {
                    judgedOut.insert(DictionaryInsights.key(candidate.corrected))
                }
            }
            learn(kept, source: .spelling, candidates: candidates)
        }
    }

    /// « Tout ajouter » : chaque suggestion est acceptée, comme un clic sur son bouton.
    func acceptAllSuggestions() {
        for suggestion in dictionaryInsights.suggestions { acceptSuggestion(suggestion) }
    }

    /// Mots retenus après une dictée, ajoutés au dictionnaire avec le juge qui les a retenus, ce qui avait été
    /// entendu (`candidates`) et d'où ils viennent.
    func learn(_ terms: [LearnedTerm], source: DictionarySource = .fieldCorrection, candidates: [CorrectionLearner.Candidate] = []) {
        guard settings.learnCorrections, let refused = try? store.refusedTerms() else { return }
        var known = Set(dictionary.map { $0.term.lowercased() })
        var added: [String] = []
        for learned in terms {
            let term = learned.term.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !term.isEmpty, !known.contains(term.lowercased()),
                  !refused.contains(where: { $0.caseInsensitiveCompare(term) == .orderedSame }) else { continue }
            let heard = candidates.first { $0.corrected == learned.term }?.heard
            if persist("ajout au dictionnaire", { try store.addTerm(term, origin: .learned(learned.judge), heard: heard, source: source) }) {
                known.insert(term.lowercased())
                added.append(term)
            }
        }
        guard !added.isEmpty else { return }
        recentlyLearned = Array((added.reversed() + recentlyLearned.filter { !added.contains($0) }).prefix(5))
        reloadDictionary()
        sync.scheduleSyncIfEnabled(model: self)
        coordinator.notifyLearned(added)
    }

    /// Oui dans la bulle : le mot appris reste, et la confirmation est notée sans changer son origine.
    func confirmLearnedTerm(_ term: String) {
        persist("confirmation d'un mot") { try store.confirmLearnedTerm(term) }
        reloadDictionary()
        sync.scheduleSyncIfEnabled(model: self)
    }

    /// Retire un mot par son nom (menu de la barre : mot appris à tort).
    func removeTerm(named term: String) {
        guard let entry = dictionary.first(where: { $0.term.caseInsensitiveCompare(term) == .orderedSame }) else { return }
        deleteTerm(entry)
    }

    /// Non dans la bulle : le mot sort du dictionnaire et ne sera plus proposé.
    func refuseLearnedTerm(_ term: String) {
        removeTerm(named: term)
        guard !dictionary.contains(where: { $0.term.caseInsensitiveCompare(term) == .orderedSame }) else { return }
        persist("refus d'un mot") { try store.rememberRefusal(term) }
        insightsInputsRevision &+= 1
        sync.scheduleSyncIfEnabled(model: self)
    }

    // MARK: Suggestions du dictionnaire

    /// Recalcule suggestions et usage hors du fil principal ; un calcul en cours est abandonné au profit du nouveau.
    func refreshDictionaryInsights() {
        guard insightsRequestedRevision != insightsInputsRevision else { return }
        insightsRequestedRevision = insightsInputsRevision
        insightsTask?.cancel()
        let dictations = history.map(DictionaryInsights.Dictation.init)
        let entries = dictionary
        let refused = (try? store.refusedTerms()) ?? []
        let known = insightFixes
        insightsTask = Task {
            let result = await Task.detached(priority: .utility) {
                DictionaryInsights.analyze(dictations, dictionary: entries, refused: refused, known: known)
            }.value
            guard !Task.isCancelled else { return }
            insightFixes = result.fixes
            if dictionaryInsights != result.report { dictionaryInsights = result.report }
        }
    }

    /// « Ajouter » ou « Corriger » sur une suggestion : le terme entre au dictionnaire comme ajouté par toi, ou
    /// l'entrée prend la nouvelle écriture.
    func acceptSuggestion(_ suggestion: DictionaryInsights.Suggestion) {
        switch suggestion.reason {
        case .respell(let entryID, _, _, _):
            guard let entry = dictionary.first(where: { $0.id == entryID }) else { return }
            _ = renameTerm(entry, to: suggestion.term)
        case .repeatedFix(let heard, _):
            persist("ajout au dictionnaire") {
                try store.addTerm(suggestion.term, origin: .user, heard: heard.first, source: .suggestion)
            }
            reloadDictionary()
            sync.scheduleSyncIfEnabled(model: self)
        case .spellings:
            persist("ajout au dictionnaire") { try store.addTerm(suggestion.term, origin: .user, source: .suggestion) }
            reloadDictionary()
            sync.scheduleSyncIfEnabled(model: self)
        }
        dictionaryInsights.suggestions.removeAll { $0.id == suggestion.id }
    }

    /// « Ignorer » : le terme proposé est refusé, comme « Non » dans la bulle ; il ne sera ni reproposé ni appris.
    func ignoreSuggestion(_ suggestion: DictionaryInsights.Suggestion) {
        persist("refus d'une suggestion") { try store.rememberRefusal(suggestion.term) }
        dictionaryInsights.suggestions.removeAll { $0.id == suggestion.id }
        insightsInputsRevision &+= 1
        sync.scheduleSyncIfEnabled(model: self)
    }

    /// Nouvelle écriture d'une entrée, origine et date gardées. false : vide, ou déjà prise par une autre entrée.
    @discardableResult
    func renameTerm(_ entry: DictionaryEntry, to term: String) -> Bool {
        let cleaned = term.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return false }
        guard cleaned != entry.term else { return true }
        var renamed = false
        persist("modification d'un mot") { renamed = try store.renameTerm(id: entry.id, to: cleaned) }
        if renamed {
            reloadDictionary()
            sync.scheduleSyncIfEnabled(model: self)
        }
        return renamed
    }

    /// Services mis de côté et relais pris à leur place, en clair (menu, Fournisseurs).
    func relayLines() -> [String] {
        health.downServices().map { service in
            if service == ServiceHealth.deepSeek {
                let relay = TextCleaner.plan(speechRequest(context: nil)).steps.first { !$0.hasPrefix(ServiceHealth.deepSeek) }
                return relay.map { String(localized: "DeepSeek en pause : correction via \($0)") } ?? String(localized: "DeepSeek en pause : texte inséré sans correction")
            }
            let provider = ProviderID.allCases.first { ServiceHealth.voice($0) == service }
            let name = provider?.displayName ?? service
            guard let provider else { return String(localized: "\(name) en pause") }
            guard let relay = voiceRelayModel(for: provider), hasKey(relay.provider) else { return String(localized: "\(name) en pause") }
            return String(localized: "\(name) en pause : voix via \(relay.provider.displayName)")
        }
    }

    func recordUsage(_ event: UsageEvent) {
        guard !usage.contains(where: { $0.id == event.id }) || pendingUsage[event.id] != nil else { return }
        var recorded = pendingUsage[event.id] ?? event
        do {
            try store.insertUsage(recorded)
            pendingUsage.removeValue(forKey: event.id)
        } catch {
            // Un appel peut déjà avoir été sauvegardé par un autre chemin. Sa version
            // persistée reste la référence ; tout autre échec garde l'appel en attente.
            if let stored = (try? store.usageEvents())?.first(where: { $0.id == event.id }) {
                recorded = stored
                pendingUsage.removeValue(forKey: event.id)
            } else {
                pendingUsage[event.id] = recorded
            }
        }
        usage.removeAll { $0.id == event.id }
        // Du plus récent au plus ancien, même quand deux dictées se chevauchent (un appel est daté de son début).
        usage.insert(recorded, at: usage.firstIndex { $0.createdAt <= recorded.createdAt } ?? usage.endIndex)
    }

    func retrySavingUsage() {
        for event in Array(pendingUsage.values) { recordUsage(event) }
        if usageLoadFailed { reloadUsage() }
    }

    func usageEvents(for period: StatsPeriod, now: Date = Date(), calendar: Calendar = .current) -> [UsageEvent] {
        derivedUsage("events", period: period, now: now, calendar: calendar) {
            UsagePresentation.events(usage, for: period, now: now, calendar: calendar)
        }
    }

    /// Résultat gardé pour cette liste d'appels, cette période et cette minute. Lire `usage` d'abord : l'écran
    /// reste abonné aux appels même quand le résultat vient du cache.
    private func derivedUsage<T>(_ name: String, period: StatsPeriod, now: Date, calendar: Calendar, _ compute: () -> T) -> T {
        _ = usage
        let key = "\(name)|\(period)|\(Int(now.timeIntervalSinceReferenceDate / 60))|\(calendar.identifier)|\(calendar.timeZone.identifier)"
        if let cached = usageDerived[key] as? T { return cached }
        let value = compute()
        usageDerived[key] = value
        return value
    }

    func usageSummary(for period: StatsPeriod, now: Date = Date(), calendar: Calendar = .current) -> UsageSummary {
        derivedUsage("summary", period: period, now: now, calendar: calendar) {
            UsageSummary.make(events: usageEvents(for: period, now: now, calendar: calendar), period: .all, now: now, calendar: calendar)
        }
    }

    func fallbackSummary(for period: StatsPeriod, now: Date = Date(), calendar: Calendar = .current) -> FallbackSummary {
        derivedUsage("fallbacks", period: period, now: now, calendar: calendar) {
            FallbackSummary.make(events: usageEvents(for: period, now: now, calendar: calendar), period: .all, now: now, calendar: calendar)
        }
    }

    /// Appels ratés de la période, par fournisseur et par cause : la connexion du Mac, le fournisseur, ou une clé.
    func failureBreakdown(for period: StatsPeriod, now: Date = Date(), calendar: Calendar = .current) -> FailureBreakdown {
        derivedUsage("failures", period: period, now: now, calendar: calendar) {
            FailureBreakdown.make(events: usageEvents(for: period, now: now, calendar: calendar), period: .all, now: now, calendar: calendar)
        }
    }

    /// Relecture des clés en cours : une dictée qui attend sa clé la rejoint au lieu d'en relancer une.
    @ObservationIgnored private var keyRefresh: (token: UUID, task: Task<Void, Never>)?
    /// Attente maximale des clés par une dictée : un coffre qui ne répond plus ne retient jamais le raccourci.
    static let keyRefreshSeconds = 10.0
    /// Raccourcie par les tests.
    @ObservationIgnored var keyRefreshLimit = AppModel.keyRefreshSeconds
    /// Attente des clés par une dictée lancée pendant leur toute première lecture (lancement, relance après une
    /// mise à jour) : le micro écoute déjà, la dictée part dès qu'elles arrivent. Couvre tous les essais du coffre.
    static let firstKeysSeconds = 40.0
    /// Raccourcie par les tests.
    @ObservationIgnored var firstKeysLimit = AppModel.firstKeysSeconds

    /// Les clés du coffre n'ont encore jamais été lues et leur lecture est en cours : la clé n'est pas absente,
    /// elle arrive. La dictée ouvre le micro sans l'attendre.
    var keysArriving: Bool {
        dependencies.keyStore == .vault && keysLoadedAt == nil && keyRefresh != nil && (apiKey() ?? "").isEmpty
    }

    /// Relit les clés (fichier de l'app, ou coffre de secrets s'il est configuré).
    func refreshKeys() async {
        await startKeyRefresh().value
    }

    /// Relecture des clés, notée en cours dès son lancement et oubliée à sa fin.
    private func startKeyRefresh() -> Task<Void, Never> {
        let token = UUID()
        let task = Task { @MainActor in
            keysReachable = await dependencies.refreshKeys()
            keysLoadedAt = Date()
            if keyRefresh?.token == token { keyRefresh = nil }
        }
        keyRefresh = (token, task)
        return task
    }

    /// Nom d'une clé dans le coffre de secrets.
    func keyLocation(for account: String) -> String {
        APIKeys.Vault.names(for: account).first ?? account
    }

    /// Enregistre une clé et rafraîchit l'interface. Faux si l'enregistrement échoue.
    @discardableResult
    func storeKey(_ account: String, _ secret: String) async -> Bool {
        let value = secret.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, await dependencies.saveKey(account, value) else { return false }
        keysLoadedAt = Date()
        return true
    }

    /// Supprime une clé de ce Mac (le coffre se gère avec son propre outil).
    @discardableResult
    func deleteKey(_ account: String) async -> Bool {
        guard dependencies.keyStore.allowsDeletion, await dependencies.deleteKey(account) else { return false }
        keysLoadedAt = Date()
        return true
    }

    /// Clé utilisable : enregistrée et pas coupée dans Fournisseurs.
    func hasKey(account: String) -> Bool {
        key(account) != nil
    }

    /// Clé enregistrée, coupée ou non (liste des clés de Fournisseurs).
    func hasStoredKey(account: String) -> Bool {
        storedKey(account) != nil
    }

    /// Seule porte vers une clé à utiliser : une clé coupée dans Fournisseurs y est absente.
    func key(_ account: String) -> String? {
        guard isKeyEnabled(account) else { return nil }
        return storedKey(account)
    }

    /// Clé enregistrée, même coupée : pour l'afficher masquée ou la revérifier, jamais pour un appel.
    func storedKey(_ account: String) -> String? {
        // Le modèle local n'a pas de clé : son adresse en tient lieu, et elle vit dans les réglages.
        if account == CleanupModel.localAccount {
            return TextCleaner.localBase(settings.localModelURL) == nil ? nil : settings.localModelURL
        }
        _ = keysLoadedAt
        guard let value = dependencies.loadKey(account), !value.isEmpty else { return nil }
        return value
    }

    func isKeyEnabled(_ account: String) -> Bool {
        !settings.disabledKeys.contains(account)
    }

    /// Coupe ou rallume une clé. Coupée, elle reste enregistrée, mais aucun appel ne s'en sert.
    func setKeyEnabled(_ account: String, _ enabled: Bool) {
        guard isKeyEnabled(account) != enabled else { return }
        if enabled { settings.disabledKeys.remove(account) } else { settings.disabledKeys.insert(account) }
        saveSettings()
        if enabled { settleRelays() }
    }

    /// « xai-••••3f9a » : jamais la clé elle-même.
    func maskedKey(_ account: String) -> String {
        storedKey(account).map(APIKeyFormat.masked) ?? ""
    }

    /// Dernière lecture complète des soldes : l'écran Consommation ne les relit qu'au-delà de 5 minutes, ou plus
    /// tôt si les clés ont été relues depuis.
    private(set) var balancesLoadedAt: Date?

    func refreshBalancesIfStale() async {
        if let loaded = balancesLoadedAt, Date().timeIntervalSince(loaded) < 300,
           keysLoadedAt.map({ $0 <= loaded }) ?? true { return }
        await refreshBalances()
    }

    #if DEBUG
    /// Aperçu : soldes fictifs, tenus pour frais afin que l'écran Consommation ne les relise pas.
    func previewBalances(deepSeek: String?, account: XAIAccountStatus?, billing: XAIBilling?) {
        deepSeekBalance = deepSeek
        xaiAccount = account
        xaiBilling = billing
        balancesLoadedAt = Date()
    }
    #endif

    /// Soldes réels chez les fournisseurs (appels gratuits, jamais journalisés). Une lecture interrompue (écran
    /// quitté entre-temps) ne remplace rien.
    func refreshBalances() async {
        let deepSeekKey = key(CleanupModel.deepSeekAccount) ?? ""
        let xaiKey = key(ProviderID.xai.rawValue) ?? ""
        let deepSeek = deepSeekKey.isEmpty ? nil : await BalanceProbe.deepSeek(key: deepSeekKey)
        let account = xaiKey.isEmpty ? nil : await BalanceProbe.xai(key: xaiKey)
        var billing: XAIBilling?
        if let account, let management = key(APIKeys.xaiManagement) {
            billing = await BalanceProbe.xaiBilling(managementKey: management, teamID: account.teamID)
        }
        guard !Task.isCancelled else { return }
        deepSeekBalance = deepSeek
        xaiAccount = account
        xaiBilling = billing
        balancesLoadedAt = Date()
    }

    func open(_ section: AppSection) {
        selectedSection = section
        onOpenWindow?(section)
    }

    func selectProvider(_ provider: ProviderID) {
        guard provider != settings.provider else { return }
        // Le relais de la voix était chez le nouveau principal : l'ancien principal devient le relais.
        if ProviderCatalog.model(id: settings.voiceRelay, provider: provider) != nil {
            settings.voiceRelay = settings.liveModel
        }
        settings.provider = provider
        saveSettings()
    }

    // MARK: - Relais

    /// Relais pas encore choisis dans Fournisseurs › Modèles : dès qu'un relais est possible avec les clés actives,
    /// celui que l'ordre automatique prendrait est enregistré comme choix. Ensuite, il ne change plus qu'à la main :
    /// une clé coupée ou ajoutée ne le remplace pas.
    func settleRelays() {
        var changed = false
        let other = settings.provider.other
        if settings.voiceRelay.isEmpty, hasKey(other) {
            settings.voiceRelay = other.defaultLiveModel
            changed = true
        }
        if settings.cleanupRelay == .automatic, let relay = automaticCleanupRelay() {
            settings.cleanupRelay = relay
            changed = true
        }
        if changed { saveSettings() }
    }

    /// Relais que l'ordre automatique prendrait après le service principal, hors panne en cours ; nil sans second
    /// service possible.
    func automaticCleanupRelay() -> CleanupChoice? {
        var speech = speechRequest(context: nil)
        speech.cleanupRelay = .automatic
        speech.cleanupPrimaryDown = false
        let services = TextCleaner.services(speech)
        guard services.count > 1 else { return nil }
        return CleanupChoice(providerName: services[1].provider, model: services[1].model)
    }

    /// Relais de la correction tel qu'affiché dans Fournisseurs : le choix enregistré, ou tant qu'il n'y en a pas, celui
    /// que les clés actives permettraient (« Aucun relais » sinon).
    var displayedCleanupRelay: CleanupChoice {
        settings.cleanupRelay == .automatic ? automaticCleanupRelay() ?? .off : settings.cleanupRelay
    }

    /// Modèle relais de la voix quand `provider` est le principal : celui choisi dans Fournisseurs, le recommandé de
    /// l'autre fournisseur tant qu'aucun ne l'est ; nil pour « Aucun relais ».
    func voiceRelayModel(for provider: ProviderID) -> SpeechModel? {
        let other = provider.other
        if settings.voiceRelay == AppSettings.voiceRelayOff { return nil }
        return ProviderCatalog.model(id: settings.voiceRelay, provider: other)
            ?? ProviderCatalog.liveModel(id: other.defaultLiveModel, provider: other)
    }

    /// Relais de la voix choisi à la main (enregistré), même sans clé : pour signaler une clé qui manque.
    var chosenVoiceRelay: SpeechModel? {
        ProviderCatalog.model(id: settings.voiceRelay, provider: settings.provider.other)
    }

    func apiKey() -> String? {
        key(settings.provider.rawValue)
    }

    func hasKey(_ provider: ProviderID) -> Bool {
        hasKey(account: provider.rawValue)
    }

    func hasAnyKey() -> Bool {
        ProviderID.allCases.contains { hasKey($0) }
    }

    // MARK: - Premier lancement guidé

    /// Configuration guidée affichée à la place de la fenêtre principale : au premier lancement, ou rejouée
    /// depuis Réglages. Nil une fois terminée.
    var onboarding: OnboardingController?

    /// « Revoir la configuration » (Réglages) : le parcours complet, sans rien effacer ; on peut le quitter.
    func replayOnboarding() {
        onboarding?.suspend()
        onboarding = OnboardingController(model: self, step: .welcome, replay: true)
    }

    /// Fin (ou abandon d'une configuration rejouée) : la fenêtre principale revient.
    func completeOnboarding(openSettings: Bool = false) {
        onboarding?.suspend()
        onboarding = nil
        settings.onboardingCompleted = true
        settings.onboardingResume = ""
        saveSettings()
        selectedSection = openSettings ? .settings : .home
    }

    /// Pendant l'étape « Touche » : les appuis sur le raccourci sont comptés ici et aucune dictée ne démarre.
    var shortcutProbe: ShortcutProbe?

    /// Effets du raccourci, avant la dictée. Vrai : pris par le test de l'étape « Touche », aucune dictée ne
    /// démarre. Un test resté actif hors de son étape est rendu au lieu de bloquer la dictée pour toujours.
    func shortcutReceived(_ output: HotkeyOutput) -> Bool {
        if shortcutProbe != nil {
            guard onboarding?.step == .shortcut else {
                shortcutProbe = nil
                return shortcutReceived(output)
            }
            if output.pressedAt != nil { shortcutProbe?.notePress() }
            for effect in output.effects { shortcutProbe?.note(effect) }
            return true
        }
        if output.effects.contains(where: { $0 == .startPushToTalk || $0 == .startToggle }) {
            onboarding?.noteTrialPress()
        }
        return false
    }

    /// Issue de la dernière dictée terminée (maintien ou mains libres), sans aucun texte : l'essai du premier
    /// lancement y lit la réussite ou la cause d'un échec.
    struct DictationCompletion: Equatable {
        var serial: Int
        var outcome: DictationOutcome
        var dictationID: String?
    }

    private(set) var lastCompletion: DictationCompletion?

    func noteCompletion(_ trace: DictationTrace) {
        guard trace.origin != .retry else { return }
        lastCompletion = DictationCompletion(serial: (lastCompletion?.serial ?? 0) + 1, outcome: trace.outcome, dictationID: trace.dictationID)
    }

    /// Ce qui manque pour dicter (clé d'un fournisseur), à afficher au repos ; nil si tout est prêt.
    var setupWarning: String? {
        hasAnyKey() ? nil : String(localized: "Clé API manquante")
    }

    func hasCleanupKey() -> Bool {
        hasKey(account: CleanupModel.deepSeekAccount)
    }

    // MARK: - Mises à jour

    /// Installation en un clic d'une release (téléchargement, signature, remplacement, relance).
    let updater = UpdateInstaller()
    /// Release dont la fenêtre de mise à jour est ouverte : notes de version, installation et son avancement.
    var updateSheet: ReleaseInfo?
    /// Fichier de configuration ouvert, montré avant d'être appliqué (Réglages › Général › Importer, Finder, agent).
    var pendingConfigurationImport: ConfigurationImport?
    /// Recherche à la main en cours : la version trouvée s'ouvre dans sa fenêtre, pas dans la bulle.
    @ObservationIgnored private var checkingForUpdates = false

    /// Version plus récente trouvée par la vérification : rappelée une seule fois par version dans la bulle, quand
    /// elle se libère après une dictée ; jamais pendant la configuration guidée.
    func noteAvailableRelease(_ release: ReleaseInfo) {
        guard onboarding == nil, !checkingForUpdates,
              UpdateReminder.shouldRemind(release.version, lastReminded: settings.updateRemindedVersion) else { return }
        coordinator.offerUpdate(release)
    }

    /// Le rappel vient de paraître dans la bulle : il ne reviendra plus pour cette version.
    func noteUpdateReminded(_ version: SemanticVersion) {
        setDisplayChoice(\.updateRemindedVersion, version.description)
    }

    /// Ouvre la fenêtre sur la mise à jour : notes de version et bouton d'installation.
    func showUpdate(_ release: ReleaseInfo) {
        updateSheet = release
        onOpenWindow?(selectedSection)
    }

    /// Dictée mains libres lancée ou arrêtée sans le raccourci : menu de la barre des menus, bouton micro de la barre
    /// latérale. Arrêter avec Maj tenue envoie le message, comme le raccourci.
    func toggleHandsFreeDictation() {
        switch coordinator.phase {
        case .listening:
            hotkeys?.sessionEnded()
            let send = NSEvent.modifierFlags.contains(.shift)
            coordinator.enqueue { [coordinator] in coordinator.endCapture(sendAfterPaste: send) }
        case .starting:
            return
        case .idle, .finishing, .failure:
            hotkeys?.externalToggleStarted()
            coordinator.enqueue { [coordinator] in await coordinator.begin(.toggle) }
        }
    }

    /// « Nouveautés de cette version » (Réglages › Aide) : les notes de la version installée, dans la fenêtre de mise à
    /// jour, sans installation. Faux si GitHub ne les rend pas (hors ligne, version de développement).
    @discardableResult
    func showWhatsNew() async -> Bool {
        guard let version = BuildStatus.shared.version.flatMap(SemanticVersion.init),
              let release = await BuildStatus.fetchRelease(version) else {
            statusBanner = String(localized: "Nouveautés indisponibles pour l'instant : vérifie ta connexion.")
            return false
        }
        updateSheet = release
        return true
    }

    /// « Rechercher une mise à jour » (barre latérale, Réglages › Aide) : une version plus récente ouvre tout de suite la
    /// fenêtre de mise à jour, sans rappel dans la bulle ensuite.
    func checkForUpdates() {
        Task { @MainActor [weak self] in
            guard let self else { return }
            checkingForUpdates = true
            let release = await BuildStatus.shared.checkNow()
            checkingForUpdates = false
            guard let release else { return }
            noteUpdateReminded(release.version)
            showUpdate(release)
        }
    }

    /// « Mettre à jour » : installation en un clic, suivie dans la fenêtre de mise à jour. Si elle ne peut pas se faire
    /// ici (dossier non modifiable, release sans disque…), la page de la release s'ouvre à la place.
    func installUpdate(_ release: ReleaseInfo) {
        let status = BuildStatus.shared
        guard let version = status.version else { return }
        let started = updater.install(
            release, kind: status.kind, installed: version,
            isIdle: { [weak self] in self?.readyForUpdate == true },
            relaunchArguments: { [weak self] in self?.relaunchArguments() ?? ["--updated"] },
            // Fenêtre de mise à jour fermée par son état SwiftUI : macOS refuse de quitter tant qu'elle est en feuille.
            beforeQuit: { [weak self] in self?.updateSheet = nil }
        )
        if started { updateSheet = release }
    }

    /// Arguments de la nouvelle version : elle confirme la mise à jour par la bulle seule, sans rouvrir de fenêtre.
    func relaunchArguments() -> [String] {
        ["--updated"]
    }

    /// Versions publiées avant celle qui tourne, proposées dans Réglages › Aide › Mises à jour ; nil tant que GitHub
    /// ne les a pas rendues.
    var previousReleases: [ReleaseInfo]?

    /// Lit sur GitHub les versions précédentes. Faux sans réponse (hors ligne, GitHub limité).
    @discardableResult
    func loadPreviousReleases() async -> Bool {
        let status = BuildStatus.shared
        guard let all = await status.fetchHistory() else { return false }
        previousReleases = ReleaseCheck.previous(all, before: status.version.flatMap(SemanticVersion.init))
        return true
    }

    /// « Revenir à une version précédente » (Réglages › Aide), après confirmation : la même installation en un clic
    /// qu'une mise à jour, mêmes vérifications, pour exactement cette version plus ancienne. La version quittée n'est
    /// plus rappelée dans la bulle ; la barre latérale la propose toujours, pour revenir quand on veut.
    func revert(to release: ReleaseInfo) {
        let status = BuildStatus.shared
        guard let version = status.version, let current = SemanticVersion(version), release.version < current else { return }
        let started = updater.install(
            release, kind: status.kind, installed: version, target: release.version,
            isIdle: { [weak self] in self?.readyForUpdate == true },
            relaunchArguments: { [weak self] in self?.relaunchArguments() ?? ["--updated"] },
            beforeQuit: { [weak self] in self?.updateSheet = nil }
        )
        if started, UpdateReminder.shouldRemind(current, lastReminded: settings.updateRemindedVersion) {
            noteUpdateReminded(current)
        }
    }

    /// Version qui tournait avant l'installation qui vient de finir : la fenêtre de mise à jour, rouverte par la
    /// nouvelle version, termine son avancement (« Redémarrage » coché) au lieu d'afficher seulement les notes. Vide
    /// quand la version d'avant n'a rien noté (installée par une version qui ne le faisait pas encore).
    var updateCompletedFrom: String?
    /// Release d'une version, lue sur GitHub ; remplacée par les tests.
    @ObservationIgnored var fetchRelease: @Sendable (SemanticVersion) async -> ReleaseInfo? = { await BuildStatus.fetchRelease($0) }

    /// Premier lancement après une mise à jour en un clic. Fenêtre rouverte (elle était affichée) et installation
    /// notée par l'ancienne version : la fenêtre de mise à jour reprend là où elle s'était arrêtée. Sinon, la bulle
    /// le confirme, sans prendre le focus.
    func announceUpdated(showsWindow: Bool = false, completion: UpdateCompletion? = nil,
                         installed: String? = BuildStatus.shared.version) {
        if showsWindow, let completion {
            updateCompletedFrom = completion.previous
            updateSheet = completion.release
            return
        }
        let message = String(localized: "Wispad \(installed ?? "—") est installé")
        // Rien de noté (l'ancienne version ne le faisait pas encore) : les notes viennent de GitHub ; sans réponse, la
        // bulle seule.
        guard showsWindow, let version = installed.flatMap(SemanticVersion.init) else {
            coordinator.announce(message, relay: false)
            return
        }
        let fetch = fetchRelease
        Task { @MainActor [weak self] in
            guard let self else { return }
            guard let release = await fetch(version), release.version == version, updateSheet == nil else {
                coordinator.announce(message, relay: false)
                return
            }
            updateCompletedFrom = ""
            updateSheet = release
        }
    }

    // MARK: - Clés saisies dans Fournisseurs

    /// Brouillons de clés par compte : jamais enregistrés tant qu'ils ne sont pas vérifiés.
    var keyDrafts: [String: String] = [:]
    /// Dernier message par compte (« Clé enregistrée… », « Clé refusée… »). Jamais la clé elle-même.
    var keyMessages: [String: String] = [:]
    private(set) var verifyingKeys: Set<String> = []

    /// Adresse gratuite qui confirme qu'une clé est acceptée ; nil si le compte n'en a pas.
    static func validationURL(for account: String) -> URL? {
        switch account {
        case ProviderID.xai.rawValue: return ProviderID.xai.keyValidationURL
        case ProviderID.openAI.rawValue: return ProviderID.openAI.keyValidationURL
        case CleanupModel.deepSeekAccount: return URL(string: "https://api.deepseek.com/models")
        case CleanupModel.anthropicAccount: return AnthropicAPI.modelsURL
        case APIKeys.typesafe: return URL(string: "https://api.typesafe.ai/v1/models")
        case APIKeys.xaiManagement: return URL(string: "https://management-api.x.ai/auth/management-keys/validation")
        default: return nil
        }
    }

    /// Dernière vérification de chaque clé chez son fournisseur, par compte (jamais la clé elle-même).
    var keyChecks: [String: KeyCheck] = [:]

    /// Demande gratuite qui dit si le fournisseur accepte cette clé. Un compte sans adresse de vérification
    /// est accepté tel quel.
    private func check(_ key: String, account: String) async -> KeyCheck {
        guard let url = Self.validationURL(for: account) else { return .valid }
        var request = URLRequest(url: url)
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        AnthropicAPI.prepare(&request)
        request.timeoutInterval = 15
        do {
            return KeyCheck.from(httpStatus: try await dependencies.validateKey(request))
        } catch {
            return .offline
        }
    }

    /// Vérifie la clé saisie auprès du fournisseur, puis l'enregistre sous ce compte. Une clé refusée, non
    /// vérifiée ou modifiée pendant la vérification n'est jamais enregistrée.
    func verifyAndStoreKey(_ account: String) async {
        let draft = (keyDrafts[account] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !draft.isEmpty, !verifyingKeys.contains(account) else { return }
        verifyingKeys.insert(account)
        defer { verifyingKeys.remove(account) }
        keyMessages[account] = nil
        keyChecks[account] = .verifying
        func unchanged() -> Bool { (keyDrafts[account] ?? "").trimmingCharacters(in: .whitespacesAndNewlines) == draft }
        let result = await check(draft, account: account)
        guard unchanged() else {
            keyChecks[account] = nil
            return
        }
        switch result {
        case .rejected(let status):
            keyChecks[account] = result
            keyMessages[account] = String(localized: "Clé refusée (HTTP \(status)).")
            return
        case .unverified(let status):
            keyChecks[account] = result
            keyMessages[account] = String(localized: "Vérification impossible (HTTP \(status)) : clé non enregistrée.")
            return
        case .offline:
            keyChecks[account] = result
            keyMessages[account] = String(localized: "Réseau indisponible : clé non vérifiée, non enregistrée.")
            return
        case .valid, .missing, .verifying, .notSaved:
            break
        }
        guard await dependencies.saveKey(account, draft) else {
            keyChecks[account] = .notSaved
            keyMessages[account] = saveFailure(account)
            return
        }
        keysLoadedAt = Date()
        keyChecks[account] = .valid
        if unchanged() { keyDrafts[account] = nil }
        keyMessages[account] = String(localized: "Clé enregistrée \(dependencies.keyStore.place).")
    }

    /// Clé vérifiée mais pas enregistrée : une source distante se lit seulement, la clé s'ajoute avec son outil.
    func saveFailure(_ account: String) -> String {
        if usesRemoteKeySource {
            return String(localized: "Ta source de clés se lit seulement : ajoute \(keyLocation(for: account)) dans ton gestionnaire, puis recharge.")
        }
        return String(localized: "Impossible d'enregistrer la clé \(dependencies.keyStore.place).")
    }

    /// Clés lues sur un serveur ou dans un gestionnaire de secrets choisi dans Fournisseurs (lecture seule).
    var usesRemoteKeySource: Bool {
        _ = keysLoadedAt
        return dependencies.keyStore == .vault && !APIKeys.Vault.canWrite && APIKeys.Vault.remoteCommand() != nil
    }

    /// Change la source des clés (« nil » : fichier de ce Mac), puis relit toutes les clés.
    func setRemoteKeySource(_ command: String?) async {
        let defaults = UserDefaults.standard
        if let command {
            defaults.set("remote", forKey: "wispad.keystore")
            defaults.set(command, forKey: "wispad.remoteCommand")
        } else {
            defaults.removeObject(forKey: "wispad.keystore")
        }
        keysReachable = await APIKeys.reconfigure()
        keysLoadedAt = Date()
        settleRelays()
    }

    /// Revérifie chez le fournisseur une clé déjà enregistrée (premier lancement guidé), sans la réécrire.
    func recheckStoredKey(_ account: String) async {
        guard let key = dependencies.loadKey(account), !key.isEmpty, !verifyingKeys.contains(account) else { return }
        verifyingKeys.insert(account)
        defer { verifyingKeys.remove(account) }
        keyChecks[account] = .verifying
        let result = await check(key, account: account)
        // Clé remplacée ou retirée pendant la vérification : ce résultat ne la concerne plus.
        guard dependencies.loadKey(account) == key else {
            keyChecks[account] = nil
            return
        }
        keyChecks[account] = result
    }

    func removeKey(_ account: String) async {
        let removed = await deleteKey(account)
        if removed {
            keyChecks[account] = nil
            if settings.disabledKeys.remove(account) != nil { saveSettings() }
        }
        keysMessage = removed ? String(localized: "Clé \(APIKeys.title(account)) supprimée de ce Mac.") : String(localized: "Impossible de retirer la clé.")
    }

    // MARK: - Ajout d'une clé (Fournisseurs › Clés API)

    /// Clé en cours d'ajout : jamais enregistrée avant sa vérification.
    var newKeyDraft = ""
    /// Fournisseur choisi à la main, pour une clé que sa forme ne désigne pas (TypeSafe).
    var newKeyAccount: String?
    private(set) var addingKey = false
    /// Dernier message de la liste des clés (ajout, suppression). Jamais la clé elle-même.
    var keysMessage: String?

    /// Comptes à essayer pour cette clé, dans l'ordre. Vide : fournisseur à choisir, ou service non pris en charge.
    func candidateAccounts(for draft: String) -> [String] {
        switch APIKeyFormat.guess(draft) {
        case .account(let account): return [account]
        case .xai: return [ProviderID.xai.rawValue, APIKeys.xaiManagement]
        case .unsupported: return []
        case .unknown: return newKeyAccount.map { [$0] } ?? []
        }
    }

    /// Reconnaît le fournisseur de la clé collée, la vérifie chez lui seul, puis l'enregistre et l'active (elle
    /// remplace l'ancienne clé de ce compte). Une clé xAI refusée comme clé d'API est essayée comme clé de gestion,
    /// toujours chez xAI. Rien n'est enregistré sans vérification réussie, ni si la saisie change entre-temps.
    @discardableResult
    func addKey() async -> Bool {
        let draft = APIKeyFormat.normalize(newKeyDraft)
        guard !draft.isEmpty, !addingKey else { return false }
        if case .unsupported(let service) = APIKeyFormat.guess(draft) {
            keysMessage = String(localized: "Clé \(service) : Wispad ne s'en sert pas.")
            return false
        }
        let candidates = candidateAccounts(for: draft)
        guard let first = candidates.first else {
            keysMessage = String(localized: "Fournisseur non reconnu : choisis-le dans la liste.")
            return false
        }
        addingKey = true
        defer { addingKey = false }
        keysMessage = nil
        func unchanged() -> Bool { APIKeyFormat.normalize(newKeyDraft) == draft }
        var refusal: Int?
        for account in candidates {
            let result = await check(draft, account: account)
            guard unchanged() else { return false }
            switch result {
            case .valid:
                guard await dependencies.saveKey(account, draft) else {
                    keysMessage = saveFailure(account)
                    return false
                }
                keysLoadedAt = Date()
                keyChecks[account] = .valid
                keyMessages[account] = nil
                if settings.disabledKeys.remove(account) != nil { saveSettings() }
                newKeyDraft = ""
                newKeyAccount = nil
                keysMessage = String(localized: "Clé \(APIKeys.title(account)) ajoutée \(dependencies.keyStore.place).")
                return true
            case .rejected(let status):
                refusal = status
            case .offline:
                keysMessage = String(localized: "Réseau indisponible : clé non vérifiée, non enregistrée.")
                return false
            case .unverified(let status):
                keysMessage = String(localized: "Vérification impossible (HTTP \(status)) : clé non enregistrée.")
                return false
            case .missing, .verifying, .notSaved:
                return false
            }
        }
        keysMessage = String(localized: "Clé refusée par \(APIKeys.provider(first)) (HTTP \(refusal ?? 401)).")
        return false
    }

    /// Textes finaux déjà livrés dans cette application. Relu dans l'historique, sans copie supplémentaire.
    /// L'utilisateur accepte d'envoyer plus de contexte : 5 dictées sur 30 minutes, 1 500 caractères.
    func recentDictationTexts(bundleID: String?, now: Date = Date()) -> [String] {
        RecentDictationContext.texts(in: history, bundleID: bundleID, now: now, limit: 5, maxAge: 30 * 60, maxCharacters: 1_500)
    }

    /// Préchauffe les connexions TLS vers les hôtes de voix et de correction au début de l'écoute (0 USD).
    func prewarmConnections(for speech: SpeechRequest? = nil) {
        let target = speech ?? speechRequest(context: nil)
        if let hook = dependencies.prewarm {
            hook(target)
        } else if persistsSettings {
            TextCleaner.prewarm(for: target)
        }
    }

    func speechRequest(context: DictationContext?, includeRecentDictations: Bool = false) -> SpeechRequest {
        let chosen = ProviderCatalog.liveModel(id: settings.liveModel, provider: settings.provider)
        let priorTexts = includeRecentDictations ? recentDictationTexts(bundleID: context?.bundleID) : []
        let priorTerms = priorTexts.flatMap { ContextTerms.hints(from: $0) }
        let nearbyTerms = ContextTerms.hints(from: context?.nearbyText) + ContextTerms.hints(from: context?.selectedText)
        return SpeechRequest(
            provider: settings.provider,
            liveModel: chosen.id,
            fileModel: chosen.fileModel,
            apiKey: apiKey() ?? "",
            language: settings.language,
            keyterms: RecognitionHints.keyterms(dictionary: dictionary.map(\.term), context: nearbyTerms, prior: priorTerms),
            prompt: CorrectionPrompt.recognitionPrompt(appName: context?.appName, nearby: context?.nearbyText, language: settings.language),
            cleanupKey: key(CleanupModel.deepSeekAccount),
            fallbackKey: settings.provider == .openAI ? nil : key(ProviderID.openAI.rawValue),
            cleanupPrimaryDown: health.isDown(ServiceHealth.deepSeek),
            judgeKey: key(APIKeys.typesafe),
            cleanupChoice: settings.cleanupChoice,
            // Clé du modèle choisi absente ou coupée : nil, la correction reste automatique.
            chosenCleanupKey: settings.cleanupChoice.account.flatMap { key($0) },
            // Tant que le relais n'est pas choisi (`.automatic`), l'ordre automatique, celui que `settleRelays` retient.
            cleanupRelay: settings.cleanupRelay,
            relayCleanupKey: settings.cleanupRelay.account.flatMap { key($0) }
        )
    }

    /// Ce qui empêche une dictée de partir : clé absente ou coffre injoignable.
    /// `limit` : attente de la relecture, `keyRefreshLimit` par défaut.
    func voiceProblem(within limit: TimeInterval? = nil) async -> (outcome: DictationOutcome, message: String)? {
        // Clé coupée dans Fournisseurs : elle est là, inutile de relire le coffre.
        if !isKeyEnabled(settings.provider.rawValue), storedKey(settings.provider.rawValue) != nil {
            return (.keyUnavailable, String(localized: "Ta clé \(settings.provider.displayName) est coupée dans Fournisseurs."))
        }
        // Clé pas encore lue (démarrage) ou ajoutée depuis : une relecture suffit, celle en cours si elle existe.
        // Sans réponse dans `keyRefreshLimit`, le coffre est dit injoignable et la relecture continue seule.
        var reachable = keysReachable
        if (apiKey() ?? "").isEmpty {
            let refresh = keyRefresh?.task ?? startKeyRefresh()
            let answered = await DictationCoordinator.value(of: refresh, within: limit ?? keyRefreshLimit) != nil
            reachable = answered && keysReachable
        }
        guard let key = apiKey(), !key.isEmpty else {
            let provider = settings.provider.displayName
            switch dependencies.keyStore {
            case .vault:
                let name = keyLocation(for: settings.provider.rawValue)
                return (.keyUnavailable, reachable
                    ? String(localized: "Aucune clé \(provider) dans le coffre (\(name)).")
                    : String(localized: "Coffre de secrets injoignable : clé \(name) indisponible."))
            case .file:
                return (.keyUnavailable, reachable
                    ? String(localized: "Ajoute ta clé \(provider) dans Fournisseurs.")
                    : String(localized: "Clés illisibles sur ce Mac : clé \(provider) indisponible."))
            }
        }
        return nil
    }

    /// Ton réglé pour la catégorie de l'app où l'on dicte.
    /// Ton d'une catégorie : celui que l'utilisateur a choisi, sinon celui de la catégorie (DictationTone.defaultTone).
    func tone(kind: UsageKind) -> DictationTone {
        settings.tones[kind.rawValue] ?? DictationTone.defaultTone(for: kind)
    }

    /// Dans un navigateur, le titre de la fenêtre donne le site et donc la catégorie (X, Gmail, Discord…).
    func tone(bundleID: String?, appName: String?, windowTitle: String? = nil) -> DictationTone {
        tone(kind: UsageClassifier.classify(bundleIdentifier: bundleID, appName: appName, windowTitle: windowTitle))
    }

    /// Sélection entière à transformer, si la dictée est une consigne d'écriture et que le réglage le permet.
    func commandSelection(for transcript: String, context: DictationContext) -> String? {
        guard settings.selectionCommands, let selection = context.selectedText,
              !selection.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              selection.count <= SelectionCommand.maxSelectionCharacters,
              SelectionCommand.isCommand(transcript) else { return nil }
        return selection
    }

    /// Correction joignable : un modèle local fonctionne aussi hors connexion.
    var correctionReachable: Bool {
        guard settings.cleanupEnabled else { return false }
        if dependencies.isOnline() { return true }
        return settings.cleanupChoice.account == CleanupModel.localAccount
            && !settings.localModelURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Service qui corrige maintenant : le modèle choisi dans Fournisseurs s'il a sa clé, sinon l'ordre automatique
    /// (DeepSeek, puis OpenAI, puis le fournisseur de voix). nil sans clé.
    var correctionServiceName: String? {
        TextCleaner.services(speechRequest(context: nil)).first?.provider
    }

    /// Même dictée envoyée au relais de la voix choisi dans Fournisseurs (l'autre fournisseur), si sa clé est active.
    func voiceFallback(for speech: SpeechRequest) -> SpeechRequest? {
        guard let chosen = voiceRelayModel(for: speech.provider), let key = key(chosen.provider.rawValue) else { return nil }
        var fallback = speech
        fallback.provider = chosen.provider
        fallback.liveModel = chosen.id
        fallback.fileModel = chosen.fileModel
        fallback.apiKey = key
        return fallback
    }

    /// Relais d'une dictée dont le fournisseur de voix n'a pas répondu. Jamais hors connexion : il échouerait de
    /// même, et compterait une bascule ratée ; l'audio reste dans l'historique pour Retranscrire.
    func voiceRelay(for speech: SpeechRequest) -> SpeechRequest? {
        dependencies.isOnline() ? voiceFallback(for: speech) : nil
    }

    /// Réussite ou échec d'un service distant. Hors connexion, un échec ne dit rien du service : il n'est pas compté,
    /// sinon la dictée suivante, connexion revenue, partirait chez le relais sans raison.
    func recordHealth(_ service: String, succeeded: Bool) {
        guard succeeded || dependencies.isOnline() else { return }
        health.record(service, succeeded: succeeded)
    }

    /// Contrôle en arrière-plan des services mis de côté (appelé toutes les minutes). Hors connexion, aucun contrôle :
    /// il échouerait sans rien dire du service, et chaque essai raté s'ajouterait à Consommation.
    func checkDownServices() async {
        guard dependencies.isOnline() else { return }
        for service in health.downServices() {
            if service == ServiceHealth.deepSeek, let key = key(CleanupModel.deepSeekAccount) {
                if let usage = await dependencies.probeDeepSeek(key) {
                    recordUsage(usage)
                    recordHealth(service, succeeded: usage.succeeded)
                }
            } else if let provider = ProviderID.allCases.first(where: { ServiceHealth.voice($0) == service }),
                      let key = key(provider.rawValue),
                      await dependencies.probeVoice(provider, key) {
                health.record(service, succeeded: true)
            }
        }
    }

    /// Enregistre chaque appel facturable. Seule une correction retenue mesure la santé du service.
    func recordCleanup(_ outcome: CleanupOutcome, affectsHealth: Bool = true) {
        for usage in outcome.failedUsages + [outcome.usage].compactMap({ $0 }) { recordUsage(usage) }
        if affectsHealth { recordCleanupHealth(outcome) }
    }

    func recordCleanupHealth(_ outcome: CleanupOutcome) {
        for usage in outcome.failedUsages + [outcome.usage].compactMap({ $0 })
            where usage.api == .deepSeekCleanup && usage.failureCause != .cancelled {
            recordHealth(ServiceHealth.deepSeek, succeeded: usage.succeeded)
        }
    }

    /// Réduire le bruit et l'écho du micro : le traitement de la voix se prépare au repos, sans ouvrir le micro, pour
    /// que la dictée suivante démarre aussi vite qu'avec le micro standard. Sans le réglage, rien.
    func prepareVoiceIsolation() {
        let audio = dependencies.makeCapture()
        audio.inputDeviceUID = settings.microphoneUID.isEmpty ? nil : settings.microphoneUID
        audio.voiceIsolation = settings.voiceIsolation
        audio.prepareVoiceIsolation()
    }

    /// Résultat d'un ajout à la main, pour que l'écran montre l'entrée concernée et dise ce qui s'est passé.
    enum TermAddition: Equatable {
        case added(id: String)
        /// Le terme y était à la casse près : la nouvelle écriture remplace l'ancienne.
        case respelled(id: String, from: String)
        /// Le terme y était déjà, écrit pareil.
        case alreadyPresent(id: String)

        var id: String {
            switch self {
            case .added(let id), .respelled(let id, _), .alreadyPresent(let id): return id
            }
        }
    }

    /// Ajout à la main dans l'écran Dictionnaire : le mot est noté « ajouté par toi ». Un terme déjà présent à la
    /// casse près n'est jamais ignoré en silence : une autre écriture remplace l'ancienne, la même est signalée.
    @discardableResult
    func addTerm(_ term: String) -> TermAddition? {
        let cleaned = term.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return nil }
        if let existing = dictionary.first(where: { $0.term.caseInsensitiveCompare(cleaned) == .orderedSame }) {
            if existing.term == cleaned { return .alreadyPresent(id: existing.id) }
            return renameTerm(existing, to: cleaned) ? .respelled(id: existing.id, from: existing.term) : .alreadyPresent(id: existing.id)
        }
        persist("ajout au dictionnaire") { try store.addTerm(cleaned, origin: .user) }
        reloadDictionary()
        sync.scheduleSyncIfEnabled(model: self)
        return dictionary.first { $0.term.caseInsensitiveCompare(cleaned) == .orderedSame }.map { .added(id: $0.id) }
    }

    private func confirmDeletion(_ action: String, _ work: () throws -> Void) -> Bool {
        guard persist(action, work) else {
            statusBanner = String(localized: "Suppression impossible. Les données sont conservées. Réessaie dans un instant.")
            return false
        }
        return true
    }

    func deleteTerm(_ entry: DictionaryEntry) {
        guard confirmDeletion("retrait du dictionnaire", { try store.deleteTerm(id: entry.id) }) else { return }
        recentlyLearned.removeAll { $0.caseInsensitiveCompare(entry.term) == .orderedSame }
        dictionary.removeAll { $0.id == entry.id }
        sync.scheduleSyncIfEnabled(model: self)
    }

    func deleteHistory(_ record: DictationRecord) {
        guard confirmDeletion("suppression d'une dictée", { try store.deleteDictation(id: record.id) }) else { return }
        if historyPlayer.recordID == record.id { historyPlayer.close() }
        if let path = record.audioPath { removeLocalAudio(at: path) }
        history.removeAll { $0.id == record.id }
        sync.scheduleSyncIfEnabled(model: self)
    }

    func deleteAllHistory() {
        guard confirmDeletion("suppression de l'historique", { try store.deleteAllDictations() }) else { return }
        historyPlayer.close()
        for record in history {
            if let path = record.audioPath { removeLocalAudio(at: path) }
        }
        history.removeAll()
        sync.scheduleSyncIfEnabled(model: self)
    }

    func removeLocalAudio(at path: String) {
        do {
            try FileManager.default.removeItem(atPath: path)
        } catch CocoaError.fileNoSuchFile {
            return
        } catch {
            statusBanner = String(localized: "Un fichier audio n’a pas pu être effacé de ce Mac.")
        }
    }

    /// Note ce qui a vraiment été dit, avec ce que Wispad a entendu et écrit et une copie de l'audio.
    @discardableResult
    func reportError(_ record: DictationRecord, expected: String) -> Bool {
        let said = expected.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !said.isEmpty else { return false }
        let report = ErrorReport(
            dictationID: record.id, dictatedAt: record.createdAt, expected: said,
            heard: record.rawText, written: record.finalText, alternative: record.alternativeText,
            language: settings.language.rawValue,
            provider: record.provider, model: record.model, durationSeconds: record.durationSeconds
        )
        let saved = persist("signalement d'une erreur") {
            try ErrorReportArchive.save(report, audio: record.audioPath.map { URL(fileURLWithPath: $0) }, in: reportsDirectory)
        }
        statusBanner = saved
            ? String(localized: "Erreur notée sur ce Mac. Elle servira à vérifier les prochains réglages.")
            : String(localized: "L'enregistrement local a échoué.")
        return saved
    }

    func errorReport(for record: DictationRecord) -> ErrorReport? {
        ErrorReportArchive.report(for: record.id, in: reportsDirectory)
    }

    func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        statusBanner = String(localized: "Texte copié.")
    }

    func play(_ record: DictationRecord) {
        switch coordinator.phase {
        case .starting, .listening:
            statusBanner = String(localized: "Termine la dictée avant d'écouter un audio.")
            return
        default: break
        }
        guard let path = record.audioPath, FileManager.default.fileExists(atPath: path) else {
            historyPlayer.close()
            statusBanner = String(localized: "L'audio n'est plus disponible.")
            return
        }
        do {
            try historyPlayer.play(recordID: record.id, url: URL(fileURLWithPath: path))
        } catch {
            statusBanner = String(localized: "Lecture impossible.")
        }
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        do {
            try dependencies.setLaunchAtLogin(enabled)
            noteLaunchAtLogin()
            saveSettings()
        } catch {
            noteLaunchAtLogin()
            statusBanner = String(localized: "Ouverture à la connexion refusée.")
        }
    }

    /// État réel relu juste après un changement : plus récent que toute lecture encore en route, qui ne le remplacera
    /// pas.
    private func noteLaunchAtLogin() {
        let serial = startPermissionRead()
        let enabled = dependencies.launchAtLogin()
        if permissionOrder.accepts(serial, for: .launchAtLogin) { settings.launchAtLogin = enabled }
    }

    /// Ordre des lectures d'autorisation affichées, ici et au premier lancement guidé : une réponse lente n'efface
    /// jamais une valeur donnée par une lecture partie après elle.
    @ObservationIgnored private var permissionOrder = PermissionReadOrder()
    /// Lecture hors du fil principal en route : les demandes faites pendant ce temps n'en lancent pas d'autre, mais une
    /// seule relecture, juste après elle.
    @ObservationIgnored private(set) var readingPermissions = false
    @ObservationIgnored private var permissionsRereadRequested = false

    /// Numéro d'une lecture d'autorisation qui part (`PermissionReadOrder`), ici ou au premier lancement guidé.
    func startPermissionRead() -> Int {
        permissionOrder.start()
    }

    /// Relecture sur place : au lancement, quand l'écoute du clavier perd une autorisation, et juste après une action
    /// (Autoriser, export du diagnostic) dont l'écran ou le rapport dépend aussitôt. Seule une valeur qui change touche
    /// à l'interface.
    func refreshPermissions() {
        let serial = startPermissionRead()
        apply(dependencies.permissions(), read: serial)
    }

    /// Retour dans Wispad, fenêtre ou Réglages qui s'ouvrent : les mêmes lectures, faites hors du fil principal (la
    /// plupart interrogent macOS, une dizaine de millisecondes chacune), puis appliquées. Rien ne fige la fenêtre qui
    /// revient au premier plan ni l'écran qui s'ouvre. Jamais deux à la fois : demandées pendant une lecture, elles sont
    /// faites ensemble par une seule relecture, partie après elles.
    func refreshPermissionsInBackground() {
        guard !readingPermissions else {
            permissionsRereadRequested = true
            return
        }
        readingPermissions = true
        let serial = startPermissionRead()
        let read = dependencies.permissionsOffMain
        Task { [weak self] in
            let reading = await read()
            guard let self else { return }
            self.readingPermissions = false
            self.apply(reading, read: serial)
            if self.permissionsRereadRequested {
                self.permissionsRereadRequested = false
                self.refreshPermissionsInBackground()
            }
        }
    }

    /// Accessibilité et surveillance des entrées données par la lecture `serial` (ici ou au premier lancement guidé),
    /// retenues seulement si aucune lecture partie après elle ne les a déjà données.
    func applyTrust(accessibility: Bool, inputMonitoring: Bool, read serial: Int) {
        if permissionOrder.accepts(serial, for: .accessibility), accessibilityTrusted != accessibility {
            accessibilityTrusted = accessibility
        }
        if permissionOrder.accepts(serial, for: .inputMonitoring), inputMonitoringTrusted != inputMonitoring {
            inputMonitoringTrusted = inputMonitoring
        }
    }

    private func apply(_ reading: PermissionReading, read serial: Int) {
        if permissionOrder.accepts(serial, for: .microphone), microphoneStatus != reading.microphone {
            microphoneStatus = reading.microphone
        }
        applyTrust(accessibility: reading.accessibility, inputMonitoring: reading.inputMonitoring, read: serial)
        if permissionOrder.accepts(serial, for: .launchAtLogin), settings.launchAtLogin != reading.launchAtLogin {
            settings.launchAtLogin = reading.launchAtLogin
        }
    }

    private static let audioPurgeQueue = BlockingQueue(label: "wispad.audio-purge", qos: .utility)

    func purgeAudio() {
        let files: [StoredAudio] = history.compactMap { record in
            guard let path = record.audioPath else { return nil }
            return StoredAudio(
                id: record.id,
                path: path,
                bytes: StoredAudio.bytes(atPath: path),
                createdAt: record.createdAt,
                expiresAt: record.audioExpiresAt
            )
        }
        let victims = RetentionPolicy.idsToDelete(
            files: files,
            now: Date(),
            maxBytes: max(1_000_000, settings.maxStorageMB * 1_048_576)
        )
        guard !victims.isEmpty else { return }
        guard confirmDeletion("purge des audios", { try store.clearAudio(ids: victims) }) else { return }
        // Audio de chaque dictée, lu une fois : chercher chaque victime dans tout l'historique était quadratique.
        let audioPaths = Dictionary(history.map { ($0.id, $0.audioPath) }, uniquingKeysWith: { first, _ in first })
        clearAudioInHistory(ids: victims)
        for id in victims {
            if let path = audioPaths[id] ?? nil {
                removeLocalAudio(at: path)
            }
        }
    }

    /// Purge les fichiers audio expirés hors du fil principal (`stat` et suppression disque sur `BlockingQueue`),
    /// puis met à jour l'historique en mémoire sans relire toute la table SQLite.
    func purgeAudioOffMain() async {
        let candidates: [(id: String, path: String, createdAt: Date, expiresAt: Date?)] = history.compactMap { record in
            guard let path = record.audioPath else { return nil }
            return (record.id, path, record.createdAt, record.audioExpiresAt)
        }
        guard !candidates.isEmpty else { return }
        let now = Date()
        let maxBytes = max(1_000_000, settings.maxStorageMB * 1_048_576)
        let victims: [String] = await Self.audioPurgeQueue.run {
            let files = candidates.map { item in
                StoredAudio(
                    id: item.id,
                    path: item.path,
                    bytes: StoredAudio.bytes(atPath: item.path),
                    createdAt: item.createdAt,
                    expiresAt: item.expiresAt
                )
            }
            return RetentionPolicy.idsToDelete(files: files, now: now, maxBytes: maxBytes)
        }
        guard !victims.isEmpty else { return }
        guard confirmDeletion("purge des audios", { try store.clearAudio(ids: victims) }) else { return }
        let audioPaths = Dictionary(history.map { ($0.id, $0.audioPath) }, uniquingKeysWith: { first, _ in first })
        let pathsToDelete = victims.compactMap { audioPaths[$0] ?? nil }
        clearAudioInHistory(ids: victims)
        let failed = await Self.audioPurgeQueue.run {
            var hadError = false
            for path in pathsToDelete {
                do {
                    try FileManager.default.removeItem(atPath: path)
                } catch CocoaError.fileNoSuchFile {
                    continue
                } catch {
                    hadError = true
                }
            }
            return hadError
        }
        if failed {
            statusBanner = String(localized: "Un fichier audio n’a pas pu être effacé de ce Mac.")
        }
    }

    func samples(for period: StatsPeriod) -> [DictationSample] {
        let all = history.map {
            DictationSample(
                createdAt: $0.createdAt,
                wordCount: $0.wordCount,
                durationSeconds: $0.durationSeconds,
                usageCategory: $0.usageCategory
            )
        }
        return StatsCalculator.filter(samples: all, period: period, now: Date())
    }

    /// Résumé de la barre latérale mis en cache par révision d'historique et par jour.
    func sidebarDigest(now: Date = Date(), calendar: Calendar = .current) -> SidebarDigest {
        _ = historyRevision
        let dayStamp = Int(calendar.startOfDay(for: now).timeIntervalSinceReferenceDate)
        let key = "sidebar|\(historyRevision)|\(dayStamp)|\(calendar.timeZone.identifier)"
        if let cached = historyDerived[key] as? SidebarDigest { return cached }
        let digest = SidebarDigest.make(records: history, now: now, calendar: calendar)
        historyDerived[key] = digest
        return digest
    }

    /// Données d'Accueil calculées en une passe et mises en cache par période et par minute.
    func homeSnapshot(for period: StatsPeriod, now: Date = Date(), calendar: Calendar = .current) -> HomeSnapshot {
        _ = historyRevision
        let typingWPM = settings.typingWPM
        let minute = Int(now.timeIntervalSinceReferenceDate / 60)
        let key = "home|\(historyRevision)|\(period.rawValue)|\(Int(typingWPM.rounded()))|\(minute)|\(calendar.timeZone.identifier)"
        if let cached = historyDerived[key] as? HomeSnapshot { return cached }
        let snapshot = HomeSnapshot.make(history: history, period: period, typingWPM: typingWPM, now: now, calendar: calendar)
        historyDerived[key] = snapshot
        return snapshot
    }

    /// Groupes journaliers de l'Historique mis en cache par recherche et filtre actif.
    func historyDayGroups(query: String, filter: HistoryFilter?) -> [DayGroup] {
        _ = historyRevision
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let filterKey = filter.map { "\($0.title):\($0.dictations.count):\($0.dictations.sorted().joined(separator: ","))" } ?? ""
        let key = "history|\(historyRevision)|\(needle)|\(filterKey)"
        if let cached = historyDerived[key] as? [DayGroup] { return cached }
        let scoped = filter.map { active in history.filter { active.dictations.contains($0.id) } } ?? history
        let filtered = needle.isEmpty ? scoped : scoped.filter { $0.matches(search: needle) }
        let groups = DayGroup.make(filtered)
        historyDerived[key] = groups
        return groups
    }

    /// Seul le fil sans recherche vit dans le cache du modèle. La vue ne garde qu’une réponse filtrée.
    func historyStreamEntries() -> [StreamEntry] {
        _ = historyRevision
        if let cached = historyDerived["stream"] as? [StreamEntry] { return cached }
        let entries = StreamEntry.make(historyDayGroups(query: "", filter: nil))
        historyDerived["stream"] = entries
        return entries
    }
}

struct HistoryStreamRequest: Equatable, Sendable {
    let revision: Int
    let query: String
    let filter: HistoryFilter?
    let needsAttention: Bool

    var isFiltered: Bool { !query.isEmpty || needsAttention || filter != nil }

    /// Utilise le même prédicat que l’historique, y compris les fragments de mots
    /// et les deux transcriptions. Un nouveau caractère annule le travail précédent.
    func entries(in records: [DictationRecord]) async throws -> [StreamEntry] {
        let task = Task.detached(priority: .userInitiated) {
            var matches: [DictationRecord] = []
            for (index, record) in records.enumerated() {
                if index.isMultiple(of: 64) { try Task.checkCancellation() }
                if let filter, !filter.dictations.contains(record.id) { continue }
                if needsAttention {
                    switch InsertionStatus(rawValue: record.insertionStatus) {
                    case .transcriptionFailed, .failed, .noTarget, .refusedSecure, .pending, .pasteSent: break
                    default: continue
                    }
                }
                if query.isEmpty || record.matches(search: query) { matches.append(record) }
            }
            try Task.checkCancellation()
            return StreamEntry.make(DayGroup.make(matches))
        }
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: { task.cancel() }
    }
}

/// Élément plat du fil des dictées.
enum StreamEntry: Identifiable, Equatable, Sendable {
    case header(day: Date, title: String, count: Int)
    case record(record: DictationRecord, isLastInDay: Bool)

    static func make(_ groups: [DayGroup]) -> [StreamEntry] {
        var entries: [StreamEntry] = []
        entries.reserveCapacity(groups.reduce(groups.count) { $0 + $1.records.count })
        for group in groups {
            entries.append(.header(day: group.day, title: group.title, count: group.records.count))
            for (index, record) in group.records.enumerated() {
                entries.append(.record(record: record, isLastInDay: index == group.records.count - 1))
            }
        }
        return entries
    }

    var id: String {
        switch self {
        case .header(let day, _, _): return "day-\(Int(day.timeIntervalSinceReferenceDate))"
        case .record(let record, _): return record.id
        }
    }
}

/// Instantané précalculé de l'écran Accueil : zéro boucle sur tout l'historique dans `HomeView.body`.
struct HomeSnapshot {
    struct BarPoint: Identifiable {
        var date: Date
        var words: Int
        var label: String
        var id: Date { date }
    }

    struct AppShare: Identifiable {
        var id: String
        var name: String
        var bundleID: String?
        var count: Int
    }

    var summary: StatsSummary
    var recordsCount: Int
    var bars: [BarPoint]
    var peakWords: Int
    var topApps: [AppShare]
    var span: UsageSpan?

    static func make(history: [DictationRecord], period: StatsPeriod, typingWPM: Double,
                     now: Date = Date(), calendar: Calendar = .current) -> HomeSnapshot {
        let start = period.startDate(now: now, calendar: calendar)
        let records = start.map { cutoff in history.filter { $0.createdAt >= cutoff } } ?? history
        let samples = records.map {
            DictationSample(
                createdAt: $0.createdAt,
                wordCount: $0.wordCount,
                durationSeconds: $0.durationSeconds,
                usageCategory: $0.usageCategory
            )
        }
        let summary = StatsCalculator.summary(samples: samples, typingWordsPerMinute: typingWPM)
        let axis = TimeAxis(period: period, earliest: records.last?.createdAt, now: now, calendar: calendar)
        var totals: [Date: Int] = [:]
        var appCounts: [String: AppShare] = [:]
        for record in records {
            if let bucket = axis.bucket(of: record.createdAt) {
                totals[bucket, default: 0] += record.wordCount
            }
            let appKey = record.targetBundle ?? record.targetApp ?? "?"
            if appCounts[appKey] == nil {
                appCounts[appKey] = AppShare(
                    id: appKey,
                    name: record.targetApp ?? String(localized: "Application inconnue"),
                    bundleID: record.targetBundle,
                    count: 0
                )
            }
            appCounts[appKey]?.count += 1
        }
        let labelFormat = axis.labelFormat
        let bars = axis.starts.map { date in
            BarPoint(date: date, words: totals[date] ?? 0, label: date.formatted(labelFormat))
        }
        let peak = bars.map(\.words).max() ?? 0
        let topApps = appCounts.values
            .sorted { $0.count == $1.count ? $0.name < $1.name : $0.count > $1.count }
            .prefix(5)
            .map { $0 }
        let span = history.last.map { UsageSpan.make(firstUse: $0.createdAt, now: now) }
        return HomeSnapshot(summary: summary, recordsCount: records.count, bars: bars,
                            peakWords: peak, topApps: topApps, span: span)
    }
}

/// Dictées d'un sujet ou d'un mot choisi dans le cerveau du Profil.
struct HistoryFilter: Equatable, Sendable {
    var title: String
    var dictations: Set<String>
}
