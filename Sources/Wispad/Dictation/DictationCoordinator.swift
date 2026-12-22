import AppKit
import QuartzCore
import Foundation
import WispadCore
import os

enum ListenMode: Equatable {
    case pushToTalk
    case toggle
}

enum DictationPhase: Equatable {
    case idle
    case starting
    case listening(ListenMode)
    case finishing
    case failure(String)
}

/// Une dictée tient en deux temps. L'écoute (Capture) : une seule à la fois, micro ouvert dès l'appui.
/// La fin (FinishJob) : transcription, correction et collage en arrière-plan, pour qu'une nouvelle dictée puisse
/// commencer aussitôt ; les textes se collent toujours dans l'ordre où ils ont été dits.
@MainActor
@Observable
final class DictationCoordinator {
    weak var model: AppModel?
    var phase: DictationPhase = .idle {
        didSet {
            let capturing: Bool
            switch phase {
            case .starting, .listening: capturing = true
            default: capturing = false
            }
            // Ne jamais réenregistrer la lecture d'une ancienne dictée.
            if capturing && !oldValue.isCapturing { model?.historyPlayer.close() }
            if capturing != oldValue.isCapturing || phase.isPending != oldValue.isPending {
                model?.hotkeys?.setDictationState(capturing: capturing, pending: phase.isPending)
            }
        }
    }
    @ObservationIgnored private var outputMuted = false
    var failureText: String?
    /// Raison courte de la carte « Texte prêt à copier », sous son titre ; nil : la carte montre le message.
    var failureDetail: String?
    /// Copier vient d'être cliqué : la bulle confirme « Copié » avant de partir.
    var failureCopied = false
    /// Le message d'erreur propose d'ouvrir l'historique (faux pour un micro qui n'a pas démarré).
    var failureOffersHistory = true
    /// Un collage de « Coller la dernière dictée » (ou du bouton Coller) est en cours.
    @ObservationIgnored private var pastingAgain = false
    /// Ce que la bulle dessine de la voix.
    @ObservationIgnored let voiceMeter = VoiceMeter()
    /// Relais qui travaille sur cette dictée (« OpenAI ») : la bulle change de couleur.
    private(set) var relay: String?
    /// Le dernier texte dicté est parti sans correction, faute de réponse : seulement les finitions de ce Mac.
    private(set) var uncorrected = false
    @ObservationIgnored var onChange: (() -> Void)?
    /// Dernier texte livré dans un champ : l'icône de la barre des menus montre un point vert juste après.
    @ObservationIgnored private(set) var deliveredAt: Date?
    /// Bascules déjà annoncées : un seul message par panne, jusqu'au retour du service principal.
    @ObservationIgnored var announcedRelays: Set<String> = []
    @ObservationIgnored private var pendingAnnouncement: String?
    /// Le message de la bulle annonce une bascule vers un relais (icône et couleur dédiées).
    private(set) var noticeIsRelay = false
    /// Le message de la bulle est une simple information (rien à coller) : icône neutre.
    private(set) var noticeIsInfo = false
    /// Le message demande de garder ou non un mot déjà ajouté au dictionnaire.
    private(set) var noticeConfirmsLearning = false

    let cancelledAudio = CancelledAudio()
    /// Une dictée vient d'être annulée : `recoverCancelledDictation()` peut encore la reprendre.
    var canRecoverCancelledDictation: Bool { cancelledAudio.kept != nil }

    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var operation: Task<Void, Never>?
    /// Gestes en file, pas encore joués : l'écoute du clavier les a déjà comptés.
    @ObservationIgnored private var queuedGestures = 0
    /// Retraits de l'écoute du clavier (`keyboardLost`) : un geste compté avant l'un d'eux a été oublié avec elle.
    @ObservationIgnored private var keyboardLosses = 0
    /// Dictée en cours d'écoute.
    @ObservationIgnored private var capture: Capture?
    /// Dictées qui se terminent, dans l'ordre où elles ont été dites.
    @ObservationIgnored private var jobs: [FinishJob] = []
    /// Erreur à montrer dans la bulle, dès que le micro est libre.
    @ObservationIgnored private var shownFailure: ShownFailure?
    @ObservationIgnored private var dismissing: UUID?
    /// Départ automatique du message d'erreur, en pause au survol.
    let failureTimer = MessageTimer()
    /// Attente d'un champ derrière la carte « Texte prêt » (`awaitField`).
    private var fieldWatch: Task<Void, Never>?
    static var fieldWatchNanoseconds: UInt64 = 250_000_000
    /// Pendant l'écoute, le micro ne livre que des zéros : la bulle le dit tout de suite, sans arrêter la dictée.
    private(set) var microphoneMuted = false
    /// Le pointeur survole un message de la bulle : son décompte attend.
    @ObservationIgnored private(set) var messagesHeld = false
    /// Nouvelle transcription demandée depuis l'historique.
    @ObservationIgnored private var retrying = false
    @ObservationIgnored private var meter: FrameTicker?

    /// Fréquence d'affichage du spectre.
    static let meterInterval = 1.0 / 60.0
    /// En dessous, l'enregistrement est jeté sans appel API (appui trop bref, souffle).
    static let minimumDuration = 0.3
    /// Un vrai micro souffle toujours un peu : passé ce temps de zéros parfaits (secondes), il est coupé.
    static let mutedAfter = 1.5
    /// La seconde écoute reste ouverte ce temps après l'arrêt : corrections de fin et fichier compris.
    static let localHearingLinger: TimeInterval = 10
    /// Au plus ce temps, la correction de fin attend la dernière phrase de la seconde écoute (mesuré : 0,11 à 0,14 s).
    static let localHearingWait = 0.25
    /// Durées d'affichage des messages ; une fine barre se vide pendant ce temps.
    /// Le temps de lire et de cliquer sur Copier ou Coller quand le texte n'a pas pu être collé.
    static let failureSeconds = 12.0
    /// Confirmation « Copié », puis la bulle part.
    static let copiedSeconds = 1.5
    /// « Copié. ⌘V pour coller » : un geste à faire, à lire tranquillement.
    static let pasteYourselfSeconds = 4.0
    static let noticeSeconds = 3.5
    /// Mot appris : le temps de lire le mot et de cliquer sur Retirer (le survol arrête le décompte), puis le mot reste.
    static let learningSeconds = 5.0
    private static let learningLog = Logger.wispad("apprentissage")
    static let transcriptionLog = Logger.wispad("transcription")
    private static let insertionLog = Logger.wispad("insertion")
    /// Attente maximale du champ actif avant d'ouvrir le flux en direct (l'audio est gardé pendant ce temps).
    static let contextWait = 0.15
    /// Attente supplémentaire de la lecture de fenêtre à la fin d'une dictée très courte.
    static let windowWait = 0.25
    static let audioLog = Logger.wispad("audio")
    /// Message de la bulle quand le micro ne démarre pas (trop lent ou sans aucun audio).
    static var microphoneStalledMessage: String {
        String(localized: "Le micro n'a pas démarré : réessaie")
    }
    static var audioRescueMessage: String {
        String(localized: "Le micro est bloqué : Wispad se relance")
    }
    /// Message de la bulle quand le micro n'a livré que des zéros : bouton de coupure, capot fermé…
    static var microphoneMutedMessage: String {
        String(localized: "Aucun son reçu : ton micro est coupé")
    }
    /// Message de la bulle quand le micro s'arrête en pleine écoute sans pouvoir repartir.
    static var microphoneLostMessage: String {
        String(localized: "Le micro ne répond plus : dictée arrêtée")
    }
    /// Message de la bulle quand l'accès au micro est retiré dans Réglages Système en pleine écoute.
    static var microphoneRevokedMessage: String {
        String(localized: "Accès au micro retiré : dictée arrêtée")
    }
    /// Message de la bulle quand la touche cesse d'arriver en pleine dictée.
    static func keyboardLostMessage(_ permissions: KeyboardPermissions) -> String {
        permissions.access == .everywhere
            ? String(localized: "macOS ne transmet plus ta touche : dictée arrêtée")
            : String(localized: "Accès aux autres apps retiré : dictée arrêtée")
    }
    /// Vérification de l'accès au micro pendant l'écoute ; raccourcie par les tests.
    @ObservationIgnored var microphoneAccessInterval = 1.0
    /// Délais de démarrage du micro (`MicrophoneStartWatch`) ; raccourcis par les tests. Un redémarrage sur un
    /// moteur neuf a le même délai que le premier démarrage.
    @ObservationIgnored var audioStartLimit = MicrophoneStartWatch.startLimit
    @ObservationIgnored var audioRestartLimit = MicrophoneStartWatch.startLimit
    @ObservationIgnored var firstPacketLimit = MicrophoneStartWatch.firstPacketLimit

    var isListening: Bool {
        if case .listening = phase { return true }
        return false
    }

    /// Dictées en cours de transcription, de correction ou de collage.
    var finishingCount: Int { jobs.count }

    /// Début ou fin d'une dictée, dans l'ordre des gestes. Chaque geste en file est joué, même après un Échap pris
    /// avant lui (fil principal occupé) : l'écoute du clavier l'a déjà compté. Jeté, un début en mains libres la
    /// laissait attendre une fin, et l'appui suivant ne servait qu'à arrêter une dictée jamais commencée.
    /// Seule exception : l'écoute du clavier retirée depuis l'a oublié avec le geste en cours (`keyboardLost`).
    func enqueue(_ work: @escaping @MainActor () async -> Void) {
        let previous = operation
        let losses = keyboardLosses
        queuedGestures += 1
        operation = Task { @MainActor in
            await previous?.value
            self.queuedGestures -= 1
            guard self.keyboardLosses == losses else { return }
            await work()
        }
    }

    /// La dictée s'arrête sans son geste (annulée, échouée, micro perdu) : l'écoute du clavier oublie le geste qui la
    /// tenait, pour que l'appui suivant en démarre une autre. Un geste encore en file vient après lui (relâchement,
    /// nouveau départ) : le clavier en est déjà là, et le remettre au repos effacerait la dictée suivante.
    private func endGesture() {
        guard queuedGestures == 0 else { return }
        model?.hotkeys?.sessionEnded()
    }

