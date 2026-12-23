import Foundation

/// Un mot que ce Mac entend toujours de travers avec cette voix, et celui qui était dit : « versel » → « Vercel ». Trouvé en
/// faisant lire un texte connu (`VoiceReading`), gardé seulement avec l'accord de la personne.
public struct VoiceFix: Codable, Hashable, Sendable {
    public var heard: String
    public var meant: String

    public init(heard: String, meant: String) {
        self.heard = heard
        self.meant = meant
    }

    /// Peut-on remplacer ce mot partout, sans relire la phrase ? Seulement s'il n'existe ni en français ni en anglais : « danger »
    /// entendu pour « banger » reste « danger » dans toutes les autres phrases.
    static func isSafe(heard: String, meant: String, dictionary: [String]) -> Bool {
        let words = VoiceReading.words(heard), targets = VoiceReading.words(meant)
        let heardKey = words.map(\.key).joined(), meantKey = targets.map(\.key).joined()
        guard heardKey.count >= 3, meantKey.count >= 3, heardKey != meantKey else { return false }
        // Un accord n'est pas une autre écoute : « kiffés » et « kiffé ».
        let (short, long) = heardKey.count < meantKey.count ? (heardKey, meantKey) : (meantKey, heardKey)
        if long.hasPrefix(short), ["s", "e", "es", "x", "t", "nt", "ent"].contains(long.dropFirst(short.count)) { return false }
        // Repasser sur le texte corrigé ne doit plus rien changer.
        if targets.contains(where: { target in words.contains { $0.key == target.key } }), words.count == 1 { return false }
        guard !dictionary.contains(where: { VoiceReading.words($0).map(\.key).joined() == heardKey }) else { return false }
        let lexicon = WordLexicon()
        return words.contains { word in
            word.key.count >= 3 && lexicon.kind(of: word.text, english: false) == .unknown && lexicon.kind(of: word.text, english: true) == .unknown
        }
    }

    /// Rétablit les mots de cette voix. Sans correction, rend le texte tel quel.
    public static func apply(_ fixes: [VoiceFix], to text: String) -> String {
        guard !fixes.isEmpty, !text.isEmpty else { return text }
        var text = text
        // Le plus long d'abord : « versel edge » avant « versel ».
        for fix in fixes.sorted(by: { ($0.heard.count, $1.heard) > ($1.heard.count, $0.heard) }) {
            guard let pattern = fix.pattern else { continue }
            let output = NSMutableString(string: text)
            for match in pattern.matches(in: text, range: NSRange(text.startIndex..., in: text)).reversed() {
                let said = (text as NSString).substring(with: match.range)
                output.replaceCharacters(in: match.range, with: said.first?.isUppercase == true ? fix.meant.capitalizedStart : fix.meant)
            }
            text = output as String
        }
        return text
    }

    /// Le mot entier, hors d'une adresse, d'un chemin ou d'un nom de fichier.
    private var pattern: NSRegularExpression? {
        let words = heard.split(whereSeparator: \.isWhitespace).map { NSRegularExpression.escapedPattern(for: String($0)).replacingOccurrences(of: "'", with: "['’]") }
        guard !words.isEmpty else { return nil }
        return try? NSRegularExpression(pattern: #"(?<![\p{L}\p{M}\p{N}@/\\_#~$=&`.])"# + words.joined(separator: #"[\s\x{00A0}-]"#)
                                            + #"(?![\p{L}\p{M}\p{N}@/\\_=&`]|[.:][\p{L}\p{N}])"#, options: .caseInsensitive)
    }
}
