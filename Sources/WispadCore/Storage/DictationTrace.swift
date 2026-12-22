import Foundation

public enum DictationOrigin: String, Codable, Equatable, Sendable {
    case hold
    case toggle
    case retry
}

/// Codes fermés : aucun message fournisseur ni contenu dicté n'entre dans les traces.
public enum DictationOutcome: String, Codable, Equatable, Sendable {
    case inserted
    case pasteSent
    case pending
    case noTarget
    case copied
    case refusedSecure
    case insertionFailed
    case transcriptionFailed
    case cancelled
    case noSpeech
    case microphoneDenied
    case captureFailed
    case keyUnavailable
    /// Le modèle de voix de ce Mac n'est pas encore là.
    case voiceUnavailable
    case historyFailed
    /// Consigne sur une sélection restée sans réponse : rien n'est collé.
    case commandFailed
}

/// Une valeur absente correspond à une étape non observée, jamais à une durée nulle.
public struct DictationTimings: Codable, Equatable, Sendable {
    public var microphoneMs: Int?
    public var firstAudioMs: Int?
    public var streamReadyMs: Int?
    public var transcriptionMs: Int?
    public var correctionMs: Int?
    public var insertionMs: Int?
    public var afterReleaseMs: Int?
    /// De la fin de l'écoute à l'envoi de ⌘V ; distinct de sa confirmation.
    public var pasteSentAfterReleaseMs: Int?
    public var confirmationMs: Int?
    /// Silence du micro juste avant l'arrêt demandé : dit si la correction pouvait déjà être prête. Absent : rien n'a été dit.
    public var silenceBeforeReleaseMs: Int?
    /// Arrêt demandé → voix retombée (0 : elle l'était déjà).
    public var tailMs: Int?
    /// Voix retombée → texte final demandé au flux.
    public var stopMs: Int?
    /// Texte retenu → appel de correction : contexte, dictées précédentes et seconde écoute. 0 : il était déjà parti.
    public var requestMs: Int?
    /// Écriture de la dictée dans l'historique, avant le collage.
    public var storeMs: Int?

    public init(
        microphoneMs: Int? = nil,
        firstAudioMs: Int? = nil,
        streamReadyMs: Int? = nil,
        transcriptionMs: Int? = nil,
        correctionMs: Int? = nil,
        insertionMs: Int? = nil,
        afterReleaseMs: Int? = nil
    ) {
        self.microphoneMs = microphoneMs
        self.firstAudioMs = firstAudioMs
        self.streamReadyMs = streamReadyMs
        self.transcriptionMs = transcriptionMs
        self.correctionMs = correctionMs
        self.insertionMs = insertionMs
        self.afterReleaseMs = afterReleaseMs
    }
}

public struct DictationAPICall: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var api: UsageAPI
    public var model: String
    public var latencyMs: Int
    public var succeeded: Bool
    public var fallback: APIFallback?
    /// Cause d'un appel raté (catégorie seulement) ; absente des traces plus anciennes.
    public var failureCause: APIFailureCause?
    /// Identifiant de la tentative précédente du même appel logique, sans contenu dicté.
    public var retryOf: String?

    public init(_ event: UsageEvent) {
        id = event.id
        api = event.api
        model = event.model
        latencyMs = event.latencyMs
        succeeded = event.succeeded
        fallback = event.fallback
        failureCause = event.failureCause
        retryOf = event.retryOf
    }

    private enum CodingKeys: String, CodingKey {
        case id, api, model, latencyMs, succeeded, fallback, failureCause, retryOf
    }

    private struct FallbackPayload: Codable {
        var fromAPI: UsageAPI
        var stage: String
        var reason: String
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(String.self, forKey: .id)
        api = try values.decode(UsageAPI.self, forKey: .api)
        model = try values.decode(String.self, forKey: .model)
        latencyMs = try values.decode(Int.self, forKey: .latencyMs)
        succeeded = try values.decode(Bool.self, forKey: .succeeded)
        if let payload = try values.decodeIfPresent(FallbackPayload.self, forKey: .fallback) {
            guard let stage = FallbackStage(rawValue: payload.stage),
                  let reason = FallbackReason(rawValue: payload.reason) else {
                throw DecodingError.dataCorruptedError(
                    forKey: .fallback, in: values, debugDescription: "Métadonnée de relais inconnue."
                )
            }
            fallback = APIFallback(fromAPI: payload.fromAPI, stage: stage, reason: reason)
        } else {
            fallback = nil
        }
        retryOf = try values.decodeIfPresent(String.self, forKey: .retryOf)
        // Cause inconnue d'une version plus récente : ignorée, la trace reste lisible.
        failureCause = (try? values.decodeIfPresent(String.self, forKey: .failureCause)).flatMap { $0.flatMap(APIFailureCause.init(rawValue:)) }
    }

    public func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(id, forKey: .id)
        try values.encode(api, forKey: .api)
        try values.encode(model, forKey: .model)
        try values.encode(latencyMs, forKey: .latencyMs)
        try values.encode(succeeded, forKey: .succeeded)
        if let fallback {
            try values.encode(
                FallbackPayload(fromAPI: fallback.fromAPI, stage: fallback.stage.rawValue, reason: fallback.reason.rawValue),
                forKey: .fallback
            )
        }
        try values.encodeIfPresent(failureCause?.rawValue, forKey: .failureCause)
        try values.encodeIfPresent(retryOf, forKey: .retryOf)
    }
}

