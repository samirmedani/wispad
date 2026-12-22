import Foundation

public enum DictationLanguage: String, Codable, CaseIterable, Identifiable, Sendable {
    case french = "fr"
    case english = "en"
    case german = "de"
    case spanish = "es"
    case italian = "it"
    case portuguese = "pt"
    case dutch = "nl"
    case polish = "pl"
    case greek = "el"
    case arabic = "ar"
    case chinese = "zh"
    case japanese = "ja"
    case korean = "ko"
    case vietnamese = "vi"
    case auto

    public var id: String { rawValue }

    /// Chaque langue dans sa langue : elle se reconnaît quelle que soit celle de l'interface.
    public var title: String {
        switch self {
        case .french: return "Français"
        case .english: return "English"
        case .german: return "Deutsch"
        case .spanish: return "Español"
        case .italian: return "Italiano"
        case .portuguese: return "Português"
        case .dutch: return "Nederlands"
        case .polish: return "Polski"
        case .greek: return "Ελληνικά"
        case .arabic: return "العربية"
        case .chinese: return "中文"
        case .japanese: return "日本語"
        case .korean: return "한국어"
        case .vietnamese: return "Tiếng Việt"
        case .auto: return "Automatique"
        }
    }

    /// Code de la langue ; nil quand le moteur la devine.
    public var isoCode: String? { self == .auto ? nil : rawValue }

    /// Langue dont Wispad connaît la grammaire, les nombres et les dates. Les autres ne reçoivent que ce qui vaut partout
    /// (`PlainFinish`, `PlainGuard`) : une règle française ou anglaise abîmerait leur texte. « Automatique » n'est pas une
    /// langue : `spoken(in:)` d'abord.
    public var hasGrammar: Bool { self == .french || self == .english }

    /// S'écrit sans espace entre les mots ni entre les phrases.
    public var isUnspaced: Bool { self == .chinese || self == .japanese }

    /// La langue réglée, ou celle du texte en automatique.
    public func spoken(in text: String) -> DictationLanguage { self == .auto ? TranscriptLanguage.guess(text) : self }

    /// xAI accepte les quatorze codes (docs.x.ai, « Speech to Text », décembre 2026).
    public var xaiCode: String? { isoCode }

    /// Codes ISO 639-1, tous acceptés par OpenAI (« Speech to text », décembre 2026). En automatique, les langues attendues :
    /// français et anglais, et celles de ce Mac.
    public var openAICodes: [String] { openAICodes(onThisMac: Self.onThisMac) }

    func openAICodes(onThisMac: [DictationLanguage]) -> [String] {
        guard self == .auto else { return [rawValue] }
        return ["fr", "en"] + onThisMac.filter { !$0.hasGrammar }.map(\.rawValue)
    }

    /// Langue de dictée d'une nouvelle installation : la première du Mac si Wispad la connaît, sinon l'anglais.
    public static func preferred(_ languages: [String] = Locale.preferredLanguages) -> DictationLanguage {
        languages.first.flatMap(named) ?? .english
    }

    /// Langues du Mac que Wispad connaît, dans l'ordre de la personne.
    static func known(_ languages: [String]) -> [DictationLanguage] {
        var result: [DictationLanguage] = []
        for language in languages.compactMap(named) where !result.contains(language) { result.append(language) }
        return result
    }

    static let onThisMac = known(Locale.preferredLanguages)

    /// Langue d'un code du système : « pt-BR », « zh-Hans-CN », « fr_CA ».
    public static func named(_ code: String) -> DictationLanguage? {
        let language = DictationLanguage(rawValue: code.prefix { $0 != "-" && $0 != "_" }.lowercased())
        return language == .auto ? nil : language
    }
}

/// Langue d'une transcription, quand la dictée est réglée en automatique. L'écriture tranche d'abord, puis la reconnaissance
/// d'Apple, sur le Mac, pour les autres langues que le français et l'anglais (`LanguageGuess`). Ces deux-là se départagent
/// d'après leurs mots outils les plus fréquents ; une égalité garde le français (franglais technique).
public enum TranscriptLanguage {
    /// `likely` : langue de la personne, gardée quand le texte est trop court ou ambigu.
    public static func guess(_ text: String, likely: DictationLanguage = likelyHere) -> DictationLanguage {
        if let script = LanguageGuess.byScript(text, likely: likely) { return script }
        let (french, english) = evidence(text)
        if let other = LanguageGuess.latin(text, french: french, english: english, likely: likely) { return other }
        return english > french ? .english : .french
    }

