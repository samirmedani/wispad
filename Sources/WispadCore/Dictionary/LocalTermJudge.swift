import Foundation

/// Tri des mots corrigés à la main quand aucun service de relecture ne peut le faire : la voix reste sur ce Mac, il n'y a pas de
/// clé, ou le service ne répond pas. Les langues du système disent si un mot est courant ; sa graphie, sa place dans la phrase et
/// ce qui avait été entendu disent le reste. Dans le doute, non : un mot inutile au dictionnaire gêne les dictées suivantes.
struct LocalTermJudge {
    static let judge = DictionaryJudge(kind: .thisMac, provider: "Wispad", model: "local")

    static func kept(_ candidates: [CorrectionLearner.Candidate], dictated: String) -> [String] {
        let judge = LocalTermJudge(dictated: dictated)
        return candidates.filter(judge.keeps).map(\.corrected)
    }

    private let dictated: String
    private let lexicon = WordLexicon()
    private let language: DictationLanguage

    private init(dictated: String) {
        self.dictated = dictated
        language = TranscriptLanguage.guess(dictated)
    }

    private func keeps(_ candidate: CorrectionLearner.Candidate) -> Bool {
        let term = candidate.corrected
        let words = Self.words(term), heard = Self.words(candidate.heard)
        guard !words.isEmpty, !heard.isEmpty else { return false }
        if Self.vocabulary.contains(term) { return true }
        let letters = CorrectionLearner.key(term), heardLetters = CorrectionLearner.key(candidate.heard)
        /// D'autres lettres que celles entendues, et pas seulement une majuscule de plus.
        let isRespelled = letters != heardLetters
        let kinds = words.map(kind)
        // « OpenRouter », « GPT-5 » ; un sigle, sauf un mot courant crié (« IMPORTANT ») qui n'avait pas été épelé.
        if words.contains(where: Self.isMarked) { return true }
        if words.contains(where: Self.isShouted) { return !kinds.contains(.common) || PhoneticKey.spells(words, heard) }

        let opens = opensSentence(candidate.heard)
        let capitalized = words.indices.filter { words[$0].first?.isUppercase == true }
        guard !capitalized.isEmpty else {
            // En minuscules, seul un mot inconnu des deux langues : du jargon, si ce n'est pas une faute de frappe.
            return isRespelled && kinds.contains(.unknown) && !isTypo(letters, of: heard)
        }
        if words.count > 1 {
            // « Final Cut », « Jean Dupont » : plusieurs mots en majuscules font un nom, plus sûrement s'il avait été mal entendu.
            let isNamed = capitalized.contains { kinds[$0] != .common }
            return isNamed ? isRespelled || !opens : isRespelled && !opens && capitalized.count == words.count
        }
        switch kinds[0] {
        case .common:
            return Self.brands.contains(term) && (isRespelled || !opens)
        case .name:
            // « Mathieu » → « Matthieu » : la voix écrit la forme la plus courante. « paris » → « Paris » n'apprend rien.
            return isRespelled && heard.contains { kind($0) != .common || $0.first?.isUppercase == true && !opens }
        case .unknown:
            return isRespelled ? !(opens && isTypo(letters, of: heard)) : !opens
        }
    }

    /// Un mot courant à deux lettres près : la personne s'est trompée de touche en corrigeant.
    private func isTypo(_ letters: String, of heard: [String]) -> Bool {
        heard.count == 1 && kind(heard[0]) == .common && CorrectionLearner.levenshtein(CorrectionLearner.key(heard[0]), letters) <= 2
    }

    /// Connu du français ou de l'anglais : une dictée mêle souvent les deux.
    private func kind(_ word: String) -> WordLexicon.Kind {
        // En allemand, « Brötchen » a sa majuscule et reste un mot de tous les jours.
        if !language.hasGrammar, lexicon.kind(of: word, language: language) == .common { return .common }
        let both = [lexicon.kind(of: word, english: false), lexicon.kind(of: word, english: true)]
        return both.contains(.common) ? .common : both.contains(.name) ? .name : .unknown
    }

    /// Le mot entendu ouvrait une phrase : sa majuscule ne dit rien.
    private func opensSentence(_ heard: String) -> Bool {
        guard let range = dictated.range(of: heard, options: [.caseInsensitive, .diacriticInsensitive]) else { return false }
        let before = dictated[..<range.lowerBound].last { !$0.isWhitespace && !"«\"“‘([-–—•".contains($0) }
        return before.map { ".!?…:\n".contains($0) } ?? true
    }

    private static func words(_ text: String) -> [String] {
        text.split(whereSeparator: \.isWhitespace).map { String(DictionaryInsights.droppingElision(CorrectionLearner.strip(String($0)))) }
            .filter { $0.contains(where: \.isLetter) || $0.contains(where: \.isNumber) }
    }

    /// Une majuscule à l'intérieur ou des chiffres mêlés aux lettres : personne n'écrit un mot courant ainsi.
    private static func isMarked(_ word: String) -> Bool {
        let letters = word.filter(\.isLetter)
        if !letters.isEmpty, word.contains(where: \.isNumber) { return true }
        return letters.dropFirst().contains(where: \.isUppercase) && letters.contains(where: \.isLowercase)
    }

    private static func isShouted(_ word: String) -> Bool {
        let letters = word.filter(\.isLetter)
        return letters.count >= 2 && letters.allSatisfy(\.isUppercase)
    }

    private static let vocabulary = Set(TechVocabulary.correction + TechVocabulary.development)
    private static let brands = Set(TechVocabulary.brands)
}