/// Une correction lancée avant de connaître le texte retenu : pourquoi, quand, et ce qu'elle est devenue. Aucun texte.
public struct PreparedCorrectionTrace: Codable, Equatable, Sendable {
    public enum Reason: String, Codable, Sendable {
        /// Vraie pause du micro, pendant l'écoute.
        case pause
        /// Arrêt demandé, avec le meilleur texte connu.
        case release
        /// Texte final du flux, pendant que l'enregistrement complet le vérifie.
        case final
        /// Phrases terminées, corrigées pendant que la personne parle encore.
        case segment
    }

    public enum Fate: String, Codable, Sendable {
        /// Collée telle quelle.
        case used
        /// Un mot est arrivé pendant l'appel : annulée.
        case newWords
        /// Le texte retenu en dit un autre.
        case otherText
        /// Aucun service n'a répondu, ou sa réponse a été refusée.
        case failed
        /// Consigne sur une sélection, dictée annulée ou sans parole.
        case unneeded
    }

    public var reason: Reason
    /// Départ de l'appel par rapport à l'arrêt demandé : négatif pendant la parole.
    public var startMs: Int?
    public var fate: Fate?

    public init(reason: Reason, startMs: Int? = nil, fate: Fate? = nil) {
        self.reason = reason
        self.startMs = startMs
        self.fate = fate
    }
}

/// Longue dictée corrigée par phrases : ce qui était prêt à l'arrêt, et ce qui restait. Aucun texte.
public struct SegmentTrace: Codable, Equatable, Sendable {
    /// Pourquoi la dictée est repartie en un seul appel.
    public enum Whole: String, Codable, Sendable {
        /// La personne efface ou recommence.
        case erased
        case language
        /// La seconde écoute a entendu autre chose.
        case hearings
        /// Deux phrases sans réponse utilisable.
        case failures
        /// Trop de passages changés.
        case pieces
        /// Le garde-fou refuse l'ensemble.
        case refused
    }

    /// Phrases corrigées pendant la parole et collées.
    public var kept: Int
    /// Phrases corrigées pendant la parole, puis rendues : reprise, autre texte, échec.
    public var returned: Int
    /// Mots corrigés après l'arrêt, ou à la dernière pause.
    public var remainingWords: Int
    public var whole: Whole?

    public init(kept: Int, returned: Int, remainingWords: Int, whole: Whole? = nil) {
        self.kept = kept
        self.returned = returned
        self.remainingWords = remainingWords
        self.whole = whole
    }
}

/// D'où vient le texte brut retenu. Aucune transcription n'est stockée ici.
public enum TranscriptSource: String, Codable, Equatable, Sendable {
    case stream
    case file
    /// Entendu sur ce Mac : par son moteur de voix, ou par la seconde écoute (`LocalHearing`) quand rien d'autre n'a répondu.
    case local
}