    func begin(_ mode: ListenMode, pressedAt: Int? = nil) async {
        let losses = keyboardLosses
        if let ending = capture, ending.releaseTask != nil {
            // Le geste suivant est une nouvelle phrase : ne pas l'enregistrer dans la fin de la précédente.
            ending.voiceTailTask?.cancel()
            try? await ending.releaseFinished.value()
        }
        guard keyboardLosses == losses else { return }
        guard capture == nil, let model else { return }
        guard !retrying, model.updater.phase != .relaunching else {
            endGesture()
            return
        }
        let latencyMarks = LatencyMarks(pressed: pressedAt)
        let run = DictationTraceRecorder(origin: mode == .toggle ? .toggle : .hold, pressedAt: pressedAt, marks: latencyMarks)
        // Première lecture des clés encore en cours (lancement, relance après une mise à jour) : le micro s'ouvre
        // sans elle et la transcription part dès son arrivée. Sinon, rien ne s'ouvre sans clé.
        let keysArriving = model.keysArriving
        let problem = keysArriving ? nil : await model.voiceProblem()
        // Écoute du clavier retirée pendant la lecture de la clé : elle a oublié ce geste (`keyboardLost`).
        guard capture == nil, !retrying, keyboardLosses == losses else { return }
        guard model.updater.phase != .relaunching else { endGesture(); return }
        if let problem {
            run.complete(problem.outcome, model: model)
            tell(problem, model: model)
            endGesture()
            return
        }
        // La bulle d'abord, puis le micro. L'app au premier plan est lue tout de suite ; son champ actif (lent
        // dans les apps Electron) est lu en parallèle et ne retarde plus l'enregistrement.
        let (context, field) = model.dependencies.captureContext()
        context.language = model.settings.language
        let current = Capture(mode: mode, context: context, field: field, marks: latencyMarks, run: run)
        if keysArriving {
            let limit = model.firstKeysLimit
            current.keyWait = Task { @MainActor [weak model] in await model?.voiceProblem(within: limit) }
        }
        capture = current
        // La conversation visible (Claude, Codex, Chrome…) est lue pendant qu'on parle : ni le micro
        // ni la bulle ne l'attendent, et seule la correction s'en sert.
        if model.settings.cleanupEnabled, model.settings.useWindowContext, let pid = context.pid {
            let read = model.dependencies.readWindow
            current.window = Task { await read(pid) }
        }
        uncorrected = false
        relay = nil
        voiceMeter.reset()
        refreshPhase()
        // La capture possède déjà la bulle : retirer l'ancien message ne lance pas de disparition
        // SwiftUI suivie d'une réapparition dans la même boucle du fil principal.
        clearNotice()
        dismissFailure()
        changed()
        current.marks.bubble = KeyboardTap.now()
        // Couleur de relais dès la première image de la bulle (elle ne dépend pas du champ actif).
        let initialRouted = routed(model.speechRequest(context: nil), model: model)
        relay = initialRouted.relay
        let heardBy = initialRouted.speech.heardBy
        // Le modèle s'ouvre (un dixième de seconde) pendant les premiers mots.
        if initialRouted.speech.isLocal { model.voice.prepare() }
        if !keysArriving {
            model.prewarmConnections(for: initialRouted.speech)
        }
        // La lecture du champ actif (jusqu'à 150 ms) s'overlap avec l'autorisation et l'ouverture du micro.
        let fieldWait = Task { await Self.value(of: field, within: Self.contextWait) }
        let microphone = await model.dependencies.requestMicrophone()
        guard capture === current, !current.cancelled else {
            fieldWait.cancel()
            return
        }
        guard microphone else {
            fieldWait.cancel()
            discard(current, outcome: .microphoneDenied)
            model.statusBanner = String(localized: "Le microphone n'est pas autorisé.")
            model.openSettings(.permissions)
            return
        }
        let audio = model.dependencies.makeCapture()
        audio.inputDeviceUID = model.settings.microphoneUID.isEmpty ? nil : model.settings.microphoneUID
        audio.voiceIsolation = model.settings.voiceIsolation
        let pcm = current.pcm
        let pause = current.speechPause
        // Seconde écoute sur le Mac, pour la seule correction : le même son, qui ne part nulle part ailleurs. Inutile quand la
        // première s'y fait déjà, avec un meilleur moteur.
        let local = model.settings.cleanupEnabled && !initialRouted.speech.isLocal
            ? model.dependencies.makeLocalHearing(model.settings.language) : nil
        current.localHearing = local
        let firstPacket = OSAllocatedUnfairLock<Int?>(initialState: nil)
        let handleAudio: @Sendable (Data, Double?) -> Void = { [weak self, weak current] data, rms in
            guard !data.isEmpty else { return }
            pcm.push(data)
            local?.feed(data, rms: rms)
            let level = rms ?? VoiceTail.rms(pcm16: data)
            if let change = pause.withLock({ $0.note(rms: level, seconds: Double(data.count) / Self.pcmBytesPerSecond) }) {
                Task { @MainActor in
                    guard let self, let current else { return }
                    self.speechChanged(change, for: current)
                }
            }
            let at = KeyboardTap.now()
            let isFirst = firstPacket.withLock { first in
                guard first == nil else { return false }
                first = at
                return true
            }
            if isFirst {
                Task { @MainActor in
                    guard let self, let current, self.capture === current, !current.cancelled else { return }
                    current.marks.firstAudio = at
                    self.signalAudioReady(current)
                }
            }
        }
        if audio.supportsPCMWithRMS {
            audio.onPCM = nil
            audio.onPCMWithRMS = { data, rms in handleAudio(data, rms) }
        } else {
            audio.onPCMWithRMS = nil
            audio.onPCM = { data in handleAudio(data, nil) }
        }
        // Micro disparu en pleine écoute, sans autre micro pour repartir : la dictée s'arrête avec ce qui a été dit.
        audio.onInterruption = { [weak self, weak current] in
            Task { @MainActor in
                guard let self, let current else { return }
                self.microphoneLost(current)
            }
        }
        let directory = model.audioDirectory
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            fieldWait.cancel()
            failMicrophone(current, message: error.localizedDescription)
            return
        }
        // Premier démarrage à froid du moteur : il peut tarder. Au-delà du délai, la dictée est abandonnée
        // (la bulle le dit) et le démarrage se refermera seul ; jamais une bulle figée en attente.
        // Lancé hors du fil principal, sans y repasser : le micro n'attend jamais une file principale occupée.
        let starting = Task.detached(priority: Task.currentPriority) { () async -> Result<URL, Error> in
            do {
                return .success(try await audio.start(directory: directory))
            } catch {
                return .failure(error)
            }
        }
        guard let started = await Self.value(of: starting, within: audioStartLimit) else {
            fieldWait.cancel()
            audio.abandonStart()
            guard capture === current, !current.cancelled else { return }
            Self.audioLog.error("démarrage du micro trop long : dictée abandonnée")
            failMicrophone(current, message: Self.microphoneStalledMessage)
            rescueAudio()
            return
        }
        guard capture === current, !current.cancelled else {
            fieldWait.cancel()
            // Le démarrage async peut même être enfilé après stop(). L'arrêter de nouveau avant
            // de rendre la main à la dictée suivante (enqueue sérialise les démarrages).
            if case .success(let url) = started {
                _ = audio.stop()
                delete(url)
            }
            return
        }
        switch started {
        case .success(let url):
            current.audio = audio
            current.audioURL = url
            // Notée dès maintenant : si Wispad se ferme sans prévenir, son audio sera retrouvé au lancement suivant.
            InterruptedDictation(path: url.path, provider: heardBy.service, model: heardBy.model,
                                 appName: current.context.appName, bundleID: current.context.bundleID).save()
            current.marks.firstAudio = firstPacket.withLock { $0 }
        case .failure(let error):
            fieldWait.cancel()
            Self.audioLog.error("démarrage du micro impossible")
            failMicrophone(current, message: error.localizedDescription)
            rescueAudio()
            return
        }
        current.marks.microphone = KeyboardTap.now()
        current.listening = true
        refreshPhase()
        changed()
        startMeter()
        signalAudioReady(current)
        watchFirstAudio(current, audio: audio) { firstPacket.withLock { $0 != nil } }
        watchMicrophoneAccess(current)
        // Le flux en direct reçoit les mots utiles du champ actif : l'attente de 150 ms a déjà commencé pendant l'ouverture du micro.
        if case .some(let snapshot) = await fieldWait.value {
            context.apply(snapshot)
        }
        guard capture === current, !current.cancelled else { return }
        if let keyWait = current.keyWait {
            // Attendue à part : le relâchement et Échap restent libres pendant ce temps.
            Task { @MainActor [weak self, weak model] in
                let problem = await keyWait.value
                // Écoute déjà terminée : sa fin attend la même lecture (`finish`) et transcrit le fichier.
                guard let self, let model, self.capture === current, !current.cancelled else { return }
                if let problem {
                    self.discard(current, outcome: problem.outcome)
                    self.tell(problem, model: model)
                    return
                }
                model.prewarmConnections()
                self.connect(current, context: context, model: model)
            }
            return
        }
        connect(current, context: context, model: model)
    }

    /// Branche la transcription en direct de cette écoute ; l'audio déjà gardé part en premier.
    private func connect(_ current: Capture, context: DictationContext, model: AppModel) {
        let requestedSpeech = model.speechRequest(context: context, includeRecentDictations: true)
        let (speech, relayName) = routed(requestedSpeech, model: model)
        relay = relayName
        current.speech = speech
        if !speech.isLocal, speech.provider != requestedSpeech.provider {
            current.voiceFallback = APIFallback(
                fromAPI: .transcription(requestedSpeech.provider, streaming: true),
                stage: .transcription, reason: .servicePaused
            )
        }
        // Modèle retiré entre-temps : pas de session, l'enregistrement sera écouté à la fin.
        guard let live = speech.isLocal ? model.localSession(for: speech) : model.dependencies.makeSession(speech) else { return }
        current.session = live
        wireEarlyCorrection(live, for: current)
        current.pcm.attach { [weak live] data in live?.send(data) }
        let marks = current.marks
        current.startTask = Task { [weak current] in
            guard !Task.isCancelled, current?.cancelled == false else { return false }
            current?.streamAttemptedAt = Date()
            do {
                try await live.start()
                marks.stream = KeyboardTap.now()
                current?.streamStarted = true
                return true
            } catch {
                current?.streamFailure = APIFailureCause.classify(error)
                current?.streamStarted = false
                return false
            }
        }
    }

    /// Le son confirme l'arrivée réelle du micro, une seule fois, jamais une préparation ou une annulation.
    private func signalAudioReady(_ current: Capture) {
        guard capture === current, current.listening, !current.cancelled,
              current.marks.firstAudio != nil, !current.didSignalReady else { return }
        current.didSignalReady = true
        pushLevel(elapsed: Self.meterInterval)
        cue(.start)
        muteOutputAfterCue(current)
    }

    /// Le premier paquet se fait attendre : le micro redémarre une fois sur un moteur neuf, puis la dictée est
    /// abandonnée (`MicrophoneStartWatch`). L'écoute ne reste jamais muette avec une bulle figée.
    /// `packetArrived` lit l'arrivée du paquet là où le micro la note, sans attendre le fil principal.
    private func watchFirstAudio(_ current: Capture, audio: any AudioRecording, packetArrived: @escaping @Sendable () -> Bool) {
        guard !packetArrived() else { return }
        let limit = firstPacketLimit
        let restartLimit = audioRestartLimit
        current.audioWatch = Task { @MainActor [weak self] in
            var watch = MicrophoneStartWatch()
            while true {
                try? await Task.sleep(nanoseconds: UInt64(limit * 1_000_000_000))
                guard !Task.isCancelled, let self, self.isCapturing(current) else { return }
                switch watch.deadlinePassed(packetReceived: packetArrived()) {
                case .done:
                    return
                case .restart:
                    Self.audioLog.notice("aucun audio du micro : redémarrage sur un moteur neuf")
                    // Un moteur neuf peut tarder autant qu'au premier démarrage : même délai, jamais d'attente sans fin.
                    let busy = current.restarting
                    busy.withLock { $0 = true }
                    let restarting = Task.detached(priority: Task.currentPriority) { () async -> Bool in
                        defer { busy.withLock { $0 = false } }
                        do {
                            try await audio.restart()
                            return true
                        } catch {
                            return false
                        }
                    }
                    let restarted = await Self.value(of: restarting, within: restartLimit)
                    guard self.isCapturing(current) else { return }
                    guard restarted == true else {
                        _ = watch.restartFailed()
                        if restarted == nil {
                            // Il se refermera seul en rendant la main : rien n'attend sa file sur le fil principal.
                            audio.abandonStart()
                            current.audio = nil
                            Self.audioLog.error("redémarrage du micro trop long : dictée abandonnée")
                        } else {
                            Self.audioLog.error("redémarrage du micro impossible : dictée abandonnée")
                        }
                        self.failMicrophone(current, message: Self.microphoneStalledMessage)
                        return
                    }
                case .fail:
                    Self.audioLog.error("toujours aucun audio du micro : dictée abandonnée")
                    self.failMicrophone(current, message: Self.microphoneStalledMessage)
                    return
                }
            }
        }
    }

    /// Le micro n'a pas démarré : la dictée est abandonnée, Wispad revient prêt et la bulle dit pourquoi.
    private func failMicrophone(_ current: Capture, message: String) {
        shownFailure = ShownFailure(message: message, text: nil, offersHistory: false)
        model?.statusBanner = message
        discard(current)
    }

    /// CoreAudio est resté bloqué dans Wispad : plus aucune dictée n'aurait de micro. Le temps de lire pourquoi et de
    /// finir ce qui est en cours, Wispad se relance seul.
    private func rescueAudio() {
        guard let model, model.dependencies.audioNeedsRescue() else { return }
        Self.audioLog.error("CoreAudio bloqué : relance de Wispad")
        shownFailure = ShownFailure(message: Self.audioRescueMessage, text: nil, offersHistory: false)
        refreshPhase()
        Task { @MainActor [weak self, weak model] in
            for _ in 0..<60 {
                try? await Task.sleep(for: .seconds(2))
                guard let self, let model else { return }
                if self.capture == nil, self.jobs.isEmpty, !self.retrying {
                    model.dependencies.relaunchForAudio()
                    return
                }
            }
        }
    }

    /// Le micro s'est arrêté en pleine écoute sans pouvoir repartir : la dictée s'arrête là, comme si on l'avait
    /// terminée (ce qui a déjà été dit est transcrit et collé), le raccourci est libre et la bulle dit pourquoi.
    private func microphoneLost(_ current: Capture) {
        guard isCapturing(current) else { return }
        Self.audioLog.error("micro arrêté pendant l'écoute : dictée terminée avec l'audio déjà reçu")
        stopListening(current, message: Self.microphoneLostMessage)
    }

    /// L'écoute en cours ne peut plus continuer : elle s'arrête là, comme si on l'avait terminée (ce qui a déjà été
    /// dit est transcrit et collé), le raccourci est libre et la bulle dit pourquoi.
    private func stopListening(_ current: Capture, message: String) {
        guard capture === current, current.listening, !current.cancelled else { return }
        current.releaseTask?.cancel()
        current.voiceTailTask?.cancel()
        current.releaseTask = nil
        endGesture()
        endCapture(allowVoiceTail: false)
        model?.statusBanner = message
        shownFailure = ShownFailure(message: message, text: nil, offersHistory: false)
        refreshPhase()
        changed()
    }

    /// Accès au micro retiré dans Réglages Système pendant l'écoute : macOS n'arrête pas le moteur, il ne lui livre
    /// plus que du silence, et la dictée continuerait sur un spectre immobile. Vérifié chaque seconde, pendant
    /// l'écoute seulement et si l'accès était accordé au départ ; jamais une demande à macOS.
    /// Chaque lecture interroge le démon des autorisations de macOS (une dizaine de millisecondes) : faite hors du
    /// fil principal, pour que le spectre ne saccade pas.
    private func watchMicrophoneAccess(_ current: Capture) {
        guard let model else { return }
        let authorized = model.dependencies.microphoneAuthorized
        let interval = microphoneAccessInterval
        current.microphoneAccessWatch = Task { @MainActor [weak self] in
            // Accès refusé au départ (tests, machine de vérification) : rien n'est surveillé.
            guard await PermissionReads.offMain(authorized) else { return }
            while true {
                try? await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000))
                guard !Task.isCancelled, let self, self.isCapturing(current) else { return }
                guard await !PermissionReads.offMain(authorized) else { continue }
                guard !Task.isCancelled, self.isCapturing(current) else { return }
                Self.audioLog.error("accès au micro retiré pendant l'écoute : dictée terminée avec l'audio déjà reçu")
                self.stopListening(current, message: Self.microphoneRevokedMessage)
                return
            }
        }
    }

    /// L'écoute du clavier a été retirée faute d'une autorisation (`KeyboardTap`) : ni le raccourci ni Échap
    /// n'atteindraient plus la dictée en cours. Elle s'arrête là, comme si on l'avait terminée, et la bulle dit
    /// pourquoi ; un micro encore en démarrage est abandonné (rien n'a été dit). Les gestes encore en file ou en
    /// attente de la clé sont oubliés avec elle (`HotkeyLogic.listeningLost`) : leur dictée ne démarre pas.
    func keyboardLost(_ permissions: KeyboardPermissions) {
        keyboardLosses += 1
        guard let current = capture, !current.cancelled else { return }
        let message = Self.keyboardLostMessage(permissions)
        hotkeyLog.notice("écoute du clavier retirée pendant la dictée : dictée terminée")
        if current.listening {
            stopListening(current, message: message)
        } else {
            shownFailure = ShownFailure(message: message, text: nil, offersHistory: false)
            model?.statusBanner = message
            discard(current, outcome: .cancelled)
        }
    }

    /// Ce qui empêche de dicter : la bulle le dit si ça s'arrange tout seul, sinon le volet qui le répare s'ouvre.
    private func tell(_ problem: VoiceProblem, model: AppModel) {
        if problem.solvesItself { return announce(problem.message, relay: false, info: true) }
        model.statusBanner = problem.message
        model.openSettings(.engines)
    }

    /// Relais pris d'emblée : voix chez le relais choisi si le principal est en panne, ou injoignable faute de connexion
    /// (seul ce Mac peut alors le remplacer) ; correction par son relais si le sien est en panne.
    private func routed(_ speech: SpeechRequest, model: AppModel) -> (speech: SpeechRequest, relay: String?) {
        if !speech.isLocal, model.health.isDown(ServiceHealth.voice(speech.provider)) || !model.dependencies.isOnline(),
           let fallback = model.voiceRelay(for: speech) {
            return (fallback, fallback.listener)
        }
        if model.settings.cleanupEnabled, let first = TextCleaner.services(speech).first, first.isRelay {
            return (speech, first.provider)
        }
        return (speech, nil)
    }

    /// Fin de l'écoute : une syllabe encore active dispose d'une fin bornée ; une pause ferme aussitôt le micro.
    /// La prochaine écoute attend seulement cette fermeture, jamais la transcription ni la correction.
    @discardableResult
    func endCapture(allowVoiceTail: Bool = true, sendAfterPaste: Bool = false) -> Task<Void, Never>? {
        guard let current = capture, current.listening else { return nil }
        if sendAfterPaste { current.sendAfterPaste = true }
        if let pending = current.releaseTask { return pending }
        if current.marks.released == nil {
            current.marks.released = KeyboardTap.now()
            current.marks.silenceBeforeRelease = current.speechPause.withLock { $0.silence }.map { Int(($0 * 1_000).rounded()) }
            current.keystrokesAtEnd = KeyboardTap.keystrokes
            current.typingKeysAtEnd = KeyboardTap.typingKeys
        }
        if allowVoiceTail, !current.restarting.withLock({ $0 }), let audio = current.audio, audio.needsVoiceTail {
            current.audioWatch?.cancel()
            current.microphoneAccessWatch?.cancel()
            current.forgetPause()
            let tail = Task { await audio.finishVoiceTail() }
            current.voiceTailTask = tail
            let task = Task { @MainActor [weak self] in
                await tail.value
                current.marks.tailEnded = KeyboardTap.now()
                guard let self, self.capture === current, !current.cancelled, !Task.isCancelled else {
                    current.releaseFinished.resolve(.success(()))
                    return
                }
                let finish = self.finishCapture(current)
                await finish?.value
            }
            current.releaseTask = task
            refreshPhase()
            changed()
            return task
        }
        return finishCapture(current)
    }

    private func finishCapture(_ current: Capture) -> Task<Void, Never>? {
        capture = nil
        current.audioWatch?.cancel()
        current.microphoneAccessWatch?.cancel()
        current.forgetPause()
        stopMeter()
        let microphone = current.audio
        let silence = microphone?.digitalSilence ?? 0
        // Dernier paquet parti : le texte final est demandé avant la fermeture du fichier, la bulle et le son.
        let stopped = closeMicrophone(current) { seconds in
            current.pcm.close()
            if Self.isWorthTranscribing(seconds: seconds, digitalSilence: silence) { current.requestFinalText() }
        }
        current.releaseFinished.resolve(.success(()))
        current.pcm.close()
        // La seconde écoute clôt sa dernière phrase pendant que la correction lit le contexte, une fois le micro rendu :
        // la reconnaissance vocale d'Apple reconfigurait le micro intégré pendant son arrêt (plantage du 2 novembre 2026).
        if let local = current.localHearing {
            if let microphone { microphone.afterStop { local.finish() } } else { local.finish() }
        }
        let url = stopped?.url ?? current.audioURL
        let duration = max(0, stopped?.duration ?? 0)
        if let local = current.localHearing {
            // Le temps des corrections de fin, fichier compris ; ensuite le moteur rend sa mémoire.
            Task { try? await Task.sleep(for: .seconds(Self.localHearingLinger)); local.stop() }
        }
        guard Self.isWorthTranscribing(seconds: duration, digitalSilence: silence) else {
            if Self.onlyZeros(seconds: duration, digitalSilence: silence) { shownFailure = ShownFailure(message: Self.microphoneMutedMessage, text: nil, offersHistory: false) }
            current.correctionClaimed = true
            current.corrections?.cancel()
            current.startTask?.cancel()
            recordStreaming(current, seconds: duration, succeeded: false, stoppedByWispad: true)
            current.session?.cancel()
            delete(url)
            if let model { current.run.complete(.noSpeech, model: model) }
            refreshPhase()
            changed()
            return nil
        }
        let job = FinishJob(capture: current, url: url, duration: duration, previous: jobs.last?.pasted)
        jobs.append(job)
        prepareCorrectionAtRelease(current)
        if model?.settings.findProbableInput == true { current.context.probableInputKeys = current.typingKeysAtEnd }
        current.context.preparation?.start(current.context)
        refreshPhase()
        cue(.stop)
        changed()
        let task = Task { [weak self] in
            guard let self else { return }
            await self.finish(job)
        }
        job.task = task
        return task
    }

    /// Que des zéros du début à la fin : rien à transcrire, et la bulle dit pourquoi au lieu de « Aucune parole ».
    private static func onlyZeros(seconds: Double, digitalSilence: Double) -> Bool {
        digitalSilence >= mutedAfter && digitalSilence >= seconds - 0.25
    }

    private static func isWorthTranscribing(seconds: Double, digitalSilence: Double) -> Bool {
        seconds >= minimumDuration && !onlyZeros(seconds: seconds, digitalSilence: digitalSilence)
    }

    /// Cette écoute est toujours en cours (ni arrêtée, ni annulée).
    func isCapturing(_ current: Capture) -> Bool {
        capture === current && current.listening && current.releaseTask == nil && !current.cancelled
    }

    /// Termine l'écoute et attend que la dictée soit collée.
    func end() async {
        await endCapture()?.value
    }

    func dismissFailure() {
        fieldWatch?.cancel()
        fieldWatch = nil
        guard shownFailure != nil || phase.isFailure else { return }
        shownFailure = nil
        failureTimer.cancel()
        refreshPhase()
        changed()
    }

    /// Échap, ✕ ou menu. Pendant l'écoute, seule cette dictée est abandonnée : celles qui se terminent continuent.
    /// Sinon, ce qui se termine est annulé et rien n'est collé.
    func cancel() {
        if let current = capture {
            cancelCapture(current)
            return
        }
        if phase.isFailure || shownFailure != nil {
            dismissFailure()
            return
        }
        guard !jobs.isEmpty || retrying else { return }
        generation += 1
        // Un collage envoyé ne peut plus être annulé. Sa confirmation doit conserver le vrai statut,
        // même si Échap arrive pendant la relecture du champ.
        for job in jobs where !job.pasteSent {
            job.cancelled = true
            job.capture.cancelled = true
            job.capture.localHearing?.stop()
            job.capture.abandonStream()
            job.capture.correctionClaimed = true
            job.task?.cancel()
            job.cancelSideWork()
            // Déjà dans l'historique, son texte y reste ; sinon, son audio peut encore être repris.
            if let url = job.url, job.capture.run.trace.dictationID == nil { cancelledAudio.keep(url, duration: job.duration) }
            job.capture.corrections?.cancel()
        }
        retrying = false
        refreshPhase()
        changed()
    }

    /// Le raccourci faisait partie d'une combinaison (fn + une flèche) : l'écoute qu'il vient d'ouvrir est abandonnée,
    /// et elle seule. Une dictée qui se termine ou un message affiché n'est pas concerné.
    func abandonCapture() {
        guard let current = capture else { return }
        cancelCapture(current, keepsAudio: false)
    }

    private func cancelCapture(_ current: Capture, keepsAudio: Bool = true) {
        current.cancelled = true
        current.localHearing?.stop()
        current.releaseTask?.cancel()
        current.voiceTailTask?.cancel()
        current.releaseFinished.resolve(.success(()))
        current.correctionClaimed = true
        current.audioWatch?.cancel()
        current.microphoneAccessWatch?.cancel()
        current.forgetPause()
        capture = nil
        stopMeter()
        current.startTask?.cancel()
        current.field.cancel()
        let stopped = closeMicrophone(current)
        current.pcm.close()
        // L'audio a pu partir, mais une annulation ne confirme ni son traitement ni sa facturation.
        recordStreaming(current, seconds: stopped?.duration ?? 0, succeeded: false, stoppedByWispad: true)
        current.session?.cancel()
        if keepsAudio, let stopped, let url = stopped.url, stopped.duration >= Self.minimumDuration {
            cancelledAudio.keep(url, duration: stopped.duration)
        }
        delete(stopped?.url ?? current.audioURL)
        current.corrections?.cancel()
        if let model { current.run.complete(.cancelled, model: model) }
        endGesture()
        refreshPhase()
        cue(.cancel)
        changed()
    }

    /// Ferme le micro de cette écoute, puis rend le son du Mac, qu'elle soit finie, annulée ou en échec : plus tôt, la
    /// fin de voix encore enregistrée l'entendrait revenir. `drained` est appelé au dernier paquet, avant la fermeture.
    /// Pendant le redémarrage du micro (`watchFirstAudio`), `stop()` attendrait la fin du moteur neuf sur le fil
    /// principal (file du micro) : Wispad resterait figé. Le micro se refermera seul en rendant la main
    /// (`abandonStart`), sans audio à garder : aucun paquet n'était arrivé, d'où le redémarrage.
    private func closeMicrophone(_ current: Capture, drained: (_ seconds: Double) -> Void = { _ in }) -> (url: URL?, duration: Double)? {
        defer {
            current.audio = nil
            restoreOutput()
        }
        guard let audio = current.audio else { return nil }
        audio.onPCM = nil
        audio.onPCMWithRMS = nil
        guard !current.restarting.withLock({ $0 }) else {
            audio.abandonStart()
            return nil
        }
        return audio.stop(drained: drained)
    }

    /// Écoute qui n'a pas pu commencer (micro refusé, capture impossible) ou micro resté muet : tout ce qu'elle a
    /// ouvert se referme, spectre et flux en direct compris.
    private func discard(_ current: Capture, outcome: DictationOutcome = .captureFailed) {
        current.cancelled = true
        current.localHearing?.stop()
        current.releaseTask?.cancel()
        current.voiceTailTask?.cancel()
        current.releaseFinished.resolve(.success(()))
        current.audioWatch?.cancel()
        current.microphoneAccessWatch?.cancel()
        current.forgetPause()
        capture = nil
        stopMeter()
        current.startTask?.cancel()
        current.field.cancel()
        current.pcm.close()
        let stopped = closeMicrophone(current)
        // Flux déjà branché quand le micro reste muet : refermé, sans audio rien n'a été envoyé ni facturé.
        current.session?.cancel()
        delete(stopped?.url ?? current.audioURL)
        if let model { current.run.complete(outcome, model: model) }
        endGesture()
        refreshPhase()
        changed()
    }

    private func finish(_ job: FinishJob) async {
        guard let model else { return }
        let current = job.capture
        defer {
            current.correctionClaimed = true
            current.run.complete(job.cancelled ? .cancelled : current.run.trace.outcome, model: model)
            settle(job)
        }
        // Écoute finie avant l'arrivée des clés : la transcription les attend ; sans elles, rien ne part.
        if current.session == nil, let keyWait = current.keyWait, let problem = await keyWait.value {
            current.run.trace.outcome = problem.outcome
            delete(job.url)
            guard !job.cancelled else { return }
            // La phase de la bulle est relue par `settle`.
            shownFailure = ShownFailure(message: problem.message, text: nil, offersHistory: false)
            model.statusBanner = problem.message
            model.openSettings(.engines)
            return
        }
        guard let heard = await transcribe(job, model: model), let written = await correct(heard, job: job, model: model) else { return }
        await deliver(written, from: heard, job: job, model: model)
        if !job.cancelled { observeCleanTranscript(written, from: heard, current: current, model: model) }
    }

    /// Dernière étape : dans l'historique, puis collé, dans l'ordre où les dictées ont été dites.
    private func deliver(_ written: WrittenText, from heard: HeardText, job: FinishJob, model: AppModel) async {
        let current = job.capture, context = current.context, url = job.url
        let speech = heard.speech, heardBy = speech.heardBy, finalText = written.text
        await waitForTurn(job)
        guard !job.cancelled else {
            delete(url)
            return
        }
        let identity = model.sync.deviceIdentity
        let storeBegan = KeyboardTap.now()
        let record = DictationRecord(
            finalText: finalText,
            rawText: heard.text,
            durationSeconds: job.duration,
            wordCount: WordCount.count(finalText),
            provider: heardBy.service,
            model: heardBy.model,
            targetApp: context.appName,
            targetBundle: context.bundleID,
            usageCategory: UsageClassifier.classify(bundleIdentifier: context.bundleID, appName: context.appName,
                                                    windowTitle: context.windowTitle).rawValue,
            insertionStatus: InsertionStatus.pending.rawValue,
            audioPath: url?.path,
            alternativeText: heard.streamAlternative,
            sourceDeviceID: identity.deviceId,
            sourceDeviceName: identity.deviceName,
            sourceDevicePlatform: identity.platform.rawValue
        )
        // Historique en échec : le texte se colle quand même, puis l'utilisateur l'apprend. Rien d'autre ne s'écrit.
        var saved = true
        do {
            try model.store.insert(record)
            current.run.trace.timings.storeMs = max(0, KeyboardTap.now() - storeBegan)
            model.sync.scheduleSyncIfEnabled(model: model)
            current.run.trace.dictationID = record.id
        } catch {
            saved = false
        }
        let insertionBegan = KeyboardTap.now()
        let status: InsertionStatus
        // Essai du premier lancement, dicté dans la fenêtre de Wispad : écrit directement dans le champ d'essai.
        // Un Cmd+V envoyé à soi-même et la lecture d'accessibilité de sa propre fenêtre ne sont pas fiables.
        let trial = model.onboarding.flatMap { $0.acceptsDictation(targetPID: context.pid) ? $0 : nil }
        if let trial {
            trial.receiveDictation(finalText)
            status = .inserted
        } else {
            context.rewritesSelection = written.rewritesSelection
            // Une sélection réécrite reste dans son champ : aucun autre n'est cherché.
            if context.rewritesSelection { context.probableInputKeys = nil }
            status = await model.dependencies.insert(finalText, context, { [weak job] in
                job.map { !$0.cancelled } ?? false
            }, { [weak self, weak job] in
                guard let self, let job, !job.cancelled else { return }
                job.pasteSent = true
                job.capture.marks.pasteSent = KeyboardTap.now()
                self.refreshPhase()
                self.changed()
            })
        }
        current.marks.pasted = KeyboardTap.now()
        current.run.trace.timings.insertionMs = max(0, KeyboardTap.now() - insertionBegan)
        current.run.trace.outcome = saved ? DictationOutcome(status) : .historyFailed
        guard saved else {
            endUnsaved(job, text: finalText, status: status)
            return
        }
        guard !job.cancelled else {
            model.persist("statut d'une dictée") { try model.store.updateStatus(id: record.id, status: InsertionStatus.cancelled.rawValue) }
            let retained = applyRetention(recordID: record.id, url: url, status: .cancelled, model: model)
            var stored = record
            stored.insertionStatus = InsertionStatus.cancelled.rawValue
            stored.audioPath = retained.path
            stored.audioExpiresAt = retained.expiresAt
            model.upsertHistoryRecord(stored)
            return
        }
        let category = UsageClassifier.classify(bundleIdentifier: context.bundleID, appName: context.appName,
                                                windowTitle: context.windowTitle).rawValue
        let deliverySaved = model.persist("statut d'une dictée") {
            try model.store.updateDelivery(
                id: record.id, status: status.rawValue,
                targetApp: context.appName, targetBundle: context.bundleID,
                usageCategory: category,
                preserveUnknownTarget: false
            )
        }
        var stored = record
        if deliverySaved {
            stored.insertionStatus = status.rawValue
            stored.targetApp = context.appName
            stored.targetBundle = context.bundleID
            stored.usageCategory = category
            let retained = applyRetention(recordID: record.id, url: url, status: status, model: model)
            stored.audioPath = retained.path
            stored.audioExpiresAt = retained.expiresAt
        } else {
            model.statusBanner = String(localized: "L'enregistrement local a échoué.")
        }
        model.upsertHistoryRecord(stored)
        model.sync.scheduleSyncIfEnabled(model: model)
        LatencyLog.append(
            LatencyLog.line(current.marks, mode: current.mode, status: status.rawValue),
            to: model.supportURL.appendingPathComponent(LatencyLog.fileName)
        )
        // Noms réparés par la correction : appris s'ils l'avaient déjà été dans une autre dictée récente. Jamais
        // d'une sélection réécrite sur consigne ni de l'essai du premier lancement.
        if !written.rewritesSelection, trial == nil {
            model.considerRepeatedFixes(raw: heard.text, final: finalText, dictationID: record.id, speech: speech,
                                        traceID: current.run.trace.id)
            model.considerSpellings(final: finalText, dictationID: record.id, speech: speech, traceID: current.run.trace.id)
        }
        if status.delivered {
            // Apprentissage seulement sur un texte vu dans le champ ; un champ illisible ne dit rien de plus.
            if status == .inserted, !context.usedProbableInput {
                watchCorrections(
                    of: finalText, status: status, pid: context.pid, selectionCommand: written.rewritesSelection,
                    writtenByWispad: trial != nil, speech: speech, traceID: current.run.trace.id
                )
            }
            // Collage normal : rien à signaler, la dictée reste de toute façon dans l'historique.
            // Collage envoyé dans un champ illisible (Codex, apps Electron) : pas de message à chaque dictée ;
            // « Coller la dernière dictée » et l'historique restent là si le texte manque.
            if deliverySaved { model.statusBanner = nil }
            job.delivered = true
            deliveredAt = Date()
            if let pid = context.pid, !job.cancelled, !context.usedProbableInput, Self.sendsAfterPaste(
                requested: current.sendAfterPaste, enabled: model.settings.sendWithShift, status: status,
                keystrokesAtEnd: current.keystrokesAtEnd, keystrokesNow: KeyboardTap.keystrokes,
                selectionCommand: written.rewritesSelection, trial: trial != nil
            ) {
                if !(await model.dependencies.pressReturn(pid)) {
                    model.statusBanner = String(localized: "Entrée retenue. Vérifie le champ avant d’envoyer.")
                }
            } else if status == .pasteSent, current.sendAfterPaste, model.settings.sendWithShift {
                model.statusBanner = String(localized: "Collage non confirmé. Vérifie le texte et envoie-le toi-même.")
            }
            if let note = job.announcement { pendingAnnouncement = note.message }
        } else if status == .copied {
            if deliverySaved { model.statusBanner = nil }
            job.delivered = true
            showCopied()
        } else {
            // Dictée finie hors d'un champ (commencée sans champ, ou curseur sorti du champ sans rien taper depuis) : la
            // carte attend que l'utilisateur clique dans un champ, et le texte s'y écrit. Pareil quand l'app n'a jamais lu
            // le collage : rien n'a pu s'écrire.
            let waitsForField = (status == .noTarget || (status == .failed && context.pasteIgnored))
                && TextInserter.followsFocus(context)
            offerReadyText(finalText, status: status, recordID: record.id, heldModifiers: context.heldModifiers,
                           leftTextField: context.leftTextField, waitsForField: waitsForField)
        }
        // La bulle part d'abord ; le ménage des vieux audios vient après, hors du fil principal.
        settle(job)
        await model.purgeAudioOffMain()
    }

    /// Dictée que l'historique n'a pas pu garder. Collée, son audio ne sert plus ; sinon la carte porte le seul exemplaire du
    /// texte, et l'audio reste sur le disque pour le prochain lancement (`recoverInterruptedDictation`).
    private func endUnsaved(_ job: FinishJob, text: String, status: InsertionStatus) {
        guard !job.cancelled else {
            delete(job.url)
            return
        }
        model?.statusBanner = String(localized: "L'enregistrement local a échoué.")
        guard status.delivered else {
            showFailure(String(localized: "Historique indisponible : copie le texte avant de fermer"), text: text)
            return
        }
        delete(job.url)
        job.delivered = true
        deliveredAt = Date()
        settle(job)
        announce(String(localized: "Texte collé, mais absent de l'historique : l'enregistrement a échoué."), relay: false, info: true)
    }

    /// Maj pour envoyer : Entrée suit un texte arrivé dans son champ, si le réglage est actif et que rien n'a été tapé
    /// ni cliqué depuis l'arrêt. Jamais pour une sélection réécrite sur consigne ni pour l'essai du premier lancement.
    static func sendsAfterPaste(requested: Bool, enabled: Bool, status: InsertionStatus, keystrokesAtEnd: Int,
                                keystrokesNow: Int, selectionCommand: Bool, trial: Bool) -> Bool {
        requested && enabled && status == .inserted && keystrokesNow == keystrokesAtEnd && !selectionCommand && !trial
    }

    /// Texte livré : le champ est surveillé pour apprendre les mots corrigés à la main (`CorrectionWatch.shouldStart`).
    private func watchCorrections(
        of text: String, status: InsertionStatus, pid: pid_t?, selectionCommand: Bool, writtenByWispad: Bool,
        speech: SpeechRequest, traceID: String?
    ) {
        guard let model, let pid, CorrectionWatch.shouldStart(
            status: status, learnCorrections: model.settings.learnCorrections,
            selectionCommand: selectionCommand, writtenByWispad: writtenByWispad
        ) else { return }
        model.dependencies.watchCorrections(text, pid, model.dictionary.map(\.term)) { [weak model] candidates in
            model?.considerLearning(candidates, dictated: text, speech: speech, traceID: traceID)
        }
    }

    /// Attend que la dictée précédente soit collée (ou abandonnée).
    func waitForTurn(_ job: FinishJob) async {
        try? await job.previous?.value()
    }

    /// La dictée est terminée : la suivante peut coller, la bulle suit.
    private func settle(_ job: FinishJob) {
        job.pasted.resolve(.success(()))
        guard let index = jobs.firstIndex(where: { $0 === job }) else { return }
        jobs.remove(at: index)
        // Bascule non annoncée (dictée annulée ou non collée) : la prochaine dictée relayée la dira.
        if !job.delivered, let note = job.announcement { announcedRelays.remove(note.service) }
        refreshPhase()
        changed()
    }

    func showFailure(_ message: String, text: String?, recordID: String? = nil, detail: String? = nil) {
        shownFailure = ShownFailure(message: message, text: text, recordID: recordID, detail: detail)
        refreshPhase()
        changed()
    }

    // MARK: - Texte prêt, faute de champ

    /// Raison courte, sous le titre de la carte, qui dit déjà que le texte attend. Collage retenu parce qu'une touche
    /// modificatrice est restée tenue : laquelle.
    static func readyReason(for status: InsertionStatus, heldModifiers: UInt64 = 0, leftTextField: Bool = false,
                            waitsForField: Bool = false) -> String {
        if waitsForField { return String(localized: "Clique dans un champ : le texte s'y écrira") }
        if status == .noTarget, leftTextField { return String(localized: "Le curseur a quitté le champ") }
        if status == .failed, heldModifiers != 0 {
            let keys = TextInserter.modifierNames(heldModifiers)
            return (heldModifiers & ModifierMask.relevant).nonzeroBitCount == 1
                ? String(localized: "Touche \(keys) maintenue")
                : String(localized: "Touches \(keys) maintenues")
        }
        switch status {
        case .noTarget: return String(localized: "Pas de champ où écrire")
        case .refusedSecure: return String(localized: "Champ sécurisé")
        case .failed: return String(localized: "Le texte n'est pas arrivé dans le champ")
        default: return String(localized: "Collage impossible")
        }
    }

    /// Message complet, hors de la carte (menu de Wispad, bandeau de la fenêtre) : la raison, puis que le texte
    /// attend. Toujours suivi de Copier dans la bulle.
    static func readyMessage(for status: InsertionStatus, heldModifiers: UInt64 = 0, leftTextField: Bool = false) -> String {
        let reason = readyReason(for: status, heldModifiers: heldModifiers, leftTextField: leftTextField)
        guard status != .failed || heldModifiers != 0 else { return reason }
        return String(localized: "\(reason) : le texte est prêt")
    }

    /// Échec avéré : le texte reste récupérable sans voler le focus, dans la carte et dans l'historique. Jamais copié
    /// d'office : ce que l'utilisateur avait dans son presse-papiers serait perdu (voir `copyReadyText`).
    private func offerReadyText(_ text: String, status: InsertionStatus, recordID: String?, heldModifiers: UInt64 = 0,
                                leftTextField: Bool = false, waitsForField: Bool = false) {
        guard let model else { return }
        Self.insertionLog.notice("récupération du collage : \(status.rawValue, privacy: .public)")
        let message = Self.readyMessage(for: status, heldModifiers: heldModifiers, leftTextField: leftTextField)
        let reason = Self.readyReason(for: status, heldModifiers: heldModifiers, leftTextField: leftTextField, waitsForField: waitsForField)
        model.statusBanner = message
        showFailure(message, text: text, recordID: recordID, detail: reason)
        if waitsForField, let shown = shownFailure { awaitField(for: shown.id, afterClick: status == .failed) }
    }

    /// Carte « Texte prêt » d'une dictée finie sans champ : tant qu'elle est là (12 s, en pause au survol), le
    /// curseur est relu toutes les 0,25 s ; dès qu'il entre dans un champ de texte reconnu, le texte s'y colle comme
    /// avec Coller. Un clic sur un champ qui n'annonce pas son focus (éditeur riche, app Electron) y place le curseur.
    /// Fermée, copiée, remplacée ou une nouvelle dictée lancée : l'attente s'arrête.
    /// `afterClick` : l'élément actif vient d'ignorer le collage, rien ne repart avant un nouveau clic.
    private func awaitField(for failure: UUID, afterClick: Bool) {
        fieldWatch?.cancel()
        let firstClick = model?.dependencies.clickSerial() ?? 0
        fieldWatch = Task { @MainActor [weak self] in
            var seenClick = firstClick
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: Self.fieldWatchNanoseconds)
                guard let self, self.awaitsField(failure) else { return }
                guard let model = self.model else { return }
                if afterClick, model.dependencies.clickSerial() == firstClick { continue }
                var ready = await model.dependencies.focusTakesText()
                let click = model.dependencies.clickSerial()
                if !ready, click != seenClick {
                    seenClick = click
                    ready = await model.dependencies.focusInputAtClick()
                }
                guard ready else { continue }
                guard !Task.isCancelled, self.awaitsField(failure) else { return }
                Self.insertionLog.notice("champ choisi après la dictée : collage")
                self.pasteReadyText()
                return
            }
        }
    }

    private func awaitsField(_ failure: UUID) -> Bool {
        guard let shown = shownFailure else { return false }
        return shown.id == failure && shown.text != nil && !shown.copied && capture == nil && !pastingAgain
    }

    /// Copier, dans la bulle : le texte part dans le presse-papiers et la bulle confirme « Copié ».
    func copyReadyText() {
        guard let model, let failure = shownFailure, let text = failure.text else { return }
        model.dependencies.copyText(text)
        model.statusBanner = String(localized: "Texte copié.")
        shownFailure = ShownFailure(message: String(localized: "Copié"), text: nil, copied: true)
        refreshPhase()
        changed()
    }

    /// macOS interdit d'écrire dans cette app : le texte est déjà dans le presse-papiers.
    private func showCopied() {
        shownFailure = ShownFailure(message: String(localized: "Copié. ⌘V pour coller"), text: nil, copied: true,
                                    seconds: Self.pasteYourselfSeconds)
        refreshPhase()
        changed()
    }

    /// Coller, dans la bulle : la bulle ne prend jamais le focus, le texte va donc au champ de l'app active.
    func pasteReadyText() {
        guard let failure = shownFailure, let text = failure.text else { return }
        let record = failure.recordID.flatMap { id in model?.history.first { $0.id == id } }
        dismissFailure()
        Task { @MainActor [weak self] in await self?.pasteAgain(text, record: record) }
    }

    /// Raccourci « Coller la dernière dictée » : la dernière dictée non insérée, sinon la dernière dictée, au
    /// curseur actuel. Ignoré pendant une écoute : la bulle et le micro servent à cette dictée.
    func pasteLastDictation() async {
        guard let model, capture == nil, !pastingAgain else { return }
        // Les dictées qui se terminent se collent d'abord, dans l'ordre.
        while let last = jobs.last {
            try? await last.pasted.value()
            if jobs.last === last { break }
        }
        guard capture == nil, !pastingAgain else { return }
        guard let record = PasteLastChoice.pick(model.history) else {
            dismissFailure()
            announce(String(localized: "Aucune dictée à coller"), relay: false, info: true)
            return
        }
        await pasteAgain(record.finalText, record: record)
    }

    /// Même collage qu'une dictée (presse-papiers restauré après), dans l'app au premier plan. Collé, il finit comme
    /// une dictée : statut et app dans l'historique, surveillance des corrections, et « Collé » dans la bulle.
    /// Sans champ, même message que la dictée.
    private func pasteAgain(_ text: String, record: DictationRecord?) async {
        guard let model, capture == nil, !pastingAgain else { return }
        pastingAgain = true
        defer { pastingAgain = false }
        dismissFailure()
        guard capture == nil else { return }
        let target = model.dependencies.frontmostApp()
        let status = await model.dependencies.insert(text, target, { [weak self] in self?.capture == nil }, {})
        if let record, let updated = PasteLastChoice.updatedStatus(previous: record.insertionStatus, outcome: status) {
            let category = target.appName == nil && target.bundleID == nil
                ? nil
                : UsageClassifier.classify(bundleIdentifier: target.bundleID, appName: target.appName).rawValue
            model.persist("statut d'une dictée") {
                try model.store.updateDelivery(
                    id: record.id, status: updated.rawValue,
                    targetApp: target.appName, targetBundle: target.bundleID, usageCategory: category
                )
            }
            model.updateHistoryDelivery(
                id: record.id, status: updated.rawValue,
                targetApp: target.appName, targetBundle: target.bundleID, usageCategory: category
            )
            model.sync.scheduleSyncIfEnabled(model: model)
        }
        switch status {
        case .inserted, .pasteSent:
            model.statusBanner = nil
            if status == .inserted, let record {
                // Une trace illisible compte comme une consigne : dans le doute, rien n'est appris.
                let traces = try? model.store.traces(dictationID: record.id)
                watchCorrections(
                    of: text, status: status, pid: target.pid,
                    selectionCommand: traces.map { list in list.contains { $0.selectionCommand == true } } ?? true,
                    writtenByWispad: false, speech: model.speechRequest(context: target), traceID: traces?.first?.id
                )
            }
            deliveredAt = Date()
            announce(String(localized: "Collé"), relay: false)
        case .cancelled: break
        case .copied: showCopied()
        default: offerReadyText(text, status: status, recordID: record?.id, heldModifiers: target.heldModifiers)
        }
    }

    /// Couleur de relais : seulement si la bulle montre cette dictée, pas l'écoute d'une autre.
    func showRelay(_ name: String) {
        if capture == nil { relay = name }
    }

    /// Phase montrée par la bulle et le menu : l'écoute d'abord, puis un message d'erreur, puis ce qui se termine.
    private func refreshPhase() {
        let next: DictationPhase
        if let capture {
            next = capture.releaseTask != nil ? .finishing : capture.listening ? .listening(capture.mode) : .starting
        } else if let shownFailure {
            next = .failure(shownFailure.message)
        } else if !jobs.isEmpty || retrying {
            next = .finishing
        } else {
            next = .idle
        }
        let text = capture == nil ? shownFailure?.text : nil
        if failureText != text { failureText = text }
        let detail = capture == nil ? shownFailure?.detail : nil
        if failureDetail != detail { failureDetail = detail }
        let copied = capture == nil && shownFailure?.copied == true
        if failureCopied != copied { failureCopied = copied }
        let offersHistory = shownFailure?.offersHistory ?? true
        if failureOffersHistory != offersHistory { failureOffersHistory = offersHistory }
        if phase != next { phase = next }
        scheduleFailureDismissal()
        // Relais, puis confirmation d'un mot appris, dès que la bulle est libre.
        if phase == .idle, notice == nil {
            presentIdleBubble()
        }
        guard let model else { return }
        // Ne pas libérer la file de collage avant la restauration du presse-papiers.
        // Son attente de confirmation est toutefois invisible ; une autre dictée reste prioritaire.
        let onlyConfirming = capture == nil && shownFailure == nil && !retrying
            && !jobs.isEmpty && jobs.allSatisfy(\.pasteSent)
        if onlyConfirming {
            model.overlay.hide()
        } else if phase != .idle {
            model.overlay.show()
        } else if notice == nil {
            model.overlay.hide()
        }
    }

    /// L'enregistrement reste dans l'historique : la bulle d'erreur se retire seule.
    private func scheduleFailureDismissal() {
        guard phase.isFailure, let failure = shownFailure, dismissing != failure.id else { return }
        dismissing = failure.id
        let seconds = failure.seconds ?? (failure.copied ? Self.copiedSeconds : Self.failureSeconds)
        failureTimer.start(seconds: seconds, paused: messagesHeld) { [weak self] in
            guard let self, self.shownFailure?.id == failure.id else { return }
            self.dismissFailure()
        }
    }

    /// Survol d'un message par le pointeur : les décomptes s'arrêtent, puis reprennent à la sortie.
    func holdMessages(_ held: Bool) {
        guard messagesHeld != held else { return }
        messagesHeld = held
        failureTimer.setPaused(held)
        noticeTimer.setPaused(held)
    }

    /// ✕ de la bulle : le message affiché part tout de suite, comme à la fin de son décompte.
    func closeMessage() {
        if phase.isFailure {
            dismissFailure()
        } else if phase == .idle {
            dismissCurrentNotice()
        }
    }

    func retranscribe(_ record: DictationRecord) async {
        dismissFailure()
        guard let model, !retrying else { return }
        guard capture == nil else {
            model.statusBanner = String(localized: "Une dictée est en cours : réessaie quand elle sera finie.")
            return
        }
        // Les dictées qui se terminent passent d'abord, puis la nouvelle transcription.
        while let last = jobs.last {
            try? await last.pasted.value()
            if jobs.last === last { break }
        }
        guard capture == nil, jobs.isEmpty, !retrying else { return }
        guard let path = record.audioPath, FileManager.default.fileExists(atPath: path) else {
            model.statusBanner = String(localized: "L'audio d'origine n'est plus disponible.")
            return
        }
        let run = DictationTraceRecorder(origin: .retry)
        run.trace.dictationID = record.id
        let problem = await model.voiceProblem()
        guard capture == nil, jobs.isEmpty, !retrying else { return }
        if let problem {
            run.complete(problem.outcome, model: model)
            tell(problem, model: model)
            return
        }
        let token = generation
        retrying = true
        model.statusBanner = String(localized: "Nouvelle transcription…")
        refreshPhase()
        changed()
        // A retry from History updates History; it must not paste into its own search field.
        let retryContext = DictationContext()
        retryContext.appName = record.targetApp
        retryContext.bundleID = record.targetBundle
        // Retranscription d'un ancien audio : pas de dictées récentes, le sujet peut avoir changé.
        let speech = model.speechRequest(context: retryContext)
        run.trace.outcome = .transcriptionFailed
        defer {
            run.complete(generation == token && !Task.isCancelled ? run.trace.outcome : .cancelled, model: model)
            if generation == token {
                retrying = false
                refreshPhase()
                changed()
            }
        }
        let transcriptionBegan = KeyboardTap.now()
        do {
            // Personne n'attend pour coller : seul le délai du réseau borne cet appel.
            let raw = FranglaisNormalizer.normalize(try await transcribeFile(URL(fileURLWithPath: path), speech: speech,
                                                                             seconds: record.durationSeconds, run: run, bounded: false),
                                                    language: model.settings.language)
            run.trace.timings.transcriptionMs = max(0, KeyboardTap.now() - transcriptionBegan)
            guard generation == token, !Task.isCancelled else { return }
            let correctionBegan = KeyboardTap.now()
            var request = CorrectionRequest(transcript: raw, dictionary: model.dictionary.map(\.term), appName: record.targetApp,
                                            structureDictation: model.settings.structureDictation, language: model.settings.language)
            request.termScores = model.termScores
            request.autoParagraphs = model.settings.autoParagraphs
            // La catégorie enregistrée garde le site d'origine (X dans Chrome) : le ton de la retranscription aussi.
            request.tone = record.usageCategory.flatMap(UsageKind.init(rawValue:)).map(model.tone(kind:))
                ?? model.tone(bundleID: record.targetBundle, appName: record.targetApp)
            request.dateFormat = model.settings.dateFormat
            request.numberFormat = model.settings.numberFormat
            request.speakerAgreement = model.settings.speakerAgreement
            let cleaned = await model.correct(raw, request, speech: speech)
            if cleaned.uncorrected { run.trace.uncorrected = true }
            if model.settings.cleanupEnabled {
                run.trace.timings.correctionMs = max(0, KeyboardTap.now() - correctionBegan)
            }
            for usage in cleaned.failedUsages { run.record(usage) }
            if let usage = cleaned.usage { run.record(usage) }
            model.recordCleanup(cleaned)
            let finalText = SpeakerAgreementRule.apply(FranglaisNormalizer.normalize(cleaned.text, language: model.settings.language),
                                                       agreement: model.settings.speakerAgreement,
                                                       language: model.settings.language)
            guard generation == token, !Task.isCancelled else { return }
            guard !finalText.isEmpty else {
                run.trace.outcome = .noSpeech
                model.statusBanner = String(localized: "La nouvelle transcription est vide. L'audio est conservé.")
                return
            }
            run.trace.outcome = .historyFailed
            let wordCount = WordCount.count(finalText)
            try model.store.updateTranscript(id: record.id, finalText: finalText, rawText: raw, wordCount: wordCount)
            try model.store.updateStatus(id: record.id, status: InsertionStatus.pending.rawValue)
            run.trace.outcome = .pending
            model.statusBanner = String(localized: "Transcription mise à jour. Utilise Copier pour l'insérer où tu veux.")
            model.updateHistoryTranscript(id: record.id, finalText: finalText, rawText: raw, wordCount: wordCount,
                                          status: InsertionStatus.pending.rawValue)
            model.sync.scheduleSyncIfEnabled(model: model)
        } catch {
            if run.trace.timings.transcriptionMs == nil {
                run.trace.timings.transcriptionMs = max(0, KeyboardTap.now() - transcriptionBegan)
            }
            guard generation == token, !Task.isCancelled else { return }
            model.statusBanner = speech.isLocal
                ? String(localized: "Transcription impossible sur ce Mac. L'audio est conservé.")
                : String(localized: "Transcription impossible. Vérifie la clé, le réseau et le quota du fournisseur. L'audio est conservé.")
        }
    }

    func preserveFailedAudio(_ url: URL, duration: Double, speech: SpeechRequest, context: DictationContext, model: AppModel, run: DictationTraceRecorder) {
        let heardBy = speech.heardBy
        let record = DictationRecord(
            finalText: "", rawText: "", durationSeconds: duration, wordCount: 0,
            provider: heardBy.service, model: heardBy.model,
            targetApp: context.appName, targetBundle: context.bundleID,
            insertionStatus: InsertionStatus.transcriptionFailed.rawValue,
            audioPath: url.path
        )
        do {
            try model.store.insert(record)
            run.trace.dictationID = record.id
            let retained = applyRetention(recordID: record.id, url: url, status: .transcriptionFailed, model: model)
            var stored = record
            stored.audioPath = retained.path
            stored.audioExpiresAt = retained.expiresAt
            model.upsertHistoryRecord(stored)
            Task { @MainActor [weak model] in await model?.purgeAudioOffMain() }
            model.statusBanner = speech.isLocal
                ? String(localized: "Transcription impossible sur ce Mac. Réessaie depuis l'historique.")
                : String(localized: "Transcription impossible. Vérifie la clé, le réseau et le quota, puis réessaie depuis l'historique.")
        } catch {
            model.statusBanner = String(localized: "Transcription et historique indisponibles. L'audio est conservé dans le dossier Audio de Wispad.")
        }
        showFailure(String(localized: "Transcription impossible : l'audio est gardé dans l'historique"), text: nil)
    }

    private func applyRetention(recordID: String, url: URL?, status: InsertionStatus, model: AppModel) -> (path: String?, expiresAt: Date?) {
        let succeeded = status == .inserted
        if RetentionPolicy.shouldDeleteImmediately(mode: model.settings.retention, insertionSucceeded: succeeded) {
            if model.persist("conservation de l'audio", { try model.store.clearAudio(ids: [recordID]) }) {
                if let url { model.removeLocalAudio(at: url.path) }
                return (nil, nil)
            } else {
                model.statusBanner = String(localized: "L'enregistrement local a échoué.")
            }
            return (url?.path, nil)
        }
        let expiry = RetentionPolicy.expiry(
            mode: model.settings.retention,
            temporaryHours: model.settings.temporaryHours,
            now: Date(),
            insertionSucceeded: succeeded
        )
        model.persist("conservation de l'audio") { try model.store.updateAudio(id: recordID, path: url?.path, expiresAt: expiry) }
        return (url?.path, expiry)
    }

    /// Compte le flux en direct d'une dictée, une seule fois (fin, annulation ou dictée trop courte).
    /// Sans succès explicite, le flux compte comme réussi s'il a démarré. Un flux arrêté par Wispad (annulation,
    /// dictée trop courte) est noté « annulé » : il n'entre pas dans les échecs des fournisseurs. Sur ce Mac, rien à compter.
    func recordStreaming(_ capture: Capture, seconds: Double, latencyMs: Int = 0, succeeded: Bool? = nil,
                                 stoppedByWispad: Bool = false) {
        guard !capture.streamUsageRecorded, let started = capture.streamAttemptedAt,
              capture.session != nil, let speech = capture.speech, !speech.isLocal, let model else { return }
        capture.streamUsageRecorded = true
        let ok = succeeded ?? (capture.streamStarted == true)
        let event = UsageEvent.transcription(
            provider: speech.provider,
            streaming: true,
            model: speech.liveModel,
            audioSeconds: seconds,
            latencyMs: latencyMs,
            succeeded: ok,
            at: started,
            fallback: capture.voiceFallback,
            failureCause: ok ? nil : (stoppedByWispad ? .cancelled : capture.streamFailure ?? .badResponse)
        )
        capture.run.record(event)
        model.recordUsage(event)
    }

    func transcribeFile(_ url: URL, speech: SpeechRequest, seconds: Double, run: DictationTraceRecorder, fallback: APIFallback? = nil,
                        bounded: Bool = true) async throws -> String {
        try Task.checkCancellation()
        guard let model else { throw CancellationError() }
        let started = Date()
        let answer: Result<String, any Error>
        do {
            answer = .success(bounded ? try await Self.boundedTranscription(url, speech: speech, seconds: seconds, model: model)
                                      : try await model.transcribe(url, speech: speech))
        } catch {
            answer = .failure(error)
        }
        // Sur ce Mac, rien n'est facturé et aucun service n'est à suivre.
        if !speech.isLocal {
            var failure: APIFailureCause?
            if case .failure(let error) = answer { failure = APIFailureCause.classify(error) }
            let event = UsageEvent.transcription(
                provider: speech.provider, streaming: false, model: speech.liveModel, billedModel: speech.fileModel,
                audioSeconds: seconds, latencyMs: Self.milliseconds(since: started), succeeded: failure == nil, at: started,
                fallback: fallback, failureCause: failure
            )
            run.record(event)
            model.recordUsage(event)
        }
        return try answer.get()
    }

    static func milliseconds(since date: Date) -> Int {
        Int(Date().timeIntervalSince(date) * 1_000)
    }

    /// Résultat d'une tâche s'il arrive dans le délai ; sinon nil, et la tâche continue.
    /// Échéance murale, hors du fil principal : une file déjà occupée ne doit pas
    /// repousser l'ouverture du flux au-delà des 150 ms (le micro est déjà ouvert).
    static func value<Value: Sendable>(of task: Task<Value, Never>, within seconds: Double) async -> Value? {
        let result = AsyncResult<Value?>()
        let priority = Task.currentPriority
        Task.detached(priority: priority) { result.resolve(.success(await task.value)) }
        Task.detached(priority: priority) {
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            result.resolve(.success(nil))
        }
        return (try? await result.value()) ?? nil
    }

    func delete(_ url: URL?) {
        guard let url else { return }
        try? FileManager.default.removeItem(at: url)
    }

    /// Au lancement : la dernière dictée commencée avant une fermeture inattendue (plantage), si son audio est encore
    /// là et qu'aucune dictée de l'historique ne le porte. Son fichier est réparé, puis rangé dans l'historique comme
    /// une transcription à refaire (« Réessayer »). Rend vrai si une dictée a été retrouvée.
    @discardableResult
    func recoverInterruptedDictation() -> Bool {
        guard let model, let lost = InterruptedDictation.take() else { return false }
        let url = URL(fileURLWithPath: lost.path)
        guard FileManager.default.fileExists(atPath: url.path) else { return false }
        let known = (try? model.store.dictations().contains { $0.audioPath == lost.path }) ?? true
        guard !known else { return false }
        guard let duration = WAVStream.repair(url: url), duration >= Self.minimumDuration else {
            delete(url)
            return false
        }
        let record = DictationRecord(
            finalText: "", rawText: "", durationSeconds: duration, wordCount: 0,
            provider: lost.provider, model: lost.model,
            targetApp: lost.appName, targetBundle: lost.bundleID,
            insertionStatus: InsertionStatus.transcriptionFailed.rawValue,
            audioPath: url.path
        )
        do {
            try model.store.insert(record)
        } catch {
            Self.audioLog.error("dictée interrompue retrouvée mais historique indisponible")
            return false
        }
        let retained = applyRetention(recordID: record.id, url: url, status: .transcriptionFailed, model: model)
        var stored = record
        stored.audioPath = retained.path
        stored.audioExpiresAt = retained.expiresAt
        model.upsertHistoryRecord(stored)
        Self.audioLog.notice("dictée interrompue retrouvée : rangée dans l'historique")
        return true
    }

    /// Reprend la dernière dictée annulée comme si elle finissait maintenant : transcrite, corrigée, gardée dans l'historique
    /// et collée là où est l'utilisateur. Rend la main une fois le texte collé. Faux s'il n'y a rien à reprendre, si une
    /// écoute est en cours ou s'il manque une clé ; dans ces deux derniers cas, l'audio reste disponible.
    @discardableResult
    func recoverCancelledDictation() async -> Bool {
        guard let model, capture == nil, !retrying, canRecoverCancelledDictation else { return false }
        if let problem = await model.voiceProblem() {
            tell(problem, model: model)
            return false
        }
        guard capture == nil, !retrying, model.updater.phase != .relaunching, let kept = cancelledAudio.take() else { return false }
        dismissFailure()
        let (context, field) = model.dependencies.captureContext()
        let heardBy = model.speechRequest(context: nil).heardBy
        InterruptedDictation(path: kept.url.path, provider: heardBy.service, model: heardBy.model,
                             appName: context.appName, bundleID: context.bundleID).save()
        let current = Capture(mode: .toggle, context: context, field: field, marks: LatencyMarks(pressed: nil),
                              run: DictationTraceRecorder(origin: .retry))
        if model.settings.cleanupEnabled, model.settings.useWindowContext, let pid = context.pid {
            let read = model.dependencies.readWindow
            current.window = Task { await read(pid) }
        }
        if model.settings.findProbableInput { context.probableInputKeys = KeyboardTap.typingKeys }
        context.preparation?.start(context)
        let job = FinishJob(capture: current, url: kept.url, duration: kept.duration, previous: jobs.last?.pasted)
        jobs.append(job)
        let task = Task { await finish(job) }
        job.task = task
        refreshPhase()
        changed()
        await task.value
        return true
    }

    private func startMeter() {
        meter?.stop()
        let ticker = FrameTicker { [weak self] elapsed in
            self?.pushLevel(elapsed: elapsed)
        }
        ticker.start { NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? NSScreen.main }
        meter = ticker
    }

    private func stopMeter() {
        meter?.stop()
        meter = nil
        if microphoneMuted { microphoneMuted = false }
    }

    /// Le spectre suit le micro à la cadence de l'écran : seulement pendant une écoute.
    var isMetering: Bool { meter != nil }

    private func pushLevel(elapsed: Double) {
        let audio = capture?.audio
        let muted = (audio?.digitalSilence ?? 0) >= Self.mutedAfter
        if microphoneMuted != muted { microphoneMuted = muted }
        voiceMeter.advance(by: elapsed, bands: audio?.bands ?? [])
    }

    /// Mots ajoutés au dictionnaire, à confirmer discrètement.
    private(set) var learnedNotice: [String] = []
    /// Ajouts en attente, regroupés jusqu’à trois par notification.
    @ObservationIgnored private var learningQueue: [String] = []
    /// Premier terme du groupe affiché, utilisé pour savoir si une notification est ouverte.
    var learningOffer: String? { learningOfferedTerms.first }
    private(set) var learningOfferedTerms: [String] = []
    /// Nouvelle version à rappeler dès que la bulle se libère après une dictée.
    @ObservationIgnored private(set) var pendingUpdate: ReleaseInfo?
    /// Nouvelle version dont la bulle affiche le rappel.
    @ObservationIgnored private(set) var updateOffer: ReleaseInfo?
    /// Le message de la bulle rappelle une nouvelle version de Wispad (Voir, Ne plus me rappeler).
    private(set) var noticeOffersUpdate = false

    /// Message bref montré dans la bulle quand aucune dictée n'est en cours.
    var notice: String?
    /// Départ automatique du message bref, en pause au survol.
    let noticeTimer = MessageTimer()

    /// Coupe le son du Mac juste après le son de début, pour qu'il reste audible.
    private func muteOutputAfterCue(_ current: Capture) {
        guard let model, model.settings.muteWhileDictating else { return }
        Task { @MainActor [weak self] in
            if model.settings.soundsEnabled, model.settings.volume(for: .start) > 0 { try? await Task.sleep(nanoseconds: 250_000_000) }
            guard let self, self.capture === current, current.listening, !self.outputMuted else { return }
            self.outputMuted = true
            model.dependencies.muteOutput(model.settings.muteWhileDictating, model.settings.muteMode)
        }
    }

    private func restoreOutput() {
        guard outputMuted else { return }
        outputMuted = false
        model?.dependencies.restoreOutput()
    }

    private func cue(_ sound: DictationCue) {
        guard let model, model.settings.soundsEnabled else { return }
        let volume = model.settings.volume(for: sound)
        guard volume > 0 else { return }
        model.dependencies.playCue(sound, volume)
    }

    private func changed() {
        onChange?()
    }
}

