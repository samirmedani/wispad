import Foundation

/// Liste de mots collée ou importée d'un fichier (une autre app de dictée, un tableur, une note) : un mot ou une
/// expression par ligne ou, sans retour à la ligne, séparés par des virgules ou des points-virgules.
public enum DictionaryList {
    /// Au-delà, ce n'est plus un mot ni une expression, mais du texte.
    static let longest = 80

    public static func parse(_ text: String) -> [String] {
        let lines = text.split(whereSeparator: \.isNewline)
        let raw = lines.count > 1 ? lines.map(firstField) : text.split { ",;\n\r".contains($0) }.map(String.init)
        var seen = Set<String>()
        return raw.compactMap { item in
            let word = item.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\"“”•*-–\u{FEFF}")))
            guard !word.isEmpty, word.count <= longest, word.contains(where: \.isLetter), seen.insert(word.lowercased()).inserted else { return nil }
            return word
        }
    }

    public static func text(_ terms: [String]) -> String {
        terms.joined(separator: "\n") + "\n"
    }

    /// Première colonne d'une ligne de tableur, guillemets compris.
    private static func firstField(_ line: Substring) -> String {
        guard line.first == "\"" else { return String(line.prefix { !",;\t".contains($0) }) }
        var field = ""
        var index = line.index(after: line.startIndex)
        while index < line.endIndex {
            let next = line.index(after: index)
            if line[index] == "\"" {
                guard next < line.endIndex, line[next] == "\"" else { break }
                field.append("\"")
                index = line.index(after: next)
            } else {
                field.append(line[index])
                index = next
            }
        }
        return field
    }
}
