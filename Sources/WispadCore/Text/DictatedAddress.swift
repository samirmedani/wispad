import Foundation

/// Adresse ou nom de fichier épelé à voix haute, écrit d'un seul bloc : « jean point dupont arobase exemple point com » →
/// « jean.dupont@exemple.com », « exemple point fr slash tarifs » → « exemple.fr/tarifs », « config point json » → « config.json ».
/// Il faut une fin connue (« point com », « point json ») ou au moins deux « slash » ; « un bon point » et « jour slash nuit » restent.
enum DictatedAddress {
    static func apply(_ text: String, english: Bool) -> String {
        guard text.range(of: #"(?i)\b(?:arobase|slash|point|dot|tiret|underscore)\b"#, options: .regularExpression) != nil else { return text }
        let text = numbered(text), source = text as NSString
        let result = NSMutableString(string: text)
        for match in pattern.matches(in: text, range: NSRange(location: 0, length: source.length)).reversed() {
            func group(_ index: Int) -> String { match.range(at: index).location == NSNotFound ? "" : source.substring(with: match.range(at: index)) }
            let local = join(group(1)), sign = group(2).trimmingCharacters(in: .whitespaces).lowercased(), domain = join(group(3)), path = join(group(4))
            // « Regarde at exemple dot com » n'est pas une adresse : devant « at », il faut un nom.
            if sign == "at", !local.contains(where: { ".-_".contains($0) }), WordLexicon().kind(of: local, english: english) == .common { continue }
            let first = CorrectionLearner.key(String(domain.prefix { $0.isLetter || $0.isNumber }))
            let previous = source.substring(to: match.range.location).suffix(12).split(whereSeparator: \.isWhitespace).last.map(String.init) ?? ""
            // « le point com », « un bon point com » : on en parle.
            if local.isEmpty, path.isEmpty, first != "www", [first, CorrectionLearner.key(previous)].contains(where: SpokenText.determiners.contains) || MeaningGuard.light.contains(first) { continue }
            let address = (local.isEmpty ? "" : local + "@") + domain + path
            guard source.substring(with: match.range) != address else { continue }
            // La casse d'un nom de fichier compte (« README.md »).
            let isFile = local.isEmpty && Self.files.contains(domain.split(separator: ".").last.map { $0.lowercased() } ?? "")
            result.replaceCharacters(in: match.range, with: isFile ? address : address.folding(options: .diacriticInsensitive, locale: nil).lowercased())
        }
        let paths = result as String
        for match in path.matches(in: paths, range: NSRange(location: 0, length: result.length)).reversed() {
            result.replaceCharacters(in: match.range, with: join((paths as NSString).substring(with: match.range)))
        }
        return result as String
    }

    /// « lea deux arobase… » → « lea2 arobase… », « arobase g mail » → « arobase gmail ».
    private static func numbered(_ text: String) -> String {
        let text = text.replacingOccurrences(of: #"(?i)(?<=\b(?:arobase|at) )(g|hot|proton) mail(?= (?:point|dot)\b)"#, with: "$1mail", options: .regularExpression)
        let source = text as NSString, result = NSMutableString(string: text)
        for match in numberBeforeSign.matches(in: text, range: NSRange(location: 0, length: source.length)).reversed() {
            let words = CorrectionLearner.key(source.substring(with: match.range(at: 2)).replacingOccurrences(of: "-", with: " ")).split(separator: " ").map(String.init)
            guard let number = SpokenNumbers.parse(words, from: 0), number.next == words.count else { continue }
            result.replaceCharacters(in: match.range, with: source.substring(with: match.range(at: 1)) + "\(number.value)")
        }
        return result as String
    }

    private static let numberBeforeSign = try! NSRegularExpression(pattern: #"(?<![\p{L}\p{N}'’])([\p{L}]{2,}) ((?:[\p{L}]+[ \-]){0,3}?[\p{L}]+)(?= arobase )"#, options: .caseInsensitive)

    /// Les signes dits prennent leur place, sans espace.
    private static func join(_ spoken: String) -> String {
        let words = spoken.replacingOccurrences(of: #"(?i)tiret (?:du )?bas"#, with: "underscore", options: .regularExpression).split(separator: " ").map(String.init)
        return words.map { signs[$0.lowercased()] ?? $0 }.joined()
    }

    private static let signs = ["point": ".", "dot": ".", "tiret": "-", "dash": "-", "underscore": "_", "slash": "/"]
    private static let files: Set<String> = [
        "json", "js", "jsx", "ts", "tsx", "md", "html", "css", "py", "swift", "txt", "pdf", "csv", "xml", "yml", "yaml", "sh", "png", "jpg", "mp3", "mp4", "zip", "docx", "xlsx",
    ]
    private static let path = try! NSRegularExpression(pattern: #"(?<![\p{L}\p{N}@./\-])"# + part + "(?: slash " + part + #"){2,}(?![\p{L}\p{N}@'’\-])"#, options: .caseInsensitive)
    private static let part = #"[\p{L}\p{N}]+(?:[._\-][\p{L}\p{N}]+)*"#
    private static let pattern = try! NSRegularExpression(pattern:
        #"(?<![\p{L}\p{N}@./\-])(?:("# + part + "(?: (?:point|dot|tiret du bas|tiret bas|tiret|dash|underscore) " + part + #")*)( arobase | at |@))?("# + part + "(?: (?:point|dot|tiret du bas|tiret bas|tiret|dash|underscore) " + part
        + #")*(?: (?:point|dot) |\.)(?:com|fr|net|org|io|dev|app|ai|eu|be|ch|ca|uk|info|tv|xyz|tech|edu|"# + files.sorted().joined(separator: "|") + #"))((?: slash "# + part + #"|/[\p{L}\p{N}._\-]+)*)(?![\p{L}\p{N}@'’\-])"#,
        options: .caseInsensitive)
}
