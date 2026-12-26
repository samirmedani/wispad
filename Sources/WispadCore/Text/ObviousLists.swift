import Foundation

/// Listes que la phrase annonce d'elle-même : numéros à la suite sur une ligne, « un, … deux, … trois, … », ou au moins trois
/// éléments courts de même forme après « : ». Le reste demande de comprendre le texte et reste une phrase.
enum ObviousLists {
    static func format(_ text: String, english: Bool) -> String {
        guard !text.contains(where: \.isNewline) else { return text }
        return numbered(text, english: english) ?? announced(text, english: english) ?? text
    }

    // MARK: Numéros

    /// « 1. Vérifier les freins. 2. Gonfler les pneus. » ; « Un, vérifier les freins, deux, gonfler les pneus, trois… »
    private static func numbered(_ text: String, english: Bool) -> String? {
        let source = text as NSString
        for (pattern, minimum) in [(digits, 2), (english ? englishWords : frenchWords, 3)] + (english ? [(englishOrdinals, 3)] : []) {
            let found = pattern.matches(in: text, range: NSRange(location: 0, length: source.length))
            var marks: [NSRange] = []
            for match in found where value(source.substring(with: match.range(at: 1))) == marks.count + 1 { marks.append(match.range) }
            guard marks.count >= minimum else { continue }
            var items = marks.enumerated().map { index, mark in
                let start = NSMaxRange(mark), end = index + 1 < marks.count ? marks[index + 1].location : source.length
                return source.substring(with: NSRange(location: start, length: end - start)).trimmingCharacters(in: .whitespaces)
            }
            var ending = ""
            // Une phrase par élément : ce qui suit celle du dernier n'est plus la liste.
            if items.dropLast().allSatisfy({ sentences(in: $0) <= 1 }), let end = firstSentenceEnd(in: items[items.count - 1]) {
                ending = String(items[items.count - 1][end...]).trimmingCharacters(in: .whitespaces)
                items[items.count - 1] = String(items[items.count - 1][..<end])
            }
            items = items.map(clean)
            guard items.allSatisfy({ $0.filter(\.isLetter).count >= 3 }) else { continue }
            return assemble(introduction: source.substring(to: marks[0].location), items: items.enumerated().map { "\($0.offset + 1). \($0.element)" }, ending: ending)
        }
        return nil
    }

    // MARK: Énumération annoncée

