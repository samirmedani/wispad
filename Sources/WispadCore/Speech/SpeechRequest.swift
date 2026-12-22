import Foundation

public enum SpeechError: LocalizedError {
    /// Garde-fou : une voix gardée sur ce Mac a failli partir chez un fournisseur.
    static let staysHere = SpeechError.message("Cette voix reste sur ce Mac.")

    case message(String)
    /// Échec d'un fournisseur dont la cause est connue (délai, refus, code HTTP) : comptée dans Consommation.
    case failure(APIFailureCause, String)

    public var errorDescription: String? {
        switch self {
        case .message(let message): return message
        case .failure(_, let message): return message
        }
    }
}

public struct SpeechRequest: Sendable {
    /// Nom de service gardé dans l'historique pour une voix restée sur le Mac.
    public static let thisMac = "mac"

    /// Modèle qui transcrit sur ce Mac ; nil : la voix part chez `provider`. Une demande qui en porte un, même vide, n'envoie
    /// jamais de son (`LiveSpeechSession`, `BatchTranscriber`) : `provider` et sa clé n'y servent plus qu'à la relecture.
    public var localModel: String?
    public var isLocal: Bool { localModel != nil }
    /// Ce que l'historique garde : le service et le modèle qui ont entendu.
    public var heardBy: (service: String, model: String) {
        localModel.map { (Self.thisMac, $0) } ?? (provider.rawValue, liveModel)
    }

    public var provider: ProviderID
    public var liveModel: String
    public var fileModel: String
    public var apiKey: String
    public var language: DictationLanguage
    public var keyterms: [String]
    public var prompt: String
    /// Clé DeepSeek : si présente, la correction passe par DeepSeek au lieu du fournisseur vocal.
    public var cleanupKey: String?
    /// Clé OpenAI : relais de la correction (gpt-5.4-mini) quand DeepSeek ne répond pas.
    public var fallbackKey: String?
    /// Services de correction mis de côté (`ServiceHealth`) : ils ne servent qu'après les autres.
    public var pausedCleanups: Set<UsageAPI>
    /// Durée normale d'une correction, par modèle, mesurée sur ce Mac.
    public var cleanupPaces: [String: CleanupPace] = [:]
    /// Un second service est appelé quand le premier tarde. Non pour une correction préparée à une pause : personne ne
    /// l'attend encore.
    public var overlapsSlowCleanup = true
    /// Le texte à corriger est un passage d'une dictée plus longue (`CorrectionPassage`).
    public var isPassage = false
    /// Modèles qui ont refusé leur réglage de réflexion : il ne leur est plus envoyé.
    public var refusedReasoning: Set<String> = []
    /// Modèle de correction choisi dans Moteurs, et la clé de son fournisseur (nil : clé absente ou coupée, la
    /// correction reste automatique).
    public var cleanupChoice: CleanupChoice
    public var chosenCleanupKey: String?
    /// Relais de la correction choisi dans Moteurs, et la clé de son fournisseur : un modèle, `.off` pour aucun.
    /// `.automatic` (par défaut) : l'ordre automatique après le service principal.
    public var cleanupRelay: CleanupChoice
    public var relayCleanupKey: String?
    /// Clés actives de tous les services de correction, par compte : en automatique, un autre service sert quand ni DeepSeek, ni
    /// OpenAI, ni le fournisseur de voix n'ont la leur.
    public var cleanupKeys: [String: String] = [:]

    public init(
        provider: ProviderID,
        liveModel: String,
        fileModel: String,
        apiKey: String,
        language: DictationLanguage,
        keyterms: [String],
        prompt: String,
        cleanupKey: String? = nil,
        fallbackKey: String? = nil,
        pausedCleanups: Set<UsageAPI> = [],
        cleanupChoice: CleanupChoice = .automatic,
        chosenCleanupKey: String? = nil,
        cleanupRelay: CleanupChoice = .automatic,
        relayCleanupKey: String? = nil
    ) {
        self.provider = provider
        self.liveModel = liveModel
        self.fileModel = fileModel
        self.apiKey = apiKey
        self.language = language
        self.keyterms = keyterms
        self.prompt = prompt
        self.cleanupKey = cleanupKey
        self.fallbackKey = fallbackKey
        self.pausedCleanups = pausedCleanups
        self.cleanupChoice = cleanupChoice
        self.chosenCleanupKey = chosenCleanupKey
        self.cleanupRelay = cleanupRelay
        self.relayCleanupKey = relayCleanupKey
    }
}