private extension DictationPhase {
    var isCapturing: Bool {
        switch self {
        case .starting, .listening: return true
        case .idle, .finishing, .failure: return false
        }
    }

    var isFailure: Bool {
        if case .failure = self { return true }
        return false
    }

    /// Une dictée se termine ou un message d'erreur est affiché.
    var isPending: Bool {
        switch self {
        case .finishing, .failure: return true
        case .idle, .starting, .listening: return false
        }
    }
}

// MARK: - Messages de la bulle

/// Messages de la bulle hors dictée : relais annoncé, mot appris à confirmer.
extension DictationCoordinator {
    /// Ligne de la bulle : « « Figma » ajouté au dictionnaire », « « A » et « B » ajoutés au dictionnaire »… La
    /// conjonction suit la langue de l'app.
    static func learnedLine(_ terms: [String]) -> String {
        let quoted = terms.map { String(localized: "« \($0) »") }
        switch quoted.count {
        case 0, 1: return String(localized: "\(quoted.first ?? "") ajouté au dictionnaire")
        case 2: return String(localized: "\(quoted[0]) et \(quoted[1]) ajoutés au dictionnaire")
        case 3: return String(localized: "\(quoted[0]), \(quoted[1]) et \(quoted[2]) ajoutés au dictionnaire")
        default: return String(localized: "\(quoted.count) mots ajoutés au dictionnaire")
        }
    }

