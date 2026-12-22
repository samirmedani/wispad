import Foundation

/// Une note de réunion d'une version précédente, rendue en fichier Markdown.
public struct RetiredMeetingNote: Equatable, Sendable {
    public let id: String
    public let title: String
    public let date: Date
    public let notes: String
    public let summary: String
    public let transcript: String

    public init(id: String, title: String, date: Date, notes: String, summary: String, transcript: String) {
        self.id = id
        self.title = title
        self.date = date
        self.notes = notes
        self.summary = summary
        self.transcript = transcript
    }

    public var isEmpty: Bool {
        [notes, summary, transcript].allSatisfy { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    /// « 2026-11-03 Point d'équipe (1A2B3C4D).md » : trié par date, unique, sans caractère interdit.
    public var fileName: String {
        let day = date.formatted(.iso8601.year().month().day())
        let safe = title.components(separatedBy: CharacterSet(charactersIn: "/:\\\n\r")).joined(separator: " ")
            .trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: ".")))
        return [day, String(safe.prefix(60)), "(\(id.prefix(8)))"].filter { !$0.isEmpty }.joined(separator: " ") + ".md"
    }

    /// Les parties présentes, telles qu'elles ont été écrites.
    public var markdown: String {
        ([title.isEmpty ? nil : "# \(title)"] + [summary, notes, transcript].map { part in
            let text = part.trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty ? nil : text
        }).compactMap { $0 }.joined(separator: "\n\n---\n\n") + "\n"
    }
}