    /// « Pour samedi, il me faut : des tomates, du pain et du lait. »
    private static func announced(_ text: String, english: Bool) -> String? {
        guard let colon = text.range(of: #"(?<=[\p{L}\p{N}])[ \u00A0\u202F]?:[ \u00A0]+"#, options: .regularExpression) else { return nil }
        let introduction = text[..<colon.upperBound], rest = String(text[colon.upperBound...])
        // « Objet : budget, planning et recrutement » n'annonce pas de liste.
        guard introduction.split(whereSeparator: { ".?!…".contains($0) }).last?.split(separator: " ").count ?? 0 >= 4 else { return nil }
        let end = firstSentenceEnd(in: rest) ?? rest.endIndex
        let enumeration = String(rest[..<end]), ending = String(rest[end...]).trimmingCharacters(in: .whitespaces)
        guard !enumeration.contains(where: { "?!;:()«»\"“”".contains($0) }) else { return nil }
        // « le pain et le lait » : la liaison finale sépare les deux derniers éléments. « Ou » se garde : il dit un choix.
        let joint = english ? "and " : "et "
        var items = enumeration.components(separatedBy: ", ")
        if let last = items.last, last.hasPrefix(joint) {
            items[items.count - 1] = String(last.dropFirst(joint.count))
        } else if let last = items.last, let and = last.range(of: " " + joint) {
            items[items.count - 1] = String(last[..<and.lowerBound])
            items.append(String(last[and.upperBound...]))
        } else { return nil }
        guard items.count >= 3, items.allSatisfy({ (1...6).contains($0.split(separator: " ").count) }) else { return nil }
        let shapes = Set(items.map { shape($0, english: english) })
        guard shapes.count == 1, let shape = shapes.first, shape != .clause, !WordLexicon.hasVerb(items[items.count - 1], english: english) else { return nil }
        // « Son avis : long, lent et triste » et « J'ai vu tout le monde : Paul, Julie et Karim » racontent : des mots nus et des noms
        // ne font une liste que si la phrase en annonce une. « Le match a été dur : une blessure, un carton et un penalty » aussi.
        guard shape == .action || shape == .determined && String(introduction).range(of: #"(?i)\b(?:a|ont|avait|avaient) été\b|\b(?:était|étaient|was|were|has been|have been)\b"#, options: .regularExpression) == nil || String(introduction).range(of: #"(?i)\b(?:voici|liste|suivante?s|here|following|list)\b"#, options: .regularExpression) != nil
                || SpokenForm(String(introduction), english: english).tokens.contains(where: { $0.isNumber && $0.digits == "\(items.count)" }) else { return nil }
        return assemble(introduction: String(introduction), items: items.map { "- " + clean($0) }, ending: ending)
    }

    private enum Shape { case determined, action, name, bare, clause }

    /// Forme d'un élément, d'après ses mots : « du pain », « laver la voiture », « Paul » ; « je pars » est une phrase.
    private static func shape(_ item: String, english: Bool) -> Shape {
        let words = item.split { !($0.isLetter || $0.isNumber) }.map { CorrectionLearner.key(String($0)) }
        guard let first = words.first, let start = item.first else { return .clause }
        if words.contains(where: { FidelityGuard.subjectPronouns.contains($0) || clauseWords.contains($0) }) { return .clause }
        if SpokenText.determiners.contains(first) || english && first == "a" || first.allSatisfy(\.isNumber) || first == "d" || SpokenForm(first, english: english).tokens.first?.isNumber == true { return .determined }
        if !english, first.count >= 4, ["er", "ir", "re"].contains(String(first.suffix(2))) { return .action }
        return start.isUppercase ? .name : .bare
    }

    private static let clauseWords: Set<String> = ["est", "sont", "ont", "sera", "etait", "qui", "que", "is", "are", "was", "has", "have", "who", "that"]

    // MARK: Assemblage

    private static func assemble(introduction: String, items: [String], ending: String) -> String {
        let head = introduction.trimmingCharacters(in: .whitespaces)
        return (head.isEmpty ? "" : head + "\n") + items.joined(separator: "\n") + (ending.isEmpty ? "" : "\n\n" + ending.capitalizedStart)
    }

    /// Élément sans sa ponctuation finale, sa première lettre en majuscule.
    private static func clean(_ item: String) -> String {
        var text = item.trimmingCharacters(in: .whitespaces)
        while let last = text.last, ".,;".contains(last), !text.hasSuffix(".."), !text.lowercased().hasSuffix("etc.") { text.removeLast() }
        for joint in [", et", " et", ", puis", ", and", " and"] where text.hasSuffix(joint) { text.removeLast(joint.count) }
        return text.trimmingCharacters(in: .whitespaces).capitalizedStart
    }

    static func sentences(in text: String) -> Int {
        var count = 0, rest = text
        while let end = firstSentenceEnd(in: rest) {
            count += 1
            rest = String(rest[end...])
        }
        return rest.contains(where: \.isLetter) ? count + 1 : count
    }

    /// Fin de la première phrase, ponctuation comprise ; nil si le texte n'en a qu'une, sans suite.
    static func firstSentenceEnd(in text: String) -> String.Index? {
        text.range(of: #"(?<!\betc)(?<=[\p{L}\p{N})»%€])[ \u00A0\u202F]?[.?!…]+(?=\s)"#, options: .regularExpression)?.upperBound
    }

    private static func value(_ word: String) -> Int? { Int(word) ?? ordinals[word.lowercased()] }
    private static let ordinals: [String: Int] = {
        let french = ["un", "deux", "trois", "quatre", "cinq", "six", "sept", "huit", "neuf", "dix"]
        let english = ["one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten"]
        let order = ["first", "second", "third", "fourth", "fifth", "sixth", "seventh", "eighth", "ninth", "tenth"]
        return Dictionary((french + english + order).enumerated().map { ($0.element, $0.offset % 10 + 1) }, uniquingKeysWith: { first, _ in first })
    }()
    private static let digits = try! NSRegularExpression(pattern: #"(?:(?<=^)|(?<=[.:;,!?] ))([0-9]{1,2})[.)][ \u00A0]+(?=[\p{L}«])"#)
    private static func spelled(_ words: String) -> NSRegularExpression {
        try! NSRegularExpression(pattern: #"(?:(?<=^)|(?<=[.:;,!?…] )|(?<=[,.] et )|(?<=[,.] and ))("# + words + #")[ \u00A0]?[,:][ \u00A0]+(?=\p{L})"#, options: .caseInsensitive)
    }
    private static let frenchWords = spelled("un|deux|trois|quatre|cinq|six|sept|huit|neuf|dix")
    private static let englishWords = spelled("one|two|three|four|five|six|seven|eight|nine|ten")
    private static let englishOrdinals = spelled("first|second|third|fourth|fifth|sixth|seventh|eighth|ninth|tenth")
}