    func notifyLearned(_ terms: [String]) {
        let incoming = terms.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        var seen = Set((learningQueue + learningOfferedTerms).map { $0.lowercased() })
        let unique = incoming.filter { seen.insert($0.lowercased()).inserted }
        learnedNotice = unique
        learningQueue.append(contentsOf: unique)
        if phase == .idle, notice == nil {
            presentNextLearningOffer()
        }
    }

    /// Annuler l’ajout : le groupe sort du dictionnaire et ne sera plus proposé.
    func declineLearning() {
        guard !learningOfferedTerms.isEmpty else { return }
        let terms = learningOfferedTerms
        learningOfferedTerms = []
        for term in terms { model?.refuseLearnedTerm(term) }
        Self.learningLog.notice("Gardés 0, refusés \(terms.count)")
        clearNotice()
    }

    /// Première bascule vers un relais pendant une panne : annoncée une fois, après le collage de cette dictée.
    func announceRelay(_ service: String, _ message: String, job: FinishJob) {
        guard announcedRelays.insert(service).inserted else { return }
        job.announcement = (service, message)
    }

    /// Correction voulue mais restée sans réponse : la dictée est collée quand même, et une panne ne se dit qu'une fois.
    /// Sans aucune clé de correction, il n'y a pas de panne à annoncer.
    func noteUncorrected(_ outcome: CleanupOutcome, job: FinishJob, model: AppModel) {
        let service = "uncorrected"
        guard outcome.uncorrected else {
            if outcome.usage?.succeeded == true { announcedRelays.remove(service) }
            return
        }
        job.capture.run.trace.uncorrected = true
        if capture == nil { uncorrected = true }
        if !model.dependencies.isOnline() {
            announceRelay(service, String(localized: "Hors connexion : texte collé sans relecture."), job: job)
        } else if outcome.usage != nil {
            announceRelay(service, String(localized: "Aucun service de relecture ne répond : texte collé tel que tu l'as dit."), job: job)
        }
    }

