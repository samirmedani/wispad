import Foundation

/// Mots du dictionnaire personnel, écrits comme la personne les écrit : « git hub » → « GitHub », « versel » → « Vercel ».
/// Aucun modèle n'est là pour en juger : un mot courant du français ou de l'anglais ne change jamais, et un nom connu seulement
/// s'il se prononce exactement pareil (« Sara » → « Sarah », mais « Marina » n'est pas « Marine »).
struct PersonalTerms {
    static func apply(_ text: String, dictionary: [String], english: Bool) -> String {
        apply(text, glossary: Glossary(dictionary), english: english)
    }

    static func apply(_ text: String, glossary: Glossary, english: Bool) -> String {
        guard text.contains(where: \.isLetter) else { return text }
        var pass = PersonalTerms(text, glossary: glossary, english: english)
        return pass.run()
    }

    /// Dictionnaire prêt à comparer : la prononciation de ses termes ne se calcule qu'une fois par dictée.
    struct Glossary {
        fileprivate let terms: [Term]
        fileprivate let byLetters: [String: String]

        init(_ dictionary: [String]) {
            terms = dictionary.compactMap(Term.init)
            // Le dictionnaire passe avant le vocabulaire technique, et le premier terme écrit avant ses variantes.
            byLetters = Dictionary((terms + PersonalTerms.products).map { ($0.letters, $0.written) }, uniquingKeysWith: { first, _ in first })
        }
    }

    private struct Word {
        let range: NSRange
        let text: String
        let letters: String
        /// Premier mot d'une phrase : sa majuscule ne dit rien.
        let isOpening: Bool
        let isLight: Bool
        var isCapitalized: Bool { text.contains(where: \.isUppercase) }
    }

    fileprivate struct Term {
        let written: String
        let letters: String
        let digits: String
        let sound: [Character]
        let compound: CompoundName?

        init?(_ raw: String) {
            written = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            letters = CorrectionLearner.key(written)
            guard letters.count >= 2, letters.contains(where: \.isLetter), written.count <= 50 else { return nil }
            digits = letters.filter(\.isNumber)
            sound = Array(PhoneticKey.key(written.split(whereSeparator: \.isWhitespace).map(String.init)))
            compound = CompoundName(written)
        }
    }

    private struct Match {
        let words: Range<Int>
        let term: String
        /// Écart à l'oreille ; -1 pour les mêmes lettres.
        let distance: Int
    }

    private let source: NSString
    private let words: [Word]
    private let glossary: Glossary
    private let english: Bool
    private let lexicon = WordLexicon()
    private var kinds: [String: WordLexicon.Kind] = [:]
    /// Un mot sert à quatre fenêtres au plus : sa prononciation ne se calcule qu'une fois.
    private var sounds: [String: String] = [:]

    private init(_ text: String, glossary: Glossary, english: Bool) {
        source = text as NSString
        self.glossary = glossary
        self.english = english
        words = Self.words(in: source)
    }

    private mutating func run() -> String {
        let known = Set(glossary.terms.map(\.written))
        var matches: [Match] = []
        var settled = IndexSet()
        for start in words.indices {
            for end in start..<min(start + 4, words.count) {
                if end > start, !isJoined(end) { break }
                let window = start..<(end + 1)
                if known.contains(written(window)) { settled.insert(integersIn: window); continue }
                guard isFree(window), let match = match(window) else { continue }
                matches.append(match)
            }
        }
        let output = NSMutableString(string: source)
        var kept: [Match] = []
        for match in matches.sorted(by: { ($0.distance, $1.words.count * $0.distance.signum(), $0.words.lowerBound) < ($1.distance, $0.words.count * $1.distance.signum(), $1.words.lowerBound) })
        where !settled.intersects(integersIn: match.words) {
            settled.insert(integersIn: match.words)
            kept.append(match)
        }
        for match in kept.sorted(by: { $0.words.lowerBound > $1.words.lowerBound }) { output.replaceCharacters(in: range(match.words), with: match.term) }
        return output as String
    }

    // MARK: Correspondance

    private mutating func match(_ window: Range<Int>) -> Match? {
        let words = words[window]
        let letters = words.map(\.letters).joined()
        if let term = glossary.byLetters[letters] {
            // « I phone him » : en anglais, « I » est d'abord le pronom.
            if english, words.count > 1, words.first!.text == "I", TechVocabulary.joined.contains(term) { return nil }
            // « tuile » du dictionnaire garde sa majuscule de début de phrase.
            if term == written(window) || words.first!.isOpening && term.capitalizedStart == written(window) { return nil }
            return isNamed(window) || words.contains(where: { kind($0, english) != .common }) ? Match(words: window, term: term, distance: -1) : nil
        }
        guard !words.contains(where: { $0.isLight || $0.letters.count < 2 }) else { return nil }
        let sound = words.flatMap { self.sound($0.text) }, digits = letters.filter(\.isNumber)
        guard sound.count >= 4 else { return nil }
        var best: (term: Term, distance: Int)?, isTied = false
        for term in glossary.terms where term.digits == digits && abs(term.sound.count - sound.count) <= Self.tolerance(max(term.sound.count, sound.count)) {
            let limit = min(best?.distance ?? .max, Self.tolerance(max(term.sound.count, sound.count)))
            guard let distance = Self.distance(term.sound, sound, limit: limit) else { continue }
            isTied = distance == best?.distance
            best = (term, distance)
        }
        guard let best, !isTied, isMisheard(window, exactly: best.distance == 0),
              best.term.compound?.isAnother(letters, inContext: false, lexicon: lexicon) != true else { return nil }
        return Match(words: window, term: best.term.written, distance: best.distance)
    }