/// Pourquoi cette source a été retenue. Aucun texte.
public enum TranscriptChoice: String, Codable, Equatable, Sendable {
    case equivalent
    case diverged
    /// Le flux et la seconde écoute du Mac concordent assez : la vérification fichier a été évitée.
    case consensus
    /// Le fichier différait, mais la seconde écoute du Mac a donné raison au flux sur chaque passage (`ListeningVote`).
    case voted
    case fileTimeout
    case fileFailed
    case streamEmpty
    /// Le flux et le fichier cloud sont revenus vides : la seconde écoute sur le Mac a sauvé la dictée.
    case localRescue
    /// La voix est restée sur ce Mac : un seul moteur, rien à départager.
    case onThisMac
    case settingOff
}

public struct DictationTrace: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var dictationID: String?
    public var createdAt: Date
    public var origin: DictationOrigin
    public var timings: DictationTimings
    public var calls: [DictationAPICall]
    public var outcome: DictationOutcome
    /// Repli fichier parce que la fin du flux n'était pas fiable. Aucun texte.
    public var streamFallback: StreamEndFallback?
    /// Source du texte brut retenu, quand la fin de dictée l'a tranchée.
    public var transcriptSource: TranscriptSource?
    /// Raison de ce choix. Absente sur les traces d'avant la vérification fichier.
    public var transcriptChoice: TranscriptChoice?
    /// Délai observé du fichier, en millisecondes. Absent s'il n'a pas été demandé.
    public var fileLatencyMs: Int?
    /// Corrections préparées avant de connaître le texte retenu. Absent : aucune.
    public var earlyCorrections: Int?
    /// Le détail de chacune, dans l'ordre des départs.
    public var preparations: [PreparedCorrectionTrace]?
    /// Passages entendus autrement par la seconde écoute sur le Mac et donnés à la correction (absent : aucune).
    public var localPassages: Int?
    /// La correction collée était déjà prête (ou en cours) au moment d'arrêter.
    public var earlyCorrectionUsed: Bool?
    /// Flux et fichier en désaccord : nombre de mots qui diffèrent après normalisation. Aucun texte.
    public var divergentWords: Int?
    /// Nombre de mots du flux et du fichier quand ils sont comparés (un flux doublé se voit ici). Aucun texte.
    public var streamWords: Int?
    public var fileWords: Int?
    /// Consigne appliquée au texte sélectionné au lieu d'une dictée à coller.
    public var selectionCommand: Bool?
    /// Passages où flux et seconde écoute du Mac, d'accord entre eux, ont remplacé le fichier. Absent : aucun.
    public var listeningVotes: Int?
    /// Correction voulue, mais aucun service n'a répondu : texte collé avec les seules finitions de ce Mac.
    public var uncorrected: Bool?
    /// Correction par phrases. Absent : un seul appel a suffi.
    public var segments: SegmentTrace?
    /// `CleanTranscript`, observée sans être appliquée : elle aurait collé ce texte sans modèle. Absent : rien à observer.
    public var modelAvoidable: Bool?
    /// Le texte aurait alors été exactement le même. Absent si la règle demande le modèle.
    public var modelAvoidableSameText: Bool?

    public init(
        id: String = UUID().uuidString,
        dictationID: String? = nil,
        createdAt: Date = Date(),
        origin: DictationOrigin,
        timings: DictationTimings = DictationTimings(),
        calls: [DictationAPICall] = [],
        outcome: DictationOutcome = .pending,
        streamFallback: StreamEndFallback? = nil,
        transcriptSource: TranscriptSource? = nil,
        transcriptChoice: TranscriptChoice? = nil,
        fileLatencyMs: Int? = nil
    ) {
        self.id = id
        self.dictationID = dictationID
        self.createdAt = createdAt
        self.origin = origin
        self.timings = timings
        self.calls = calls
        self.outcome = outcome
        self.streamFallback = streamFallback
        self.transcriptSource = transcriptSource
        self.transcriptChoice = transcriptChoice
        self.fileLatencyMs = fileLatencyMs
    }
}