    static func updateMessage(_ version: SemanticVersion) -> String {
        String(localized: "Wispad \(version.name) est disponible")
    }

    /// Rappel d'une nouvelle version : le temps de lire et de cliquer, en pause au survol.
    static let updateSeconds = 10.0

    /// Nouvelle version à rappeler. La bulle attend de se libérer après une dictée (ou un autre message) : on est
    /// alors devant le Mac et on la regarde. Jamais pendant une dictée, jamais au premier plan.
    func offerUpdate(_ release: ReleaseInfo) {
        guard updateOffer?.version != release.version else { return }
        pendingUpdate = release
    }

    /// « Voir » : la fenêtre s'ouvre sur les notes de version.
    func openUpdateOffer() {
        guard let release = updateOffer else { return }
        clearNotice()
        model?.showUpdate(release)
    }

    /// « Ne plus me rappeler » : le message part et cette version ne sera plus rappelée (elle reste proposée dans
    /// Réglages › À propos).
    func declineUpdateOffer() {
        guard updateOffer != nil else { return }
        clearNotice()
    }

    /// Message bref dans la bulle, hors dictée.
    func announce(_ message: String, relay: Bool, confirmsLearning: Bool = false, info: Bool = false,
                  offersUpdate: Bool = false, seconds: Double? = nil) {
        // Pendant une dictée, la bulle sert à la dictée : le message est ignoré.
        guard phase == .idle, let model else { return }
        noticeIsRelay = relay
        noticeIsInfo = info
        noticeConfirmsLearning = confirmsLearning
        noticeOffersUpdate = offersUpdate
        if !offersUpdate { updateOffer = nil }
        notice = message
        model.overlay.show()
        let duration = seconds ?? (confirmsLearning ? Self.learningSeconds : Self.noticeSeconds)
        noticeTimer.start(seconds: duration, paused: messagesHeld) { [weak self] in
            guard let self, self.notice == message else { return }
            self.dismissCurrentNotice()
        }
    }

