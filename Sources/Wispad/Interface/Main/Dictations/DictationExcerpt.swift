import SwiftUI
import WispadCore

/// Texte d'une dictée dans le journal : entier ou, pendant une recherche, le passage trouvé avec les mots surlignés.
enum DictationExcerpt {
    /// Place gardée avant le premier mot trouvé.
    static let lead = 90

    static func text(_ full: String, query: String) -> AttributedString {
        let source = condensed(full)
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty, let first = source.range(of: needle, options: [.caseInsensitive, .diacriticInsensitive]) else {
            return AttributedString(source)
        }
        var shown = source[...]
        var cut = false
        if source.distance(from: source.startIndex, to: first.lowerBound) > lead * 2 {
            let start = source.index(first.lowerBound, offsetBy: -lead)
            // Coupe entre deux mots.
            let word = source[start..<first.lowerBound].firstIndex(where: \.isWhitespace).map { source.index(after: $0) } ?? first.lowerBound
            shown = source[word...]
            cut = true
        }
        return marked(String(shown), needle: needle, prefix: cut ? "… " : "")
    }

    /// Sans lignes vides : quatre lignes d'un mail montrent quatre lignes de texte.
    static func condensed(_ text: String) -> String {
        guard text.contains("\n") else { return text }
        return text.split(whereSeparator: \.isNewline).filter { $0.contains { !$0.isWhitespace } }.joined(separator: "\n")
    }

    /// Le début, sur une seule ligne courte : pour un menu.
    static func line(_ text: String, limit: Int = 46) -> String {
        let words = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return words.count <= limit ? words : words.prefix(limit).trimmingCharacters(in: .whitespaces) + "…"
    }

    private static func marked(_ text: String, needle: String, prefix: String) -> AttributedString {
        var result = AttributedString(prefix)
        var start = text.startIndex
        while start < text.endIndex, let match = text.range(of: needle, options: [.caseInsensitive, .diacriticInsensitive], range: start..<text.endIndex) {
            result += AttributedString(String(text[start..<match.lowerBound]))
            var hit = AttributedString(String(text[match]))
            hit.backgroundColor = Palette.voiceWash
            hit.foregroundColor = Palette.voice
            result += hit
            start = match.upperBound
        }
        result += AttributedString(String(text[start...]))
        return result
    }

    /// Ce qui a été dit : les mots que la relecture a changés sont en couleur, la couleur de la voix.
    static func said(_ pieces: [SaidAndWritten.Piece]) -> AttributedString {
        joined(pieces) { $0.foregroundColor = Palette.voice }
    }

    /// Ce qui a été écrit : les mots ajoutés ou remplacés portent un trait fin.
    static func written(_ pieces: [SaidAndWritten.Piece]) -> AttributedString {
        joined(pieces) { run in
            run.underlineStyle = Text.LineStyle(pattern: .solid, color: Palette.voice.opacity(0.75))
        }
    }

    private static func joined(_ pieces: [SaidAndWritten.Piece], mark: (inout AttributedString) -> Void) -> AttributedString {
        pieces.reduce(into: AttributedString()) { result, piece in
            guard piece.changed else {
                result += AttributedString(piece.text)
                return
            }
            // L'espace qui suit le mot ne porte pas la marque.
            let word = piece.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let range = piece.text.range(of: word), !word.isEmpty else {
                result += AttributedString(piece.text)
                return
            }
            result += AttributedString(String(piece.text[..<range.lowerBound]))
            var run = AttributedString(word)
            mark(&run)
            result += run
            result += AttributedString(String(piece.text[range.upperBound...]))
        }
    }
}
