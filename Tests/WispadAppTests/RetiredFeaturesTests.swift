import Foundation
import SQLite3
import Testing
import WispadCore
@testable import WispadApp

/// Fonctions retirées, sur un dossier temporaire (jamais le vrai).
struct RetiredFeaturesTests {
    private let support = FileManager.default.temporaryDirectory.appendingPathComponent("wispad-retired-\(UUID().uuidString)")

    private func withFolder(_ body: () throws -> Void) throws {
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: support) }
        try body()
    }

    @Test func downloadedLocalModelsAreRemoved() throws {
        try withFolder {
            let model = support.appendingPathComponent("\(RetiredFeatures.modelsFolderName)/Ancien", isDirectory: true)
            try FileManager.default.createDirectory(at: model, withIntermediateDirectories: true)
            #expect(RetiredFeatures.removeLeftovers(in: support))
            #expect(try FileManager.default.contentsOfDirectory(atPath: support.path).isEmpty)
            #expect(!RetiredFeatures.removeLeftovers(in: support))
        }
    }

    @Test func theNoteLeftByAnOlderUpdateIsForgotten() throws {
        let name = "wispad.retired.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set(["version": "1.0"], forKey: RetiredFeatures.updateNoteKey)
        RetiredFeatures.removeLeftovers(in: support, defaults: defaults)
        #expect(defaults.object(forKey: RetiredFeatures.updateNoteKey) == nil)
    }

    @Test func oldMeetingNotesBecomeFilesOnce() throws {
        try withFolder {
            let path = support.appendingPathComponent("ancienne.sqlite").path
            var db: OpaquePointer?
            #expect(sqlite3_open(path, &db) == SQLITE_OK)
            let old = """
                CREATE TABLE meetings (id TEXT PRIMARY KEY, title TEXT NOT NULL, created_at REAL NOT NULL, updated_at REAL NOT NULL,
                    duration_seconds REAL NOT NULL, user_notes TEXT NOT NULL, raw_transcript TEXT NOT NULL, enhanced_notes TEXT NOT NULL);
                INSERT INTO meetings VALUES ('ABCDEFGH-1', 'Jardin : semis/plants', 1767225600, 0, 60, 'Choisir les semis', 'On sème en mars.', '');
                INSERT INTO meetings VALUES ('VIDE', 'Rien', 0, 0, 0, '', ' ', '');
                """
            #expect(sqlite3_exec(db, old, nil, nil, nil) == SQLITE_OK)
            sqlite3_close(db)

            let store = try HistoryStore(path: path)
            #expect(RetiredFeatures.exportMeetingNotes(from: store, to: support) == 1)
            let folder = try #require(RetiredFeatures.meetingNotesFolder(in: support))
            let files = try FileManager.default.contentsOfDirectory(atPath: folder.path)
            #expect(files == ["2026-01-01 Jardin   semis plants (ABCDEFGH).md"])
            #expect(try String(contentsOf: folder.appendingPathComponent(files[0]), encoding: .utf8)
                == "# Jardin : semis/plants\n\n---\n\nChoisir les semis\n\n---\n\nOn sème en mars.\n")
            // Déjà rendues : un fichier effacé ou modifié depuis n'est jamais réécrit. La base garde tout.
            #expect(RetiredFeatures.exportMeetingNotes(from: store, to: support) == 0)
            #expect(try store.retiredMeetingNotes().count == 2)
        }
    }

    @Test func aNewInstallHasNothingToGiveBack() throws {
        try withFolder {
            let store = try HistoryStore(path: support.appendingPathComponent("neuve.sqlite").path)
            #expect(RetiredFeatures.exportMeetingNotes(from: store, to: support) == 0)
            #expect(RetiredFeatures.meetingNotesFolder(in: support) == nil)
        }
    }
}