    /// Délai écoulé ou ✕ : les ajouts restent dans le dictionnaire.
    func dismissCurrentNotice() {
        guard notice != nil else { return }
        if noticeConfirmsLearning {
            let count = learningOfferedTerms.count
            learningOfferedTerms = []
            Self.learningLog.notice("Gardés \(count), refusés 0")
        }
        clearNotice()
    }

    /// Relais d'abord, puis la prochaine confirmation de mot, puis une nouvelle version, quand la bulle ne sert plus à
    /// dicter.
    @discardableResult
    private func presentIdleBubble() -> Bool {
        guard phase == .idle, notice == nil else { return false }
        if let message = pendingAnnouncement {
            pendingAnnouncement = nil
            announce(message, relay: true)
            return true
        }
        if presentNextLearningOffer() { return true }
        return presentUpdateOffer()
    }

    /// Rappel d'une nouvelle version, jamais pendant la configuration guidée. Une fois paru, il ne revient plus pour
    /// cette version, sauf s'il est interrompu par une dictée : il reparaît alors à la fin de celle-ci.
    @discardableResult
    private func presentUpdateOffer() -> Bool {
        guard phase == .idle, notice == nil, learningOffer == nil, let release = pendingUpdate,
              let model, model.onboarding == nil else { return false }
        pendingUpdate = nil
        announce(Self.updateMessage(release.version), relay: false, offersUpdate: true, seconds: Self.updateSeconds)
        updateOffer = release
        model.noteUpdateReminded(release.version)
        return true
    }

