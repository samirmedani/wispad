import Foundation

/// Tournures parlées que la relecture a lissées, remises d'après la transcription : « il y a » dit « y a », « je ne vais pas »
/// dit « je vais pas », « 2 ou 3 » dit « deux ou trois ». Rien ne s'ajoute que la personne n'ait dit.
enum SpokenTurns {
    /// Ton Détendu : le « il » et le « ne » que personne n'a dits repartent.
    static func restoreCasual(_ text: String, transcript: String) -> String {
        let said = tokens(in: transcript), wrote = tokens(in: text)
        guard wrote.contains(where: { $0.key == "il" || negations.contains($0.key) }), said.count <= maximumWords, wrote.count <= maximumWords else { return text }
        let twins = aligned(said, wrote), source = transcript as NSString
        let result = NSMutableString(string: text)
        var index = wrote.count - 1
        while index >= 0 {
            defer { index -= 1 }
            // Le mot qui suit doit être celui que la personne a dit.
            guard twins[index] == nil, index + 1 < wrote.count else { continue }
            if negations.contains(wrote[index].key), let heard = twins[index + 1] {
                let previous = heard > 0 ? said[heard - 1] : nil
                // « j'ai pas » écrit « je n'ai pas » : le sujet reprend sa forme.
                if index > 0, twins[index - 1] == nil, let previous, elided[wrote[index - 1].key] == previous.key {
                    let word = source.substring(with: previous.range)
                    replace(wrote[index - 1].range.location, wrote[index + 1].range.location,
                            by: isCapital(wrote[index - 1], text) ? word.capitalizedStart : word.lowercased(), in: result)
                    index -= 1
                } else if index > 0, twins[index - 1] == nil, wrote[index - 1].key == "il", impersonal.contains(wrote[index + 1].key), previous?.key != "il" {
                    drop(from: index - 1, before: index + 1, wrote, text, in: result)
                    index -= 1
                } else if index == 0 || twins[index - 1] != nil, !negations.contains(previous?.key ?? "") {
                    drop(from: index, before: index + 1, wrote, text, in: result)
                }
            } else if wrote[index].key == "il", impersonal.contains(wrote[index + 1].key), let heard = twins[index + 1], heard == 0 || said[heard - 1].key != "il" {
                drop(from: index, before: index + 1, wrote, text, in: result)
            }
        }
        return result as String
    }

    /// « deux ou trois cartons » reste en lettres : une approximation n'est pas une mesure.
    static func restoreApproximations(_ text: String, transcript: String) -> String {
        let source = text as NSString, heard = " " + tokens(in: transcript).map(\.key).joined(separator: " ") + " "
        let result = NSMutableString(string: text)
        for match in approximation.matches(in: text, range: NSRange(location: 0, length: source.length)).reversed() {
            guard let low = Int(source.substring(with: match.range(at: 1))), let high = Int(source.substring(with: match.range(at: 2))),
                  high == low + 1, words.indices.contains(high) else { continue }
            let phrase = "\(words[low]) ou \(words[high])"
            if heard.contains(" \(phrase) ") { result.replaceCharacters(in: match.range, with: phrase) }
        }
        return result as String
    }

    // MARK: Mots

    private struct Token { var key: String, range: NSRange }

    private static let maximumWords = 1_500
    private static let negations: Set<String> = ["ne", "n'"]
    private static let elided = ["je": "j'", "tu": "t'", "ce": "c'"]
    /// Verbes dont le « il » impersonnel ne s'entend souvent pas.
    static let impersonal: Set<String> = ["y", "faut", "fallait", "faudra", "faudrait", "suffit", "vaut"]
    private static let words = ["zéro", "un", "deux", "trois", "quatre", "cinq", "six", "sept", "huit", "neuf", "dix"]
    private static let wordPattern = try! NSRegularExpression(pattern: #"[\p{L}\p{N}]+['’]?"#)
    /// Suivie d'un mot courant : ni « 2 ou 3 Go », ni « 2 ou 3 % », ni « 2 ou 3,5 ».
    private static let approximation = try! NSRegularExpression(
        pattern: #"(?<![\p{L}\p{N}.,/:-])(\d{1,2})[ \u00A0]ou[ \u00A0](\d{1,2})(?=[ \u00A0](?!(?:km|cm|mm|kg|ml|cl|min|sec|heures?|minutes?|euros?|dollars?)(?![\p{L}]))\p{Ll}{3,})"#)

    private static func tokens(in text: String) -> [Token] {
        let source = text as NSString
        return wordPattern.matches(in: text, range: NSRange(location: 0, length: source.length)).map {
            Token(key: source.substring(with: $0.range).lowercased().replacingOccurrences(of: "’", with: "'"), range: $0.range)
        }
    }

    /// Pour chaque mot écrit, la place du même mot dit.
    private static func aligned(_ said: [Token], _ wrote: [Token]) -> [Int?] {
        var removed = Set<Int>(), inserted = Set<Int>()
        for change in wrote.map(\.key).difference(from: said.map(\.key)) {
            switch change {
            case .remove(let offset, _, _): removed.insert(offset)
            case .insert(let offset, _, _): inserted.insert(offset)
            }
        }
        var heard = 0
        return wrote.indices.map { index in
            guard !inserted.contains(index) else { return nil }
            while removed.contains(heard) { heard += 1 }
            defer { heard += 1 }
            return heard
        }
    }

    private static func isCapital(_ token: Token, _ text: String) -> Bool {
        (text as NSString).substring(with: token.range).first?.isUppercase == true
    }

    private static func drop(from first: Int, before next: Int, _ wrote: [Token], _ text: String, in result: NSMutableString) {
        let word = (text as NSString).substring(with: wrote[next].range)
        replace(wrote[first].range.location, NSMaxRange(wrote[next].range), by: isCapital(wrote[first], text) ? word.capitalizedStart : word, in: result)
    }

    private static func replace(_ start: Int, _ end: Int, by text: String, in result: NSMutableString) {
        result.replaceCharacters(in: NSRange(location: start, length: end - start), with: text)
    }
}
