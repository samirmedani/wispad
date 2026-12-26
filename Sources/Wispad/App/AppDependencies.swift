import AppKit
import Foundation
import WispadCore

protocol AudioRecording: AnyObject, Sendable {
    var onPCM: (@Sendable (Data) -> Void)? { get set }
    /// Variante avec le niveau RMS déjà calculé du paquet micro, pour éviter un second calcul en aval.
    var onPCMWithRMS: (@Sendable (Data, Double) -> Void)? { get set }
    /// Vrai si l'enregistreur alimente `onPCMWithRMS` à chaque paquet micro.
    var supportsPCMWithRMS: Bool { get }
    /// L'écoute en cours s'est arrêtée sans pouvoir repartir (micro disparu sans autre micro, moteur refusé) :
    /// plus aucun audio n'arrivera. Appelé une fois, hors du fil principal.
    var onInterruption: (@Sendable () -> Void)? { get set }
    /// Niveaux par bande de fréquence (grave → aigu), pour l'overlay.
    var bands: [Float] { get }
    /// Micro choisi (identifiant CoreAudio) pour la prochaine écoute ; nil : celui du système.
    var inputDeviceUID: String? { get set }
    /// Réduire le bruit et l'écho (traitement de la voix de macOS) pour la prochaine écoute.
    var voiceIsolation: Bool { get set }
    /// Le traitement de la voix a refusé de démarrer : les dictées passent par le micro standard.
    var voiceIsolationRefused: Bool { get }
    /// Au repos, prépare le traitement de la voix pour que la dictée suivante démarre vite.
    func prepareVoiceIsolation()
    func start(directory: URL) async throws -> URL
    func stop() -> (url: URL?, duration: Double)
    /// Comme `stop()`, mais dit d'abord que le dernier paquet est sorti, avec la durée reçue : la fin du flux part sans
    /// attendre que le fichier se ferme. `drained` est appelé une fois, pendant l'appel.
    func stop(drained: (_ seconds: Double) -> Void) -> (url: URL?, duration: Double)
    /// Une fin de mot est encore en cours : garder ses derniers paquets avant de fermer le flux et le fichier.
    var needsVoiceTail: Bool { get }
    func finishVoiceTail() async
    /// Écoute en cours mais muette : redémarre le micro sur un moteur neuf, dans le même fichier.
    func restart() async throws
    /// Démarrage ou redémarrage trop long : la dictée ne l'attend plus. Ce qu'il a ouvert pour elle se referme
    /// seul dès qu'il rend la main, sans `stop()` à attendre sur le fil principal.
    func abandonStart()
    /// Durée (secondes) du silence parfait en cours : un vrai micro souffle toujours un peu, celui-ci est coupé.
    var digitalSilence: TimeInterval { get }
    /// Après l'arrêt du micro demandé par stop() (qui rend la main avant lui) : le travail attend que macOS l'ait rendu.
    func afterStop(_ work: @escaping @Sendable () -> Void)
}

extension AudioRecording {
    func stop(drained: (_ seconds: Double) -> Void) -> (url: URL?, duration: Double) {
        let stopped = stop()
        drained(stopped.duration)
        return stopped
    }

    var needsVoiceTail: Bool { false }
    func finishVoiceTail() async {}
    /// Un enregistreur sans moteur à relancer (tests) : rien à faire.
    func restart() async throws {}
    func abandonStart() {}
    /// Un enregistreur sans moteur à arrêter (tests) : le travail se fait tout de suite.
    func afterStop(_ work: @escaping @Sendable () -> Void) { work() }

    /// Un enregistreur qui ne s'interrompt jamais seul (tests) : rien à signaler.
    var onInterruption: (@Sendable () -> Void)? {
        get { nil }
        set {}
    }

    /// Un enregistreur qui ne choisit pas son micro (tests) : toujours celui du système.
    var inputDeviceUID: String? {
        get { nil }
        set {}
    }

    /// Un enregistreur sans traitement de la voix (tests) : micro standard.
    var voiceIsolation: Bool {
        get { false }
        set {}
    }

    var voiceIsolationRefused: Bool { false }

    func prepareVoiceIsolation() {}

    var onPCMWithRMS: (@Sendable (Data, Double) -> Void)? {
        get { nil }
        set {}
    }

    var supportsPCMWithRMS: Bool { false }

    /// Un enregistreur sans micro à couper (tests).
    var digitalSilence: TimeInterval { 0 }
}

protocol SpeechStreaming: AnyObject, Sendable {
    var onPartial: (@Sendable (String) -> Void)? { get set }
    /// Tout ce qui a été dit jusqu'ici est transcrit en final : la parole vient de marquer une pause.
    var onSettled: (@Sendable (String) -> Void)? { get set }
    func start() async throws
    func send(_ data: Data)
    func finish() async throws -> StreamFinish
    func cancel()
}

