import Foundation

/// Bruits d'hésitation retirés avec la virgule qui les entourait : « je pense que, euh, on part » → « je pense qu'on part ».
/// Seulement des sons qui ne sont pas des mots : « ben », « bon », « enfin » ou « du coup » restent, la personne les a dits.
enum Hesitations {
    static func remove(_ text: String, english: Bool) -> String {
        let cleaned = WrittenGrammar.transformingUnprotected(text) { removed(from: $0, english: english) }
        return cleaned.contains(where: \.isLetter) ? cleaned : text
    }

    private static func removed(from text: String, english: Bool) -> String {
        let source = text as NSString
        let result = NSMutableString(string: text)
        for match in (english ? englishPattern : frenchPattern).matches(in: text, range: NSRange(location: 0, length: source.length)).reversed() {
            let before = source.substring(to: match.range.location), after = source.substring(from: NSMaxRange(match.range))
            let found = source.substring(with: match.range)
            let previous = before.last { $0.isNewline || !$0.isWhitespace }
            let isOpening = previous.map { $0.isNewline || ".?!…:".contains($0) } ?? true
            var joint: String
            if isOpening {
                joint = previous.map(\.isNewline) ?? true ? "" : " "
            } else if after.isEmpty || after.first.map({ ",.…\n".contains($0) }) == true {
                joint = ""
            } else if after.first.map({ "?!;:".contains($0) }) == true {
                joint = found.last?.isWhitespace == true ? " " : ""
            } else {
                // Une virgule d'avant sépare encore deux groupes, sauf quand le premier attend sa suite (« on va, euh, partir »).
                joint = found.first { !$0.isWhitespace } == "," && !expectsMore(before, next: after) ? ", " : " "
            }
            // « six personnes, euh non pour huit » : l'hésitation était la pause d'une reprise (`SpokenRepair`), des virgules la gardent.
            if !isOpening, let mark = retakes.firstMatch(in: after, options: .anchored, range: NSRange(after.startIndex..., in: after)),
               opensGroup((after as NSString).substring(from: NSMaxRange(mark.range))) {
                joint = ", "
                result.insert(",", at: NSMaxRange(match.range) + NSMaxRange(mark.range))
            }
            result.replaceCharacters(in: match.range, with: joint)
            // La phrase s'ouvre maintenant sur le mot suivant.
            if isOpening, let next = after.first, next.isLowercase, found.contains(where: \.isUppercase) || previous.map({ $0.isNewline || ".?!".contains($0) }) == true {
                result.replaceCharacters(in: NSRange(location: match.range.location + (joint as NSString).length, length: String(next).utf16.count), with: next.uppercased())
            }
        }
        return english ? stutter(result as String) : result as String
    }

