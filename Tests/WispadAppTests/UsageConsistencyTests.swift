import Foundation
import SQLite3
import Testing
@testable import WispadApp
@testable import WispadCore

@MainActor
struct UsageConsistencyTests {
    private let now = Date(timeIntervalSince1970: 1_790_942_400)

    private func event(id: String = UUID().uuidString, at date: Date? = nil, api: UsageAPI = .deepSeekCleanup, cost: Double? = 0.01) -> UsageEvent {
        UsageEvent(id: id, createdAt: date ?? now, api: api, model: "fixture", costUSD: cost)
    }

    @Test func recordingTheSameCallTwiceDoesNotIncreaseAnyTotal() throws {
        try withModel { model, _ in
            let first = event(id: "same-call")
            let older = event(id: "older", at: now.addingTimeInterval(-10))
            model.recordUsage(first)
            model.recordUsage(older)
            model.recordUsage(first)

            let saved = try model.store.usageEvents()
            #expect(model.usage == [first, older])
            #expect(saved.count == 2)
            #expect(model.pendingUsage.count == 0)
            #expect(abs(UsageSummary.make(events: model.usage).totalUSD - 0.02) < 1e-9)
            model.reload()
            #expect(model.usage == [first, older])
        }
    }

    @Test func existingSavedIDKeepsItsOriginalAmountWithoutAFalseSaveFailure() throws {
        try withModel { model, _ in
            let stored = event(id: "already-saved", cost: 0.01)
            try model.store.insertUsage(stored)
            model.recordUsage(event(id: stored.id, cost: 99))

            let saved = try model.store.usageEvents()
            #expect(model.usage == [stored])
            #expect(saved == [stored])
            #expect(model.pendingUsage.count == 0)
        }
    }

    @Test func aCallThatCouldNotBeSavedIsSavedWithTheNextOne() throws {
        try withModel { model, path in
            try executeSQL(
                "CREATE TRIGGER reject_usage BEFORE INSERT ON api_usage BEGIN SELECT RAISE(FAIL, 'fixture rejection'); END;",
                path: path
            )
            let call = event(id: "pending")
            model.recordUsage(call)
            model.recordUsage(call)

            let beforeRetry = try model.store.usageEvents()
            #expect(model.usage == [call])
            #expect(model.pendingUsage.count == 1)
            #expect(beforeRetry.isEmpty)
            model.reload()
            #expect(model.usage == [call])
            #expect(model.pendingUsage.count == 1)

            try executeSQL("DROP TRIGGER reject_usage;", path: path)
            // L'appel suivant emporte celui qui attendait ; l'entretien du jour n'a plus rien à écrire.
            let next = event(id: "next", at: now.addingTimeInterval(5))
            model.recordUsage(next)
            model.savePendingUsage()
            let afterRetry = try model.store.usageEvents()
            #expect(model.usage == [next, call])
            #expect(afterRetry == [next, call])
            #expect(model.pendingUsage.count == 0)
        }
    }

    @Test func aFailedReadIsRepairedByTheDailyUpkeep() throws {
        try withModel { model, path in
            let call = event()
            model.recordUsage(call)
            try executeSQL("ALTER TABLE api_usage RENAME TO unavailable_usage;", path: path)
            model.reload()

            #expect(model.usage == [call])
            #expect(model.usageLoadFailed)

            try executeSQL("ALTER TABLE unavailable_usage RENAME TO api_usage;", path: path)
            model.savePendingUsage()
            #expect(model.usage == [call])
            #expect(!model.usageLoadFailed)
        }
    }

    private func withModel(_ body: (AppModel, String) throws -> Void) throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("wispad-usage-consistency-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        var dependencies = AppDependencies()
        dependencies.copyText = { _ in }
        dependencies.loadKey = { _ in nil }
        dependencies.refreshKeys = { false }
        dependencies.requestMicrophone = { false }
        let model = try AppModel(supportDirectory: directory, settings: AppSettings(), dependencies: dependencies)
        model.overlay.displaysPanel = false
        try body(model, directory.appendingPathComponent("wispad.sqlite").path)
    }

    private func executeSQL(_ sql: String, path: String) throws {
        var database: OpaquePointer?
        guard sqlite3_open(path, &database) == SQLITE_OK else {
            sqlite3_close(database)
            throw StoreError.message("Ouverture de la base fictive impossible")
        }
        defer { sqlite3_close(database) }
        guard sqlite3_exec(database, sql, nil, nil, nil) == SQLITE_OK else {
            throw StoreError.message("Mutation de la base fictive impossible")
        }
    }
}