extension SpeechStreaming {
    /// Un flux qui ne signale pas ses pauses : aucune correction n'est préparée pendant l'écoute.
    var onSettled: (@Sendable (String) -> Void)? {
        get { nil }
        set {}
    }
}

extension AudioCapture: AudioRecording {
    var supportsPCMWithRMS: Bool { true }
}
extension LiveSpeechSession: SpeechStreaming {}

/// System boundaries are injectable so regression tests never open the microphone,
/// contact an API, use real credentials or write into another application.
@MainActor
struct AppDependencies {
    /// Fichier de l'app par défaut, ou coffre de secrets s'il est configuré (voir APIKeys).
    var keyStore: KeyStoreKind {
        get { keyStoreSource() }
        set { keyStoreSource = { newValue } }
    }
    /// Source actuelle : elle peut changer pendant que l'app tourne (Moteurs).
    var keyStoreSource: () -> KeyStoreKind = { APIKeys.kind }
    /// Commande de coffre à faire confirmer ; nil : rien à demander.
    var keyCommandToConfirm: () -> KeyCommand? = { APIKeys.commandToConfirm }
    var loadKey: (String) -> String? = { APIKeys.cached($0) }
    var saveKey: (String, String) async -> Bool = { await APIKeys.save($0, $1) }
    var deleteKey: (String) async -> Bool = { await APIKeys.delete($0) }
    var refreshKeys: () async -> Bool = { await APIKeys.refresh() }
    var validateKey: (URLRequest) async throws -> Int = { request in
        let (_, response) = try await Network.session.data(for: request)
        return (response as? HTTPURLResponse)?.statusCode ?? 0
    }
    var requestMicrophone: () async -> Bool = { await PermissionCenter.requestMicrophone() }
    /// Seconde écoute sur le Mac pour une dictée dans cette langue ; nil sans le modèle d'Apple déjà installé.
    var makeLocalHearing: (DictationLanguage) -> (any LocalHearingSession)? = { LocalHearingEngine.make(language: $0) }
    /// Accès au micro, relu sans rien demander pendant l'écoute : retiré dans Réglages Système, la dictée s'arrête.
    /// Lu hors du fil principal : la question à macOS prend une dizaine de millisecondes.
    var microphoneAuthorized: @Sendable () -> Bool = { PermissionCenter.microphoneAuthorized() }
    /// Autorisations et ouverture à la connexion affichées, lues sans rien demander, sur place : au lancement, et
    /// juste après une action dont l'écran ou le diagnostic dépend aussitôt.
    var permissions: () -> PermissionReading = { PermissionReading.read() }
    /// Les mêmes, lues sans retenir le fil principal (retour dans Wispad, fenêtre ou Réglages qui s'ouvrent) : le micro
    /// et le clavier sont chacun une question au démon des autorisations de macOS (une dizaine de
    /// millisecondes), posée sur la file des autorisations.
    var permissionsOffMain: @Sendable () async -> PermissionReading = { await PermissionReads.offMain { PermissionReading.read() } }
    /// Ouverture à la connexion (`SMAppService`) : jamais touchée par les tests.
    var launchAtLogin: () -> Bool = { LoginItemController.isEnabled }
    var setLaunchAtLogin: (Bool) throws -> Void = { try LoginItemController.setEnabled($0) }
    /// App au premier plan tout de suite, champ actif lu en parallèle : le micro n'attend pas une app lente.
    var captureContext: () -> (DictationContext, Task<FieldSnapshot?, Never>) = {
        let (context, field) = ContextProbe.begin()
        context.preparation = InsertionPreparation()
        return (context, field)
    }
    /// App au premier plan, sans lire son champ : cible de « Coller la dernière dictée ».
    var frontmostApp: () -> DictationContext = { ContextProbe.frontmost() }
    /// Conversation visible dans la fenêtre de l'app où l'on dicte, lue hors du fil principal (300 ms au plus).
    /// Elle reste en mémoire le temps de la correction : jamais journalisée ni enregistrée.
    var readWindow: (pid_t) async -> String? = { pid in await WindowTextProbe.context(pid: pid) }
    var makeCapture: () -> any AudioRecording = { AudioCapture.shared }
    /// Micro d'une lecture (`VoiceFitting`), à part de celui des dictées.
    var makeReadingCapture: () -> any AudioRecording = { AudioCapture() }
    /// Le moteur de voix de ce Mac, qui range ses modèles dans ce dossier.
    var makeVoice: (URL) -> VoiceEngine = { VoiceEngine(directory: $0) }
    /// CoreAudio est resté bloqué dans Wispad : la dictée suivante n'aurait pas de micro non plus.
    var audioNeedsRescue: () -> Bool = { AudioRescue.isNeededNow() }
    var relaunchForAudio: () -> Void = { AudioRescue.relaunch() }
    var makeSession: (SpeechRequest) -> any SpeechStreaming = { LiveSpeechSession(request: $0) }
    /// Transcription d'un fichier chez le fournisseur.
    var transcribe: (URL, SpeechRequest) async throws -> String = { try await BatchTranscriber.transcribe(fileURL: $0, request: $1) }
    /// Une route vers internet existe (NWPathMonitor).
    var isOnline: () -> Bool = { NetworkStatus.shared.isOnline }
    /// Préchauffage TLS optionnel (0 USD) au démarrage de la capture ; nil déclenche `TextCleaner.prewarm` seulement en production.
    var prewarm: (@Sendable (SpeechRequest) -> Void)? = nil
    var clean: (String, CorrectionRequest, SpeechRequest, Bool) async -> CleanupOutcome = {
        await TextCleaner.clean(transcript: $0, request: $1, speech: $2, enabled: $3)
    }
    /// Dictée très courte et déjà propre (`CleanTranscript.needsNoModel`) : ce Mac la finit seul. Coupée dans les tests qui
    /// vérifient l'appel au modèle avec une phrase courte.
    var skipsModelWhenReady = true
    /// Contrôles d'un service mis de côté : quelques jetons chez un service de correction, la liste des modèles (gratuite) chez
    /// un fournisseur de voix.
    var probeCorrection: (UsageAPI, SpeechRequest) async -> HealthProbe.Answer? = { await HealthProbe.correction($0, speech: $1) }
    var probeVoice: (ProviderID, String) async -> Bool = { await HealthProbe.voice($0, key: $1) }
    /// Attente entre deux contrôles, à 10 % près : macOS peut la grouper avec un autre réveil.
    var waitBeforeProbe: @MainActor (TimeInterval) async throws -> Void = {
        try await Task.sleep(for: .seconds($0), tolerance: .seconds($0 / 10))
    }
    var playCue: (DictationCue, Double) -> Void = { SoundCues.play($0, volume: $1) }
    /// Son du Mac coupé pendant la dictée, puis rétabli. Simulé dans les tests : jamais de vrai son touché.
    var muteOutput: (Bool, OutputMuteMode) -> Void = { OutputMuter.shared.mute(enabled: $0, mode: $1) }
    var restoreOutput: () -> Void = { OutputMuter.shared.restore() }
    var watchCorrections: (String, pid_t, [String], @escaping @MainActor ([CorrectionLearner.Candidate]) -> Void) -> Void = {
        CorrectionWatcher.shared.watch(inserted: $0, pid: $1, known: $2, corrected: $3)
    }
    /// Un mot corrigé mérite-t-il le dictionnaire ? Sans demande, ce Mac tranche seul.
    var judgeTerms: ([CorrectionLearner.Candidate], String, SpeechRequest?) async -> TermJudgement = {
        await TermJudge.judge($0, dictated: $1, speech: $2)
    }
    /// Boutons Copier. Remplacée dans les tests : jamais le vrai presse-papiers.
    var copyText: (String) -> Void = { NSPasteboard.general.replace(with: $0) }
    /// Le dernier callback signale l'envoi de ⌘V, avant la confirmation d'accessibilité.
    /// L'insertion peut actualiser l'identité de `DictationContext` si aucun champ ne fixait l'app au départ.
    /// Maj pour envoyer : Entrée dans l'app qui vient de recevoir le texte, une fois Maj relâchée.
    var pressReturn: @MainActor (pid_t) async -> Bool = { await TextInserter.pressReturn(pid: $0) }
    var insert: (String, DictationContext, @escaping @MainActor () -> Bool, @escaping @MainActor () -> Void) async -> InsertionStatus = {
        await TextInserter.insert($0, context: $1, shouldProceed: $2, didSendPaste: $3)
    }
    /// Le curseur de l'app au premier plan est dans un vrai champ de texte (ni sécurisé, ni Wispad) : la carte
    /// « Texte prêt » d'une dictée commencée sans champ y colle alors le texte d'elle-même.
    var focusTakesText: () async -> Bool = { await TextInserter.frontmostFocusTakesText() }
    /// Numéro du dernier clic dans une autre app (0 sans clic) : un nouveau clic relance la recherche d'un champ.
    var clickSerial: () -> Int = { ClickTracker.latest?.serial ?? 0 }
    /// Après un clic, le champ sous le clic reçoit le focus s'il ne l'a pas pris lui-même. Vrai : curseur dans un champ.
    var focusInputAtClick: () async -> Bool = { await TextInserter.focusInputAtLatestClick() }
    /// « Coller la dernière dictée » : attend que les touches du raccourci soient relâchées avant ⌘V.
    /// Raccourcis déclarés par macOS (Réglages Système › Clavier › Raccourcis), pour refuser une combinaison prise.
    var systemShortcuts: () -> [PasteShortcut] = { SystemShortcuts.enabled() }
}

enum DictationCue: Hashable {
    case start
    case stop
    case cancel
}