    @discardableResult
    private func presentNextLearningOffer() -> Bool {
        guard phase == .idle, notice == nil, learningOffer == nil, !learningQueue.isEmpty else { return false }
        let terms = Array(learningQueue.prefix(CorrectionLearner.maxTermsPerDictation))
        learningQueue.removeFirst(terms.count)
        learningOfferedTerms = terms
        announce(Self.learnedLine(terms), relay: false, confirmsLearning: true, seconds: Self.learningSeconds)
        return true
    }

    private func clearNotice() {
        noticeTimer.cancel()
        if phase != .idle, !learningOfferedTerms.isEmpty {
            learningQueue.insert(contentsOf: learningOfferedTerms, at: 0)
            learningOfferedTerms = []
        }
        // Rappel coupé par une dictée : il reparaît à la fin de celle-ci (sauf si une version plus récente l'a remplacé).
        if phase != .idle, let release = updateOffer, pendingUpdate == nil {
            pendingUpdate = release
        }
        updateOffer = nil
        let hadNotice = notice != nil
        notice = nil
        noticeIsRelay = false
        noticeIsInfo = false
        noticeConfirmsLearning = false
        noticeOffersUpdate = false
        guard phase == .idle else { return }
        if presentIdleBubble() { return }
        if hadNotice { model?.overlay.hide() }
    }
}
