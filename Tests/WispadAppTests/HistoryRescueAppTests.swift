import Foundation
import Testing
@testable import WispadApp
@testable import WispadCore

/// Base abîmée : Wispad s'ouvre quand même, le dit, et n'y laisse pas ce qu'on supprime ensuite.
@MainActor
struct HistoryRescueAppTests {
    /// App ouverte sur une base illisible dont la copie tient une dictée, avec une voix que plus rien ne connaît.
    private func rescued(_ home: URL) throws -> (model: AppModel, voice: URL) {
        let database = home.appendingPathComponent(AppIdentity.databaseName)
        do {
            try HistoryStore(path: database.path).insert(SyncFixtures.dictation("d1"))
            try HistoryBackup(database: database).make()
        }
        try Data(repeating: 0x5A, count: 50_000).write(to: database)
        let model = try SyncFixtures.model(home)
        try FileManager.default.createDirectory(at: model.audioDirectory, withIntermediateDirectories: true)
        let voice = model.audioDirectory.appendingPathComponent("\(UUID().uuidString).wav")
        try Data([0]).write(to: voice)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-3 * 86_400)], ofItemAtPath: voice.path)
        return (model, voice)
    }

    private func wait(until isDone: () -> Bool) async throws -> Bool {
        let deadline = Date().addingTimeInterval(15)
        while !isDone(), Date() < deadline { try await Task.sleep(for: .milliseconds(20)) }
        return isDone()
    }

    @Test func wispadOpensWithADamagedHistoryAndSaysIt() async throws {
        let home = try SyncFixtures.folder("abimee")
        defer { try? FileManager.default.removeItem(at: home) }
        let (model, voice) = try rescued(home)
        #expect(model.history.map(\.id) == ["d1"])
        #expect(model.historyRescueMessage?.contains("copie") == true)
        // Une voix que seule la base mise de côté connaît encore n'est pas prise pour abandonnée.
        await model.sweepAudio()
        #expect(FileManager.default.fileExists(atPath: voice.path))
        #expect(model.backup.asides.count == 1)

        model.deleteAllHistory()
        #expect(try await wait { !FileManager.default.fileExists(atPath: voice.path) }, "« Tout supprimer » emporte les voix")
        #expect(model.backup.asides.isEmpty && model.backup.date == nil, "et tout ce qui garde encore un texte")
    }

    @Test func deletingADictationAlsoErasesTheSetAsideHistory() async throws {
        let home = try SyncFixtures.folder("mise-de-cote")
        defer { try? FileManager.default.removeItem(at: home) }
        let (model, _) = try rescued(home)
        model.deleteHistory(try #require(model.history.first))
        #expect(try await wait { model.backup.asides.isEmpty })
    }

    @Test func aHealthyHistoryOpensWithoutAWord() throws {
        let home = try SyncFixtures.folder("saine")
        defer { try? FileManager.default.removeItem(at: home) }
        #expect(try SyncFixtures.model(home).historyRescueMessage == nil)
    }
}
