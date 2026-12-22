import Foundation
import Testing
@testable import WispadApp
@testable import WispadCore

/// Ce qui part avec une dictée supprimée, ici ou sur un autre appareil, et ce que la conservation efface.
@MainActor
struct DeletionAppTests {
    private func eventually(seconds: Double = 15, _ condition: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while !condition(), Date() < deadline { try? await Task.sleep(for: .milliseconds(20)) }
        return condition()
    }

    private func voice(in model: AppModel, name: String = UUID().uuidString, age: TimeInterval = 0) throws -> URL {
        try FileManager.default.createDirectory(at: model.audioDirectory, withIntermediateDirectories: true)
        let url = model.audioDirectory.appendingPathComponent("\(name).wav")
        try Data(repeating: 0, count: 64).write(to: url)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-age)], ofItemAtPath: url.path)
        return url
    }

    private func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

    @Test func deletingOnOneMacErasesTheVoiceAndTheReportOnTheOther() async throws {
        let homes = try [SyncFixtures.folder("a"), SyncFixtures.folder("b")]
        defer { for home in homes { try? FileManager.default.removeItem(at: home) } }
        let vault = MemoryVault(), clock = TestClock(), key = SyncKey.generate()
        let here = try SyncFixtures.model(homes[0]), there = try SyncFixtures.model(homes[1])
        SyncFixtures.connect(here, to: vault, clock: clock, key: key)
        SyncFixtures.connect(there, to: vault, clock: clock, key: key)
        let file = try voice(in: here)
        let record = SyncFixtures.dictation("avec-voix", audio: file.path)
        try here.store.insert(record)
        here.reloadHistory()
        #expect(here.noteError(record, expected: "Arroser les tomates ce soir."))
        await here.sync.syncNow(model: here)
        await there.sync.syncNow(model: there)

        there.deleteHistory(try #require(there.history.first))
        await there.sync.syncNow(model: there)
        #expect(exists(file))
        await here.sync.syncNow(model: here)
        #expect(here.history.isEmpty)
        #expect(await eventually { !exists(file) && ErrorReportArchive.report(for: record.id, in: here.reportsDirectory) == nil })
    }

    @Test func deletingADictationTakesItsReportAndLeavesTheOthers() throws {
        let home = try SyncFixtures.folder("signalement")
        defer { try? FileManager.default.removeItem(at: home) }
        let model = try SyncFixtures.model(home)
        let records = [SyncFixtures.dictation("d1"), SyncFixtures.dictation("d2")]
        for record in records {
            try model.store.insert(record)
            #expect(model.noteError(record, expected: "Arroser les tomates ce soir."))
        }
        model.reloadHistory()
        model.deleteHistory(records[0])
        #expect(ErrorReportArchive.report(for: records[0].id, in: model.reportsDirectory) == nil && ErrorReportArchive.report(for: records[1].id, in: model.reportsDirectory) != nil)
    }

    @Test func deletingEverythingLeavesNoReportAndNoForgottenVoice() async throws {
        let home = try SyncFixtures.folder("tout")
        defer { try? FileManager.default.removeItem(at: home) }
        let model = try SyncFixtures.model(home)
        let kept = try voice(in: model), forgotten = try voice(in: model, age: 2 * 3_600), beingRecorded = try voice(in: model)
        let record = SyncFixtures.dictation("d1", audio: kept.path)
        try model.store.insert(record)
        model.reloadHistory()
        #expect(model.noteError(record, expected: "Arroser les tomates ce soir."))

        model.deleteAllHistory()
        #expect(!exists(kept) && !exists(model.reportsDirectory))
        #expect(await eventually { !exists(forgotten) })
        #expect(exists(beingRecorded), "une dictée en cours n'est pas encore dans l'historique")
    }

    @Test func theDailySweepErasesNothingWhenTheDatabaseDoesNotAnswer() async throws {
        let home = try SyncFixtures.folder("balayage")
        defer { try? FileManager.default.removeItem(at: home) }
        let model = try SyncFixtures.model(home)
        let forgotten = try voice(in: model, age: 2 * 86_400), recent = try voice(in: model, age: 3_600)
        let carried = try voice(in: model, age: 2 * 86_400)
        try model.store.insert(SyncFixtures.dictation("d1", audio: carried.path))
        try model.store.execute("ALTER TABLE dictations RENAME TO ailleurs;")
        await model.sweepAudio()
        #expect(exists(forgotten) && exists(recent) && exists(carried))
        try model.store.execute("ALTER TABLE ailleurs RENAME TO dictations;")
        await model.sweepAudio()
        #expect(!exists(forgotten) && exists(recent) && exists(carried))
    }

    @Test func aNewRetentionAppliesToTheVoicesAlreadyKept() async throws {
        let home = try SyncFixtures.folder("conservation")
        defer { try? FileManager.default.removeItem(at: home) }
        var settings = AppSettings()
        settings.retention = .keepWithHistory
        let model = try SyncFixtures.model(home, settings: settings)
        let now = Date()
        func keep(_ id: String, hoursAgo: Double, status: InsertionStatus = .inserted) throws -> URL {
            let file = try voice(in: model)
            var record = SyncFixtures.dictation(id, audio: file.path)
            record.createdAt = now.addingTimeInterval(-hoursAgo * 3_600)
            record.insertionStatus = status.rawValue
            try model.store.insert(record)
            return file
        }
        let old = try keep("ancienne", hoursAgo: 30), recent = try keep("recente", hoursAgo: 2)
        let failed = try keep("a-reprendre", hoursAgo: 2, status: .transcriptionFailed)
        model.reloadHistory()
        func expiry(_ id: String) throws -> Double? {
            try model.store.dictations().first { $0.id == id }?.audioExpiresAt.map { ($0.timeIntervalSince(now) / 3_600).rounded() }
        }

        // Passer par une valeur basse en la réglant ne détruit rien.
        model.settings.retention = .temporary
        model.settings.temporaryHours = 1
        model.retentionChanged(purgeAfter: .seconds(600))
        #expect(try expiry("recente") == -1)
        model.settings.temporaryHours = 24
        model.retentionChanged(purgeAfter: .zero)
        #expect(try expiry("ancienne") == -6 && expiry("recente") == 22 && expiry("a-reprendre") == 22)
        #expect(await eventually { !exists(old) })
        #expect(exists(recent) && exists(failed))
        #expect(model.history.first { $0.id == "ancienne" }?.audioPath == nil)

        model.settings.retention = .keepWithHistory
        model.retentionChanged(purgeAfter: .zero)
        #expect(try expiry("recente") == nil)
        // Un échec garde sa voix pour « Réessayer ».
        model.settings.retention = .deleteOnSuccess
        model.retentionChanged(purgeAfter: .zero)
        #expect(await eventually { !exists(recent) })
        #expect(exists(failed))
    }

    @Test func theDialogSaysWhenEveryDeviceIsConcerned() throws {
        let home = try SyncFixtures.folder("dialogue")
        defer { try? FileManager.default.removeItem(at: home) }
        let model = try SyncFixtures.model(home)
        let records = [SyncFixtures.dictation("d1"), SyncFixtures.dictation("d2")]
        for record in records { try model.store.insert(record) }
        model.reloadHistory()
        // Sans synchro, un clic suffit.
        #expect(model.deletionNote()?.contains("appareils") == false)
        model.requestDeletion(of: records[0])
        #expect(model.pendingDeletion == nil && model.history.map(\.id) == ["d2"])

        model.sync.config.enabled = true
        #expect(model.deletionNote()?.contains("tous tes appareils synchronisés") == true)
        #expect(model.deletionNote(for: records[1]) == "Elle disparaîtra de tous tes appareils synchronisés.")
        model.requestDeletion(of: records[1])
        #expect(model.pendingDeletion?.id == "d2" && model.history.map(\.id) == ["d2"], "rien ne part avant la confirmation")
    }
}
