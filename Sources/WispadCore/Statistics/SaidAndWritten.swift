import Foundation

/// Compare, mot à mot, ce qui a été dit (la transcription) et ce qui a été écrit (le texte livré) : l'écran des dictées
/// montre ainsi ce que Wispad a changé, au lieu de le laisser deviner.
///
/// Majuscules et ponctuation ne comptent pas comme un changement : la relecture en met partout, et les surligner toutes
/// cacherait le seul mot remplacé.
public struct SaidAndWritten: Equatable, Sendable {
    /// Suite de mots, espaces compris : les morceaux mis bout à bout redonnent le texte exact.
    public struct Piece: Equatable, Sendable {
        public var text: String
        public var changed: Bool

        public init(_ text: String, changed: Bool) {
            self.text = text
            self.changed = changed
        }
    }

    public var said: [Piece]
    public var written: [Piece]
    /// Mots dits qui ne sont pas dans le texte livré.
    public var removed: Int
    /// Mots du texte livré qui n'ont pas été dits.
    public var added: Int
    /// Nombre de changements : un mot remplacé en compte un.
    public var changes: Int { max(removed, added) }

    public var isSame: Bool { changes == 0 }

    public init(said: String, written: String) {
        let left = Self.words(in: said), right = Self.words(in: written)
        let leftKeys = left.enumerated().filter { !$0.element.key.isEmpty }
        let rightKeys = right.enumerated().filter { !$0.element.key.isEmpty }
        var removed = Set<Int>(), added = Set<Int>()
        for change in rightKeys.map(\.element.key).difference(from: leftKeys.map(\.element.key)) {
            switch change {
            case .remove(let offset, _, _): removed.insert(leftKeys[offset].offset)
            case .insert(let offset, _, _): added.insert(rightKeys[offset].offset)
            }
        }
        self.said = Self.pieces(left, changed: removed)
        self.written = Self.pieces(right, changed: added)
        self.removed = removed.count
        self.added = added.count
    }

    private struct Word {
        var text: Substring
        var key: String
    }

    /// Un mot emporte les espaces qui le suivent ; ceux du début vont au premier.
    private static func words(in text: String) -> [Word] {
        var words: [Word] = []
        var start = text.startIndex
        var index = text.startIndex
        while index < text.endIndex {
            while index < text.endIndex, text[index].isWhitespace { index = text.index(after: index) }
            let head = index
            while index < text.endIndex, !text[index].isWhitespace {
                // Chinois et japonais : un signe est un mot, avec la ponctuation qui le suit.
                let isLetter = text[index].isLetter || text[index].isNumber
                if index > head, isLetter, text[index].isUnspacedScript || text[head].isUnspacedScript { break }
                index = text.index(after: index)
            }
            let tail = index
            while index < text.endIndex, text[index].isWhitespace { index = text.index(after: index) }
            words.append(Word(text: text[start..<index], key: key(of: text[head..<tail])))
            start = index
        }
        return words
    }

    private static func key(of word: Substring) -> String {
        let trimmed = word.drop { !$0.isLetter && !$0.isNumber }
        guard let end = trimmed.lastIndex(where: { $0.isLetter || $0.isNumber }) else { return "" }
        return trimmed[...end].lowercased().replacingOccurrences(of: "’", with: "'")
    }

    private static func pieces(_ words: [Word], changed: Set<Int>) -> [Piece] {
        var pieces: [Piece] = []
        for (index, word) in words.enumerated() {
            let isChanged = changed.contains(index)
            if let last = pieces.last, last.changed == isChanged {
                pieces[pieces.count - 1].text += word.text
            } else {
                pieces.append(Piece(String(word.text), changed: isChanged))
            }
        }
        return pieces
    }
}
