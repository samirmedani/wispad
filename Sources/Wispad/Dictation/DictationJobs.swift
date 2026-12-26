import AppKit
import Foundation
import os
import WispadCore

// Étapes d'une dictée suivies par le coordinateur : l'écoute, puis sa fin en arrière-plan.

/// Fin du flux en direct : son texte final, ou ce qui l'en a empêché.
struct StreamEnd: Sendable {
    var started: Bool
    var finish: StreamFinish?
    var failure: APIFailureCause?
}

/// Dictée en cours d'écoute : micro, audio gardé pour le flux en direct, contexte de l'app.
@MainActor
final class Capture {
    let mode: ListenMode
    let context: DictationContext
    let field: Task<FieldSnapshot?, Never>
    let pcm = PCMRelay()
    /// Voix et silences de cette écoute, suivis sur le fil du micro.
    let speechPause = OSAllocatedUnfairLock(initialState: SpeechPause())
    /// Langue réglée au début de la dictée.
    var language: DictationLanguage { context.language }
    let marks: LatencyMarks
    let run: DictationTraceRecorder
    var listening = false
    /// Fermeture demandée : finit la dernière syllabe sans rendre le moteur partagé à une nouvelle écoute.
    var releaseTask: Task<Void, Never>?
    var voiceTailTask: Task<Void, Never>?
    let releaseFinished = AsyncResult<Void>()
    var cancelled = false
    var didSignalReady = false
    /// Maj pour envoyer : demandé à l'arrêt, avec le compte des frappes à cet instant (une frappe depuis l'annule).
    var sendAfterPaste = false
    var keystrokesAtEnd = 0
    /// Touches de frappe à l'arrêt : une frappe depuis empêche de chercher un champ probable.
    var typingKeysAtEnd = 0
    var audio: (any AudioRecording)?
    var audioURL: URL?
    var speech: SpeechRequest?
    var session: (any SpeechStreaming)?
    /// Clés encore en route à l'appui (première lecture du coffre) : leur arrivée, ou ce qui empêche la dictée.
    /// Le micro écoute pendant ce temps ; la transcription part seulement après.
    var keyWait: Task<VoiceProblem?, Never>?
    /// Seconde écoute sur le Mac, pour la seule correction (`LocalHearingSession`) ; nil si indisponible.
    var localHearing: (any LocalHearingSession)?
    var startTask: Task<Bool, Never>?
    /// Texte final demandé au flux (`requestFinalText`).
    private(set) var streamEnd: Task<StreamEnd, Never>?
    /// Flux en direct branché (true), en échec (false), ou pas encore fixé (nil).
    var streamStarted: Bool?
    /// Flux en direct en échec : la cause lue dans l'erreur (connexion, délai, refus).
    var streamFailure: APIFailureCause?
    var streamAttemptedAt: Date?
    var streamUsageRecorded = false
    var voiceFallback: APIFallback?
    /// Conversation visible dans la fenêtre, lue pendant l'écoute pour la seule correction.
    var window: Task<String?, Never>?
    /// Dernier texte donné par le flux, et son rang d'arrivée : un texte plus ancien, traité après, est ignoré.
    var latestHeard = ""
    var heardRank = 0
    /// Attente du texte qui suit une pause, annulée par la voix qui reprend, l'arrêt ou Échap.
    var pauseWait: Task<Void, Never>?
    /// Corrections de cette dictée, entières ou par phrases.
    var corrections: SegmentedCorrection?
    /// Corrections de tout le texte connu, préparées avant de connaître le texte retenu.
    var earlyCorrections: [EarlyPreparation] = []
    /// La fin de dictée a choisi sa correction : plus rien ne se prépare.
    var correctionClaimed = false
    /// Surveillance du premier paquet audio (`MicrophoneStartWatch`).
    var audioWatch: Task<Void, Never>?
    /// Redémarrage du micro encore sur sa file : `stop()` attendrait sa fin sur le fil principal. Levé par le
    /// redémarrage lui-même dès qu'il rend la main, sans attendre le fil principal.
    let restarting = OSAllocatedUnfairLock(initialState: false)
    /// Surveillance de l'accès au micro pendant l'écoute (retiré dans Réglages Système).
    var microphoneAccessWatch: Task<Void, Never>?

    init(mode: ListenMode, context: DictationContext, field: Task<FieldSnapshot?, Never>, marks: LatencyMarks, run: DictationTraceRecorder) {
        self.mode = mode
        self.context = context
        self.field = field
        self.marks = marks
        self.run = run
    }

