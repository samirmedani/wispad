import Foundation
import NaturalLanguage
import os

/// Langue d'un texte parmi celles que Wispad connaît, sans rien envoyer : l'écriture, puis la reconnaissance d'Apple.
enum LanguageGuess {
    /// Langue que l'écriture suffit à dire ; nil pour l'alphabet latin. Des mots latins au milieu (« 这个 PR ») ne changent rien :
    /// un signe vaut déjà presque un mot.
    static func byScript(_ text: String, likely: DictationLanguage) -> DictationLanguage? {
        // Tout l'alphabet latin et sa ponctuation tiennent avant le grec : rien d'autre à regarder.
        guard text.unicodeScalars.contains(where: { $0.value >= 0x370 && !$0.formsCharacterAlone }) else { return nil }
        var kana = 0, han = 0, hangul = 0, greek = 0, arabic = 0, latinWords = 0, inLatin = false
        for scalar in text.unicodeScalars {
            var isLatin = false
            switch scalar.value {
            case 0x41...0x5A, 0x61...0x7A, 0xC0...0x24F, 0x1E00...0x1EFF: isLatin = true
            case 0x370...0x3FF, 0x1F00...0x1FFF: greek += 1
            case 0x600...0x6FF, 0x750...0x77F, 0xFB50...0xFDFF, 0xFE70...0xFEFC: arabic += 1
            case 0x1100...0x11FF, 0x3130...0x318F, 0xAC00...0xD7A3: hangul += 1
            default:
                if scalar.isKana { kana += 1 } else if scalar.isUnspacedScript { han += 1 }
            }
            if isLatin, !inLatin { latinWords += 1 }
            inLatin = isLatin
        }
        let scripts: [(count: Int, language: DictationLanguage)] = [
            // Le japonais mêle les kana aux sinogrammes ; sans kana, deux ou trois mots restent japonais pour qui l'est.
            (kana + han, kana > 0 && kana * 10 >= han || likely == .japanese && han <= shortHan ? .japanese : .chinese),
            (hangul, .korean), (greek, .greek), (arabic, .arabic),
        ]
        guard let main = scripts.max(by: { $0.count < $1.count }), main.count > latinWords else { return nil }
        return main.language
    }

    private static let shortHan = 5

    /// Une autre langue latine que le français et l'anglais ; nil : c'est l'une des deux, à départager d'après leurs mots outils.
    /// Un terme anglais au milieu d'une phrase française trompe la reconnaissance d'Apple : elle doit être sûre d'elle, et
    /// d'autant plus que le texte est court ou qu'il porte des mots outils français ou anglais.
    static func latin(_ text: String, french: Int, english: Int, likely: DictationLanguage) -> DictationLanguage? {
        let words = text.split { !($0.isLetter || $0 == "'" || $0 == "’") }.count
        guard words > 0 else { return likely.hasGrammar || likely == .auto ? nil : likely }
        let known = max(french, english)
        let isLikelyElsewhere = !likely.hasGrammar && likely != .auto
        guard isLikelyElsewhere || words >= shortText else { return nil }
        let (best, share) = recognized(text)
        guard let best, !best.hasGrammar else {
            // Trop court pour être sûr : la langue de la personne, si rien n'y est français ni anglais.
            return isLikelyElsewhere && known == 0 && share < sureShare ? likely : nil
        }
        if isLikelyElsewhere, known == 0, share < sureShare { return likely }
        let needed = best == likely ? likelyShare : words <= briefText || known * 3 >= words ? sureShare : otherShare
        return share >= needed ? best : nil
    }

    /// En dessous, un texte garde la langue de la personne.
    private static let shortText = 3
    /// Quelques mots : la reconnaissance se trompe souvent.
    private static let briefText = 5
    private static let likelyShare = 0.5, otherShare = 0.8, sureShare = 0.95

    private static let candidates: [DictationLanguage] = [
        .french, .english, .german, .spanish, .italian, .portuguese, .dutch, .polish, .vietnamese,
    ]
    /// Dernier texte lu : une même dictée demande sa langue plusieurs fois de suite.
    private static let last = OSAllocatedUnfairLock<(text: String, best: DictationLanguage?, share: Double)?>(initialState: nil)

    static func recognized(_ text: String) -> (language: DictationLanguage?, share: Double) {
        if let known = last.withLock({ $0 }), known.text == text { return (known.best, known.share) }
        let recognizer = NLLanguageRecognizer()
        recognizer.languageConstraints = candidates.map { NLLanguage($0.rawValue) }
        // Une longue dictée se reconnaît à son début.
        recognizer.processString(String(text.prefix(1_000)))
        let best = recognizer.languageHypotheses(withMaximum: 1).first
        let language = best.flatMap { DictationLanguage(rawValue: $0.key.rawValue) }
        last.withLock { $0 = (text, language, best?.value ?? 0) }
        return (language, best?.value ?? 0)
    }
}