    /// « i i think the the light » → « I think the light » : `WrittenGrammar` fait ce ménage en français.
    private static func stutter(_ text: String) -> String {
        let once = stutters.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: "$1")
        return lonelyI.stringByReplacingMatches(in: once, range: NSRange(once.startIndex..., in: once), withTemplate: "I")
    }

    private static let stutters = try! NSRegularExpression(
        pattern: #"(?<![\p{L}\p{N}'’\-])(i|the|a|an|to|and|we|my|they|he|she|but|of|for|with)(?:,?[ ]+\1)+(?![\p{L}\p{N}'’\-])"#, options: .caseInsensitive)
    private static let lonelyI = try! NSRegularExpression(pattern: #"(?<![\p{L}\p{N}.'’\-_/@(])i(?=[ ,'’]|$)"#)

    /// « que on » → « qu'on », « si il » → « s'il » : ce que laisse une hésitation retirée, ici ou par le moteur (« que, on »).
    /// Une virgule qui ouvre une incise reste (« que, à mon avis, on… » n'est pas touché, ni « que, elle, elle vient »).
    static func elide(_ text: String) -> String {
        let source = text as NSString
        let result = NSMutableString(string: text)
        for match in elisionPattern.matches(in: text, range: NSRange(location: 0, length: source.length)).reversed() {
            let word = source.substring(with: match.range(at: 1)), comma = source.substring(with: match.range(at: 2)).contains(",")
            let next = source.substring(with: match.range(at: 3)).lowercased()
            if comma, source.substring(from: NSMaxRange(match.range)).prefix(while: { !".?!…;:\n".contains($0) }).contains(",") { continue }
            if word.lowercased() == "si", !next.hasPrefix("il") { continue }
            result.replaceCharacters(in: NSRange(location: match.range(at: 1).location, length: match.range(at: 3).location - match.range(at: 1).location), with: word.dropLast() + "'")
        }
        return result as String
    }

    /// Le mot d'avant attend sa suite (« on va, euh, partir », « je voudrais, euh, trois baguettes ») : la virgule venait de
    /// l'hésitation. « Des pommes, euh, des poires » en garde une.
    private static func expectsMore(_ before: String, next: String) -> Bool {
        let words = before.suffix(60).split { !$0.isLetter && !$0.isNumber }.suffix(2).map { CorrectionLearner.key(String($0)) }
        guard let last = words.last else { return false }
        if SpokenText.determiners.contains(last) || unfinished.contains(last) { return true }
        return opensNoun(CorrectionLearner.key(String(next.prefix { $0.isLetter || $0.isNumber }))) && !(words.count == 2 && opensNoun(words[0]))
    }

    private static func opensNoun(_ word: String) -> Bool { SpokenText.determiners.contains(word) || SpokenForm(word).tokens.first?.isNumber == true }

    /// Ce qui suit « non » recommence un groupe : « pour huit », « mercredi », « le douze » ; « non négociable » n'est pas une reprise.
    private static func opensGroup(_ text: String) -> Bool {
        let word = text.drop(while: \.isWhitespace).prefix { $0.isLetter || $0.isNumber }
        let key = CorrectionLearner.key(String(word))
        return word.first?.isUppercase == true || opensNoun(key) || SpokenRepair.opensItem(key)
    }

    private static let retakes = try! NSRegularExpression(pattern: #"(?:non|pardon|enfin|no|sorry)(?=[ \u00A0])"#, options: .caseInsensitive)

    private static let unfinished: Set<String> = MeaningGuard.light.subtracting(["moi", "toi", "lui", "eux", "elle", "elles", "nous", "vous", "ca", "cela", "pas", "plus", "la", "y"])
        .union("est sont etait suis es ai a as ont avait va vais vas vont peut peux doit dois faut veut veux tres trop plus is are was were very should could would can will must might may to".split(separator: " ").map(String.init))

    private static func pattern(_ sounds: String) -> NSRegularExpression {
        try! NSRegularExpression(pattern: #"(?:[ \u00A0]*,)?[ \t\u00A0]*(?<![\p{L}\p{N}'’\-])(?:"# + sounds
            + #")(?![\p{L}\p{N}'’\-])(?:(?:,|\.\.\.|…)?[ \t\u00A0]*(?:"# + sounds + #")(?![\p{L}\p{N}'’\-]))*(?:,|\.\.\.|…)?[ \t\u00A0]*"#, options: .caseInsensitive)
    }
    private static let frenchPattern = pattern("e+u+h+|h+e+u+|hu+m+|h+m{2,}|m{2,}h+|u+h+|u+m+")
    private static let englishPattern = pattern("u+h+|u+m+|u+hm+|e+rm+|h+m{2,}")
    private static let elisionPattern = try! NSRegularExpression(
        pattern: #"(?<![\p{L}\p{N}'’\-])(que|jusque|lorsque|puisque|quoique|si)([ \u00A0]*,?[ \u00A0]+)(ils?|elles?|on|une?|en)(?![\p{L}\p{N}])"#, options: .caseInsensitive)
}
