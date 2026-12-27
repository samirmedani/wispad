import Foundation

/// Silences entendus entre deux phrases, avec leur place dans le texte tel qu'il a été entendu. Une longue pause dit où couper un
/// paragraphe (`SpokenParagraphs`) sans que personne ait à comprendre le texte.
public struct SpokenPauses: Equatable, Sendable {
    public struct Mark: Equatable, Sendable {
        /// Nombre de mots avant la pause.
        public var words: Int
        public var seconds: Double

        public init(words: Int, seconds: Double) {
            self.words = words
            self.seconds = seconds
        }
    }

    public var heard: String
    public var marks: [Mark]

    public init(heard: String, marks: [Mark]) {
        self.heard = heard
        self.marks = marks
    }

    /// Mots d'un texte, comptés comme dans `Mark`.
    public static func words(in text: String) -> [Substring] { text.split(whereSeparator: \.isWhitespace) }
}