    public static let likelyHere = DictationLanguage.onThisMac.first ?? .french

    /// Mots outils français et anglais du texte.
    private static func evidence(_ text: String) -> (french: Int, english: Int) {
        var french = 0
        var english = 0
        for token in words(text.lowercased()) {
            // Une élision (« j' », « qu' ») a toujours une apostrophe : sans elle, inutile de chercher.
            let elided = token.utf8.contains(UInt8(ascii: "'")) && frenchElisions.contains(where: { token.hasPrefix($0) })
            if frenchWords.contains(token) || elided { french += 1 }
            if englishWords.contains(token) { english += 1 }
        }
        return (french, english)
    }

    /// Mots d'un texte en minuscules : lettres et apostrophes, « ’ » écrite « ' ». Un texte latin (chaque caractère
    /// d'un seul scalaire) se découpe scalaire par scalaire, plus vite, avec le même résultat.
    static func words(_ lower: String) -> [String] {
        guard lower.unicodeScalars.allSatisfy(\.formsCharacterAlone) else {
            return lower.split { !($0.isLetter || $0 == "'" || $0 == "’") }.map { word in
                word.contains("’") ? word.replacingOccurrences(of: "’", with: "'") : String(word)
            }
        }
        let scalars = lower.unicodeScalars
        var result: [String] = []
        func append(_ range: Range<String.UnicodeScalarView.Index>) {
            let word = scalars[range]
            result.append(word.contains("\u{2019}") ? String(String.UnicodeScalarView(word.map { $0 == "\u{2019}" ? "'" : $0 }))
                                                    : String(word))
        }
        var start: String.UnicodeScalarView.Index?
        var index = scalars.startIndex
        while index < scalars.endIndex {
            let scalar = scalars[index]
            let inWord = switch scalar.value {
            case 0x61...0x7A, 0x41...0x5A, 0x27, 0x2019: true
            case 0..<0x80: false
            default: scalar.properties.isAlphabetic
            }
            if inWord {
                if start == nil { start = index }
            } else if let begin = start {
                append(begin..<index)
                start = nil
            }
            index = scalars.index(after: index)
        }
        if let begin = start { append(begin..<scalars.endIndex) }
        return result
    }

    private static let frenchWords: Set<String> = [
        "le", "la", "les", "des", "du", "une", "est", "et", "je", "tu", "il", "elle", "nous", "vous", "ils",
        "elles", "que", "qui", "pas", "pour", "dans", "sur", "avec", "mais", "ce", "cette", "mon", "ton",
        "son", "ça", "oui", "non", "très", "plus", "aussi", "comme", "faut", "fait", "va", "suis", "sont",
        "ai", "avons", "être", "avoir", "alors", "donc", "parce", "quoi", "où", "leur", "chez", "sans",
    ]
    private static let frenchElisions = ["j'", "c'", "l'", "d'", "qu'", "n'", "s'", "m'", "t'"]
    private static let englishWords: Set<String> = [
        "the", "and", "is", "are", "to", "of", "that", "it", "for", "you", "with", "this", "i", "we",
        "they", "be", "was", "were", "have", "has", "not", "but", "or", "my", "your", "what", "can",
        "will", "just", "so", "do", "don't", "it's", "i'm", "there", "their", "would", "should", "about",
        "from", "at", "he", "she", "if", "because", "where", "which", "our", "been", "into",
    ]
}

extension Unicode.Scalar {
    /// Scalaire qui forme toujours un caractère à lui seul, sans se combiner avec ses voisins : latin, ponctuation
    /// générale, symboles monétaires. Un texte qui n'a que de tels scalaires se découpe scalaire par scalaire, plusieurs
    /// fois plus vite qu'en caractères, avec le même résultat.
    var formsCharacterAlone: Bool {
        switch value {
        case 0..<0x300, 0x1E00...0x1EFF, 0x20A0...0x20CF: return true
        // Ponctuation générale, sauf les liants qui joignent deux caractères (ZWNJ, ZWJ).
        case 0x2000...0x206F: return value != 0x200C && value != 0x200D
        default: return false
        }
    }
}
