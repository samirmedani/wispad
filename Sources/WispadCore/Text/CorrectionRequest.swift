import Foundation

public struct CorrectionRequest: Equatable, Sendable {
    public static let cursorContextLimit = 500
    public var transcript: String
    public var dictionary: [String]
    /// Utilité de chaque mot du dictionnaire (`DictionaryChoice.scores`), pour choisir ceux à envoyer quand il y en a trop.
    public var termScores: [String: Double] = [:]
    public var appName: String?
    public var selectedText: String?
    public var nearbyText: String?
    /// Texte avant le point de collage. Une chaîne vide représente le début du champ, nil une lecture impossible.
    /// Aide à raccorder la dictée et à lever une ambiguïté d’accord.
    public var textBeforeCursor: String?
    /// Textes finaux des dictées récentes dans la même application. Contexte seulement : jamais à recopier.
    public var previousDictations: [String]
    /// Conversation visible dans la fenêtre où l'on dicte (fin du fil). Contexte seulement : jamais à recopier.
    public var windowText: String?
    /// Le fil visible peut éclairer un accord si le champ est réellement vide.
    public var windowMayResolveAgreement = false
    /// Autre transcription du même audio (le flux, quand le fichier a été retenu). Sert à départager un mot.
    public var alternativeTranscript: String?
    /// Passages qu'une seconde écoute sur le Mac a entendus autrement (\`LocalHearing\`) : départagent un passage de la
    /// transcription qui n'a pas de sens ; jamais une source de noms, de termes techniques ni de nombres.
    public var localDivergences: [LocalDivergence] = []
    public var structureDictation: Bool
    /// Réglages › Correction › Paragraphes automatiques : une longue dictée est découpée en paragraphes (ParagraphPolicy).
    public var autoParagraphs = true
    /// Silences entre les phrases, quand la voix a été écoutée sur ce Mac : où couper un paragraphe sans relecture.
    public var pauses: SpokenPauses?
    /// Langue réglée pour la dictée ; en automatique, la consigne suit la langue de la transcription.
    public var language: DictationLanguage
    /// Registre demandé pour l'app où l'on dicte.
    public var tone: DictationTone = .natural
    /// Format des dates et des heures (Réglages › Écriture) : exemples de la consigne, puis post-traitement.
    public var dateFormat = DictationDateFormat()
    /// Montants, pourcentages, unités et milliers (Réglages › Écriture) : exemples, puis post-traitement.
    public var numberFormat = DictationNumberFormat()
    /// Sélection entière à transformer : la dictée est alors une consigne sur ce texte (`SelectionCommand`).
    public var commandSelection: String?
    /// Accord de ce qui se rapporte à la personne qui dicte (Réglages › Écriture).
    public var speakerAgreement: SpeakerAgreement = .asHeard

    public init(
        transcript: String,
        dictionary: [String] = [],
        appName: String? = nil,
        selectedText: String? = nil,
        nearbyText: String? = nil,
        previousDictations: [String] = [],
        windowText: String? = nil,
        alternativeTranscript: String? = nil,
        structureDictation: Bool = true,
        language: DictationLanguage = .french
    ) {
        self.transcript = transcript
        self.dictionary = dictionary
        self.appName = appName
        self.selectedText = selectedText
        self.nearbyText = nearbyText
        self.previousDictations = previousDictations
        self.windowText = windowText
        self.alternativeTranscript = alternativeTranscript
        self.structureDictation = structureDictation
        self.language = language
    }
}
