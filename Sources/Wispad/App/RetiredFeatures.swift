import Foundation
import os
import WispadCore

/// Ce que des fonctions retirées ont laissé sur ce Mac : les fichiers inutiles sont effacés, les données de la personne
/// lui sont rendues.
enum RetiredFeatures {
    /// Modèles de transcription téléchargés avant la 0.8, dans Application Support/Wispad.
    static let modelsFolderName = "Models"
    /// Notes de réunion d'avant la 1.0, en fichiers Markdown.
    static let meetingNotesFolderName = "Notes de réunion"

    private static let log = Logger.wispad("migration")

    /// Note laissée par une 0.9 juste avant de céder la place.
    static let updateNoteKey = "wispad.update.completion"

    @discardableResult
    static func removeLeftovers(in supportDirectory: URL, defaults: UserDefaults = .standard) -> Bool {
        defaults.removeObject(forKey: updateNoteKey)
        let models = supportDirectory.appendingPathComponent(modelsFolderName, isDirectory: true)
        guard FileManager.default.fileExists(atPath: models.path) else { return false }
        return (try? FileManager.default.removeItem(at: models)) != nil
    }

    /// Dossier des notes rendues, s'il existe : Réglages › Confidentialité le propose.
    static func meetingNotesFolder(in supportDirectory: URL) -> URL? {
        let folder = supportDirectory.appendingPathComponent(meetingNotesFolderName, isDirectory: true)
        return FileManager.default.fileExists(atPath: folder.path) ? folder : nil
    }

    /// Une fois : chaque note devient un fichier. La base garde les siennes.
    @discardableResult
    static func exportMeetingNotes(from store: HistoryStore, to supportDirectory: URL) -> Int {
        guard meetingNotesFolder(in: supportDirectory) == nil,
              let notes = try? store.retiredMeetingNotes().filter({ !$0.isEmpty }), !notes.isEmpty else { return 0 }
        let folder = supportDirectory.appendingPathComponent(meetingNotesFolderName, isDirectory: true)
        // Écrit à côté puis renommé : un arrêt au milieu recommence tout au lancement suivant.
        let draft = supportDirectory.appendingPathComponent(".\(meetingNotesFolderName)", isDirectory: true)
        do {
            try? FileManager.default.removeItem(at: draft)
            try FileManager.default.createDirectory(at: draft, withIntermediateDirectories: true)
            for note in notes {
                try Data(note.markdown.utf8).write(to: draft.appendingPathComponent(note.fileName), options: .atomic)
            }
            try FileManager.default.moveItem(at: draft, to: folder)
            log.notice("notes de réunion rendues en fichiers : \(notes.count, privacy: .public)")
            return notes.count
        } catch {
            log.error("notes de réunion non rendues")
            return 0
        }
    }
}