    /// Demande le texte final au flux, une seule fois, hors du fil principal : dès le dernier paquet parti, sans attendre
    /// la fermeture du fichier, la bulle ni le son de fin (environ 80 ms, mesuré le 21 décembre 2026).
    @discardableResult
    func requestFinalText() -> Task<StreamEnd, Never>? {
        if let streamEnd { return streamEnd }
        guard let session else { return nil }
        let startTask = startTask
        marks.finalize = KeyboardTap.now()
        let task = Task.detached(priority: .userInitiated) { () async -> StreamEnd in
            guard await startTask?.value ?? false else { return StreamEnd(started: false) }
            do {
                return StreamEnd(started: true, finish: try await session.finish())
            } catch {
                return StreamEnd(started: true, failure: APIFailureCause.classify(error))
            }
        }
        streamEnd = task
        return task
    }

    /// Préparation qui vaut pour ce texte. Sans réponse à une pause, elle ne vaut plus rien : l'arrêt réessaie.
    func prepared(for text: String) -> CorrectionLedger? {
        let wording = TranscriptEquivalence.Wording(text, language: language)
        return earlyCorrections.last {
            !$0.ledger.discarded && $0.wording == wording && !($0.reason == .pause && $0.ledger.ready?.isFailed == true)
        }?.ledger
    }

    func forgetPause() {
        pauseWait?.cancel()
        pauseWait = nil
    }

    /// Correction coupée en route : rien de ce qui était préparé ne se colle.
    func forgetCorrections() {
        corrections?.cancel()
        corrections = nil
        earlyCorrections = []
    }

    /// Échap pendant la fin : ni branchement ni texte final à attendre (12 s au pire).
    func abandonStream() {
        startTask?.cancel()
        streamEnd?.cancel()
    }
}

/// Dictée terminée côté micro : transcription, correction et collage, en arrière-plan.
@MainActor
final class FinishJob {
    let capture: Capture
    let url: URL?
    let duration: Double
    /// Collage de la dictée précédente : attendu avant de coller celle-ci.
    let previous: AsyncResult<Void>?
    let pasted = AsyncResult<Void>()
    var cancelled = false
    var task: Task<Void, Never>?
    /// Fichier : annulé avec la dictée, son coût reste compté.
    var cancelSideWork: () -> Void = {}
    /// Texte collé (ou envoyé au collage).
    var delivered = false
    /// ⌘V envoyé : seule la confirmation reste, sans spectre de traitement.
    var pasteSent = false
    /// Première bascule de la panne vers un relais, à annoncer une fois ce texte collé.
    var announcement: (service: String, message: String)?

    init(capture: Capture, url: URL?, duration: Double, previous: AsyncResult<Void>?) {
        self.capture = capture
        self.url = url
        self.duration = duration
        self.previous = previous
    }
}

/// Texte retenu à la fin d'une dictée, et ce que la correction doit savoir de lui.
@MainActor
struct HeardText {
    var text: String
    /// Demande au service qui l'a donné : le relais, s'il a pris la suite.
    var speech: SpeechRequest
    /// Flux qui contredit le fichier, gardé avec la dictée dans l'historique.
    var streamAlternative: String?
    /// Le même, donné à la correction comme autre écoute seulement s'il recoupe le fichier.
    var alternative: String?
    /// L'autre transcription en ligne lorsque flux et fichier ont tous deux abouti : garde contre la seconde écoute.
    var otherCloud: String?
    /// Seconde écoute du Mac, si elle a déjà été lue.
    var local: String?
    /// Silences entre les phrases, quand la voix a été écoutée sur ce Mac.
    var pauses: SpokenPauses?
}

/// Texte corrigé, prêt à coller.
struct WrittenText {
    var text: String
    /// Sélection réécrite sur consigne : ce n'est pas la parole de la personne.
    var rewritesSelection: Bool
    /// Demande à laquelle un modèle a répondu en un seul appel.
    var answered: CorrectionRequest?
}

struct FileAttempt: Sendable {
    var text: String
    var started: Date
    var latencyMs: Int
    var failed: Bool
    /// Faux si l'appel a été annulé avant d'être envoyé : rien à facturer.
    var called: Bool
    /// Appel raté : la cause lue dans l'erreur.
    var failureCause: APIFailureCause? = nil
}

@MainActor
struct EarlyPreparation {
    let text: String
    let wording: TranscriptEquivalence.Wording
    let reason: PreparedCorrectionTrace.Reason
    let ledger: CorrectionLedger
}

struct PreparedCorrection: Sendable {
    var outcome: CleanupOutcome
    var milliseconds: Int
    var isFailed: Bool { outcome.uncorrected || outcome.usage?.succeeded == false }
}