    /// Ces mots peuvent-ils en cacher un autre ? Un mot inconnu des deux langues, oui ; un nom connu ou un mot courant écrit
    /// comme un nom (« avec Super Base »), s'il se prononce pareil.
    private mutating func isMisheard(_ window: Range<Int>, exactly: Bool) -> Bool {
        let kinds = words[window].map { word -> WordLexicon.Kind in
            let both = [kind(word, true), kind(word, false)]
            return both.contains(.common) ? .common : both.contains(.name) ? .name : .unknown
        }
        if kinds.contains(.unknown) { return true }
        return (exactly || window.count > 1 && !kinds.contains(.name)) && (kinds.contains(.name) || isNamed(window))
    }

    /// Écrit comme un nom propre : des majuscules, ailleurs qu'au seul début de la phrase.
    private func isNamed(_ window: Range<Int>) -> Bool {
        let words = words[window]
        return words.allSatisfy(\.isCapitalized) && words.contains { !$0.isOpening || $0.text.dropFirst().contains(where: \.isUppercase) }
    }

    private mutating func sound(_ word: String) -> String {
        if let known = sounds[word] { return known }
        let sound = PhoneticKey.key([word])
        sounds[word] = sound
        return sound
    }

    private mutating func kind(_ word: Word, _ english: Bool) -> WordLexicon.Kind {
        if word.letters.allSatisfy(\.isNumber) { return .common }
        let key = (english ? "en " : "fr ") + word.text.lowercased()
        if let known = kinds[key] { return known }
        let kind = lexicon.kind(of: word.text, english: english)
        kinds[key] = kind
        return kind
    }

    private static func tolerance(_ length: Int) -> Int { length < 8 ? length / 5 : length / 4 }

    /// Distance d'édition, nil au-delà de la limite.
    private static func distance(_ a: [Character], _ b: [Character], limit: Int) -> Int? {
        if a == b { return 0 }
        guard limit > 0 else { return nil }
        var previous = Array(0...b.count)
        for i in a.indices {
            var current = [i + 1]
            for j in b.indices { current.append(min(previous[j + 1] + 1, current[j] + 1, previous[j] + (a[i] == b[j] ? 0 : 1))) }
            guard current.contains(where: { $0 <= limit }) else { return nil }
            previous = current
        }
        return previous[b.count] <= limit ? previous[b.count] : nil
    }

    // MARK: Mots du texte

    private func range(_ window: Range<Int>) -> NSRange { NSUnionRange(words[window.lowerBound].range, words[window.upperBound - 1].range) }
    private func written(_ window: Range<Int>) -> String { source.substring(with: range(window)) }

    /// Le mot suit celui d'avant : une espace, un tiret, un point ou une barre les séparent (« next js », « ci/cd »).
    private func isJoined(_ index: Int) -> Bool {
        let start = NSMaxRange(words[index - 1].range)
        return words[index].range.location - start == 1 && " \u{00A0}\u{202F}-‑./".contains(source.substring(with: NSRange(location: start, length: 1)))
    }

    /// Hors d'une adresse, d'un chemin, d'un nom de fichier ou de code.
    private func isFree(_ window: Range<Int>) -> Bool {
        let range = range(window)
        let before = source.substring(with: NSRange(location: max(0, range.location - 2), length: min(2, range.location)))
        let after = source.substring(with: NSRange(location: NSMaxRange(range), length: min(2, source.length - NSMaxRange(range))))
        if let last = before.last, "@/\\_#~$=&`".contains(last) || ".:-".contains(last) && before.count == 2 && before.first?.isWhitespace == false { return false }
        guard let first = after.first else { return true }
        return !"@/\\_=&`".contains(first) && !(".:-".contains(first) && after.count == 2 && (after.last?.isLetter == true || after.last?.isNumber == true))
    }

    private static func words(in source: NSString) -> [Word] {
        var end = 0
        return pattern.matches(in: source as String, range: NSRange(location: 0, length: source.length)).map { match in
            let gap = source.substring(with: NSRange(location: end, length: match.range.location - end))
            let isOpening = end == 0 || gap.contains { ".?!…:\n".contains($0) } && gap.count > 1
            end = NSMaxRange(match.range)
            let text = source.substring(with: match.range), letters = CorrectionLearner.key(text)
            return Word(range: match.range, text: text, letters: letters, isOpening: isOpening,
                        isLight: MeaningGuard.light.contains(letters) || SpokenText.determiners.contains(letters))
        }
    }

    private static let pattern = try! NSRegularExpression(pattern: #"[\p{L}\p{M}\p{N}]+"#)
    /// Produits dont la casse est la marque. « REST » n'y est pas : « le rest » serait plutôt un mot mal écrit.
    private static let products = (TechVocabulary.products.filter { $0 != "REST" } + TechVocabulary.joined).compactMap(Term.init)
}
