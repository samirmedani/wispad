import Foundation

/// Vraie pause dans la parole, lue dans le niveau du micro : 350 ms sans voix, après de la voix. Le temps est celui du son
/// reçu, jamais l'horloge : un paquet en retard n'invente pas un silence. Le moteur de transcription n'y est pour rien,
/// la pause vaut donc pour xAI, OpenAI et un moteur sur le Mac.
public struct SpeechPause: Sendable {
    public static let pauseSeconds: TimeInterval = 0.35

    public enum Change: Equatable, Sendable { case paused, resumed }

    private var ear = Ear.quickToClose
    /// Son reçu depuis le début de l'écoute.
    public private(set) var heardSeconds: TimeInterval = 0
    /// Fin du dernier son de voix, dans ce temps ; nil : rien n'a encore été dit.
    public private(set) var voicedThrough: TimeInterval?
    public private(set) var isPaused = false

    public init() {}

    /// Silence en cours depuis la dernière voix ; nil tant que rien n'a été dit.
    public var silence: TimeInterval? { voicedThrough.map { max(0, heardSeconds - $0) } }

    /// Un paquet du micro : son niveau et sa durée. Rend le changement qu'il apporte, s'il y en a un.
    public mutating func note(rms: Double, seconds: TimeInterval) -> Change? {
        guard rms.isFinite, rms >= 0, seconds.isFinite, seconds > 0 else { return nil }
        heardSeconds += seconds
        if ear.hear(rms, seconds: seconds) == .voice {
            voicedThrough = heardSeconds
            guard isPaused else { return nil }
            isPaused = false
            return .resumed
        }
        // Une fraction de paquet d'arrondi ne doit pas repousser la pause au paquet suivant.
        guard !isPaused, let silence, silence >= Self.pauseSeconds - 0.001 else { return nil }
        isPaused = true
        return .paused
    }

    /// La personne cherche ses mots : le texte connu à cette pause s'arrête sur un mot qui en appelle un autre (« on a choisi la »,
    /// « ranger la cave et »). Le moteur y pose souvent un point, qui ne dit rien ; un « ? » ou un « ! » ferme la phrase.
    /// Français et anglais seulement : « die » ou « an » finissent d'autres phrases.
    public static func isHesitation(after text: String, language: DictationLanguage = .french) -> Bool {
        guard language.spoken(in: text).hasGrammar else { return false }
        let ending = String(text.suffix(60)).trimmingCharacters(in: .whitespacesAndNewlines)
        guard let last = ending.last, !"?!".contains(last), let word = StableSegments.words(ending).last else { return false }
        return openWords.contains(word.key)
    }

    /// Mots sur lesquels une phrase ne finit presque jamais. Une phrase qui le fait quand même est préparée à l'arrêt.
    private static let openWords: Set<String> = [
        "le", "la", "les", "l", "un", "une", "des", "du", "de", "d", "au", "aux", "à", "ce", "cet", "cette", "ces", "mon", "ma", "mes",
        "ton", "ta", "tes", "sa", "ses", "notre", "nos", "votre", "vos", "leur", "leurs", "et", "ou", "mais", "car", "que", "qu", "qui",
        "dont", "si", "quand", "comme", "parce", "dans", "par", "pour", "sur", "sans", "avec", "chez", "vers", "en", "je", "j", "tu",
        "il", "ils", "on", "ne", "se", "est", "c'est", "très", "euh", "heu", "the", "an", "my", "your", "our", "their", "and", "or",
        "but", "of",
    ]
}