/// Un appel fichier déjà lancé. `account` ne le compte qu'une fois, même s'il finit après la dictée.
@MainActor
final class FileLedger {
    /// Rempli par l'appel avant son retour, sans attente ni seconde requête.
    final class Completion {
        var attempt: FileAttempt?
    }
    let task: Task<FileAttempt, Never>
    let completion: Completion
    let sent = Date()
    private var recorded = false
    private let speech: SpeechRequest
    private let seconds: Double
    private let run: DictationTraceRecorder
    private let model: AppModel

    init(task: Task<FileAttempt, Never>, completion: Completion, speech: SpeechRequest, seconds: Double, run: DictationTraceRecorder, model: AppModel) {
        self.task = task
        self.completion = completion
        self.speech = speech
        self.seconds = seconds
        self.run = run
        self.model = model
    }

    func account() async {
        let attempt = await task.value
        guard attempt.called, !recorded else { return }
        recorded = true
        let event = UsageEvent.transcription(
            provider: speech.provider, streaming: false, model: speech.liveModel, billedModel: speech.fileModel,
            audioSeconds: seconds, latencyMs: attempt.latencyMs, succeeded: !attempt.failed,
            at: attempt.started, failureCause: attempt.failureCause
        )
        run.adopt(event, model: model)
        model.recordUsage(event)
        model.recordHealth(ServiceHealth.voice(speech.provider), succeeded: !attempt.failed, cause: attempt.failureCause)
    }
}

/// Une correction, annulable et comptée une seule fois : un appel, ou l'assemblage de plusieurs (`SegmentedCorrection`).
@MainActor
final class CorrectionLedger {
    private final class Completion { var value: PreparedCorrection? }
    /// Ce qui est parti, noté par l'appel lui-même.
    final class Departure {
        /// Instant du départ, sur l'horloge des frappes ; nil : annulée avant de partir.
        var at: Int?
        var request: CorrectionRequest?
        /// Assemblage : les appels dont le texte est fait, chacun compté à part.
        var parts: [CorrectionLedger] = []
        var segments: SegmentTrace?
    }
    private let completion = Completion()
    let departure: Departure
    /// Ce que cette correction est devenue, pour la trace ; nil tant que rien ne l'a tranché.
    var fate: PreparedCorrectionTrace.Fate?
    let task: Task<PreparedCorrection, Never>
    var ready: PreparedCorrection? { completion.value }
    private(set) var discarded = false
    /// Encore en route, et encore utile.
    var isPending: Bool { ready == nil && !discarded }
    private var recorded = false

    init(task source: Task<PreparedCorrection, Never>, departure: Departure = Departure()) {
        self.departure = departure
        let completion = completion
        task = Task { @MainActor in
            await withTaskCancellationHandler {
                let prepared = await source.value
                completion.value = prepared
                return prepared
            } onCancel: { source.cancel() }
        }
    }

    /// Garde les préparations achevées : le fichier peut encore confirmer leur texte.
    func discardIfPending() {
        guard isPending else { return }
        discarded = true
        fate = .newWords
        task.cancel()
    }

    /// Son texte est celui de la dictée : la trace distingue une correction servie d'un appel sans réponse.
    func markUsed() {
        departure.parts.forEach { $0.markUsed() }
        fate = ready?.isFailed == true ? .failed : .used
    }

    func account(model: AppModel, run: DictationTraceRecorder) async -> PreparedCorrection {
        let prepared = await task.value
        if !recorded, departure.parts.isEmpty {
            recorded = true
            for usage in prepared.outcome.failedUsages { run.adopt(usage, model: model) }
            if let usage = prepared.outcome.usage { run.adopt(usage, model: model) }
            model.recordCleanup(prepared.outcome, affectsHealth: !task.isCancelled)
        }
        return prepared
    }
}

struct ShownFailure {
    let id = UUID()
    var message: String
    var text: String?
    /// Dictée de l'historique dont le texte est proposé : son statut suit un nouveau collage réussi.
    var recordID: String?
    /// Confirmation « Copié », après un clic sur Copier ou faute d'accès à l'app visée.
    var copied = false
    /// Durée d'affichage, si elle diffère de l'habituelle.
    var seconds: Double?
    /// Le bouton Historique est proposé ; jamais pour un micro qui n'a pas démarré (rien d'enregistré).
    var offersHistory = true
    /// Raison courte sous le titre de la carte « Texte prêt à copier » ; nil : la carte montre le message.
    var detail: String?
}
