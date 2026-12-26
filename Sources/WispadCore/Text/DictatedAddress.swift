import Foundation

/// Adresse ou nom de fichier épelé à voix haute, écrit d'un seul bloc : « jean point dupont arobase exemple point com » →
/// « jean.dupont@exemple.com », « exemple point fr slash tarifs » → « exemple.fr/tarifs », « config point json » → « config.json ».
/// Il faut une fin connue (« point com », « point json ») ou au moins deux « slash » ; « un bon point » et « jour slash nuit » restent.
enum DictatedAddress {
    static func apply(_ text: String, english: Bool) -> String {
        guard text.range(of: #"(?i)\b(?:arobase|slash|point|dot|tiret|underscore)\b"#, options: .regularExpression) != nil else { return text }
        let text = filed(numbered(text)), source = text as NSString
        let result = NSMutableString(string: text)
        for match in pattern.matches(in: text, range: NSRange(location: 0, length: source.length)).reversed() {
            func group(_ index: Int) -> String { match.range(at: index).location == NSNotFound ? "" : source.substring(with: match.range(at: index)) }
            let local = join(group(1)), sign = group(2).trimmingCharacters(in: .whitespaces).lowercased(), domain = join(group(3)), path = join(group(4))
            let previous = CorrectionLearner.key(source.substring(to: match.range.location).suffix(14).split(whereSeparator: \.isWhitespace).last.map(String.init) ?? "")
            // « Contact us at example dot com » donne un site : devant « at », il faut un nom, ou une boîte connue (« write to support at… »).
            if sign == "at", !local.contains(where: { ".-_".contains($0) || $0.isNumber }), WordLexicon().kind(of: local, english: english) == .common || MeaningGuard.light.contains(local.lowercased()) || ["us", "me", "them"].contains(local.lowercased()),
               !(mailboxes.contains(local.lowercased()) && beforeMailbox.contains(previous) || previous == "at" && !MeaningGuard.light.contains(local.lowercased())) {
                guard english, domain.contains("."), !["the ", "a ", "this ", "that "].contains(where: group(3).lowercased().hasPrefix) else { continue }
                result.replaceCharacters(in: NSUnionRange(match.range(at: 3), match.range(at: 4)), with: (domain + path).lowercased())
                continue
            }
            let first = CorrectionLearner.key(String(domain.prefix { $0.isLetter || $0.isNumber }))
            // La casse d'un nom de fichier compte (« README.md »).
            let isFile = local.isEmpty && Self.files.contains(domain.split(separator: ".").last.map { $0.lowercased() } ?? "")
            // « le point com », « un bon point com », « petit point info » : on en parle. « The settings dot json » est un fichier.
            if local.isEmpty, path.isEmpty, first != "www" {
                if SpokenText.determiners.contains(first) || MeaningGuard.light.contains(first) || english && first == "a" { continue }
                if isFile ? ["format", "formats", "extension", "extensions", "fichier", "fichiers", "file", "files"].contains(first) : qualifying.contains(first) || SpokenText.determiners.contains(previous) { continue }
                // En anglais, « point » n'est jamais le signe d'une adresse.
                if english, group(3).range(of: #"(?i) point "#, options: .regularExpression) != nil { continue }
            }
            let address = (local.isEmpty ? "" : local + "@") + domain + path
            guard source.substring(with: match.range) != address else { continue }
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
            // Le nombre le plus long qui touche le signe ; devant lui, un nom : ni « un arobase », ni « c'est 92 arobase ».
            let words = source.substring(with: match.range(at: 1)).split(separator: " ").map(String.init)
            for start in 1..<max(1, words.count) {
                let spelled = words[start...].flatMap { CorrectionLearner.key($0.replacingOccurrences(of: "-", with: " ")).split(separator: " ").map(String.init) }
                let zeros = spelled.prefix { $0 == "zero" }.count
                let value = spelled.count == 1 && spelled[0].allSatisfy(\.isNumber) ? spelled[0]
                    : zeros == spelled.count ? String(repeating: "0", count: zeros)
                    : SpokenNumbers.parse(spelled, from: zeros).flatMap { $0.next == spelled.count ? String(repeating: "0", count: zeros) + "\($0.value)" : nil }
                guard let value, words[start - 1].contains(where: \.isLetter) else { continue }
                let name = CorrectionLearner.key(words[start - 1])
                if name.count >= 2, !MeaningGuard.light.contains(name), !SpokenText.determiners.contains(name), !["mets", "ajoute", "tape", "ecris"].contains(name) {
                    result.replaceCharacters(in: match.range(at: 1), with: words[..<start].joined(separator: " ") + value)
                }
                break
            }
        }
        return result as String
    }

    /// « utils/format point ts », « le fichier point env » : la fin d'un chemin déjà écrit, un fichier sans nom.
    private static func filed(_ text: String) -> String {
        text.replacingOccurrences(of: #"(?i)(?<![\p{L}\p{N}])(?:point|dot)(?: slash |/)(?=(?:src|scripts|bin|build|dist|app|lib|config|docs|tests?|public|assets)(?:/| slash ))"#, with: "./", options: .regularExpression)
            .replacingOccurrences(of: #"(?i)(?<=[\p{L}\p{N}_\-]/)([\p{L}\p{N}_.\-]+) (?:point|dot) ("# + fileEndings + #"|conf|log|env)(?![\p{L}\p{N}])"#, with: "$1.$2", options: .regularExpression)
            .replacingOccurrences(of: #"(?i)(?<=\b(?:fichier|file|dossier|folder) )(?:point|dot) (env|gitignore|zshrc|bashrc|npmrc|ssh|git|github|vscode)(?![\p{L}\p{N}])"#, with: ".$1", options: .regularExpression)
            .replacingOccurrences(of: #"(?i)(?<=(?:^|\s)\.env) (?:point|dot) (local|example|production|development|test)(?![\p{L}\p{N}])"#, with: ".$1", options: .regularExpression)
    }

    private static let numberBeforeSign = try! NSRegularExpression(
        pattern: #"(?<![\p{L}\p{N}])((?:[\p{L}\p{N}\-]+ ){1,5}[\p{L}\p{N}\-]+)(?= (?:arobase|at) [\p{L}\p{N}.\-]+(?: [\p{L}\p{N}\-]+)? ?(?:point |dot |\.)[\p{L}]{2,})"#, options: .caseInsensitive)

    /// Les signes dits prennent leur place, sans espace.
    private static func join(_ spoken: String) -> String {
        let words = spoken.replacingOccurrences(of: #"(?i)tiret (?:du )?bas"#, with: "underscore", options: .regularExpression).split(separator: " ").map(String.init)
        return words.map { signs[$0.lowercased()] ?? $0 }.joined()
    }

    private static let signs = ["point": ".", "dot": ".", "tiret": "-", "dash": "-", "underscore": "_", "slash": "/"]
    private static let files: Set<String> = [
        "json", "js", "jsx", "ts", "tsx", "md", "html", "css", "py", "swift", "txt", "pdf", "csv", "xml", "yml", "yaml", "sh", "png", "jpg", "mp3", "mp4", "zip", "docx", "xlsx",
        "svg", "webp", "gif", "jpeg", "mov", "wav", "dmg", "plist", "toml", "ini", "sql", "php", "rb", "gz", "pptx", "heic", "psd",
    ]
    static let fileEndings = files.sorted { $0.count > $1.count }.joined(separator: "|")
    /// « Petit point info », « good point » : un point dont on parle.
    private static let qualifying = Set("petit petite grand gros prochain premier deuxieme dernier bon bref rapide simple autre meme nouveau good great fair big quick small next last first".split(separator: " ").map(String.init))
    private static let mailboxes = Set("contact support info hello sales billing admin team press jobs help office hi accounts careers marketing".split(separator: " ").map(String.init))
    private static let beforeMailbox = Set("to at is email mail address via or and by cc".split(separator: " ").map(String.init))
    private static let path = try! NSRegularExpression(pattern: #"(?<![\p{L}\p{N}@./\-])"# + part + "(?: slash " + part + #"){2,}(?![\p{L}\p{N}@'’\-])"#, options: .caseInsensitive)
    private static let part = #"[\p{L}\p{N}]+(?:[._\-][\p{L}\p{N}]+)*"#
    private static let pattern = try! NSRegularExpression(pattern:
        #"(?:(?<![\p{L}\p{N}@./\-])|(?<=://))(?:("# + part + "(?: (?:point|dot|tiret du bas|tiret bas|tiret|dash|underscore) " + part + #")*)( arobase | at |@))?("# + part + "(?: (?:point|dot|tiret du bas|tiret bas|tiret|dash|underscore) " + part
        + #")*(?: (?:point|dot) |\.)(?:com|fr|net|org|io|dev|app|ai|eu|be|ch|ca|uk|info|tv|xyz|tech|edu|"# + fileEndings + #"))((?: slash "# + part + #"(?: (?:tiret|dash|underscore) [\p{L}\p{N}]+)*|/[\p{L}\p{N}._\-]+)*)(?![\p{L}\p{N}@'’\-])"#,
        options: .caseInsensitive)
}
