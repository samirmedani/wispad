import Foundation

/// Une dictée vue par ses jetons (`SpokenForm`) et par ce qui les sépare : une finition locale retouche à la place exacte du
/// mot et laisse le reste tel quel.
struct SpokenText {
    let source: NSString
    let tokens: [SpokenForm.Token]

    init(_ text: String, english: Bool) {
        source = text as NSString
        tokens = SpokenForm(text, english: english).tokens
    }

    var count: Int { tokens.count }

    func key(_ index: Int) -> String { tokens.indices.contains(index) ? tokens[index].key : "" }
    func text(_ index: Int) -> String { source.substring(with: tokens[index].range) }
    func start(_ index: Int) -> Int { index < tokens.count ? tokens[index].range.location : source.length }
    func end(_ index: Int) -> Int { index >= 0 ? NSMaxRange(tokens[index].range) : 0 }

    /// Ce qui sépare le jeton de celui d'avant ; du début du texte pour le premier, jusqu'à la fin du texte après le dernier.
    func gap(_ index: Int) -> String { substring(end(index - 1), start(index)) }

    /// Le jeton suit celui d'avant dans la même coulée : seules une espace, une apostrophe ou un trait d'union les séparent.
    func follows(_ index: Int) -> Bool {
        index > 0 && index < tokens.count && gap(index).allSatisfy { Self.links.contains($0) }
    }

    func substring(_ start: Int, _ end: Int) -> String {
        source.substring(with: NSRange(location: start, length: max(0, end - start)))
    }

    /// « deux virgule cinq » : le signe est dans un nombre. « Un » n'en est un que devant une unité ou en fin de groupe (« trois
    /// virgule un pour cent ») ; ailleurs, il ouvre la suite (« j'en ai deux virgule un rouge et un bleu »).
    func isDecimal(at sign: Int, english: Bool) -> Bool {
        guard follows(sign), follows(sign + 1), sign + 1 < count else { return false }
        let left = tokens[sign - 1], right = tokens[sign + 1]
        guard left.isNumber || left.key == "1", right.isNumber || right.key == "1" else { return false }
        if left.isNumber && right.isNumber || english { return true }
        let after = follows(sign + 2) ? key(sign + 2) : ""
        return after.isEmpty || MeaningGuard.units.contains(after) || ["a", "et", "pour", "million", "milliard"].contains(after)
    }

    private static let links: Set<Character> = [" ", "\u{00A0}", "\u{202F}", "'", "’", "-", "‑"]
    /// Un, le, mon… : le mot qui suit est un nom.
    static let determiners: Set<String> = Set("""
        1 un une le la les ce cet cette ces de du des au aux mon ma mes ton ta tes son sa ses notre nos votre vos leur leurs quel quelle quels quelles \
        chaque aucun aucune plusieurs quelques the an this that these those each every another any no my your his her its our their some
        """.split(whereSeparator: \.isWhitespace).map(String.init))
}

extension String {
    /// Première lettre en majuscule ; « iOS » ou « eBay » gardent leur casse.
    var capitalizedStart: String {
        guard let first, first.isLowercase, !prefix(while: \.isLetter).dropFirst().contains(where: \.isUppercase) else { return self }
        return first.uppercased() + dropFirst()
    }
}
