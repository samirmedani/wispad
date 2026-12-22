import Foundation
import SQLite3
import XCTest
@testable import WispadCore

/// Ce qu'un appel de secours garde : le service qu'il remplace, l'étape et la raison. Jamais inventé.
final class APIFallbackTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_791_028_800)

    private func event(
        id: String = UUID().uuidString,
        from: UsageAPI = .xaiStreaming,
        to: UsageAPI = .openAIFile,
        stage: FallbackStage = .transcription,
        reason: FallbackReason = .requestFailed,
        succeeded: Bool = true,
        at date: Date? = nil
    ) -> UsageEvent {
        UsageEvent(
            id: id, createdAt: date ?? now, api: to, model: "test-model", costUSD: 0,
            succeeded: succeeded,
            fallback: APIFallback(fromAPI: from, stage: stage, reason: reason)
        )
    }

    func testTranscriptionFactoryRetainsFallbackMetadata() {
        let metadata = APIFallback(fromAPI: .xaiStreaming, stage: .transcription, reason: .requestFailed)
        let event = UsageEvent.transcription(
            provider: .openAI, streaming: false, model: "test-model", audioSeconds: 2, fallback: metadata
        )
        XCTAssertEqual(event.fallback, metadata)
        XCTAssertEqual(event.api, .openAIFile)
    }

    func testStoreRoundTripsSuccessfulAndFailedFallbacksWithoutInventingMetadata() throws {
        try withTemporaryDatabase { path in
            var store: HistoryStore? = try HistoryStore(path: path)
            let calls = [
                event(),
                event(from: .deepSeekCleanup, to: .xaiCleanup, stage: .correction, reason: .servicePaused, succeeded: false),
                UsageEvent(createdAt: now, api: .xaiFile, model: "test-model", costUSD: nil)
            ]
            for call in calls { try store!.insertUsage(call) }
            store = nil
            let reopened = try HistoryStore(path: path)
            let loaded = try reopened.usageEvents()
            XCTAssertEqual(loaded.count, calls.count)
            for call in calls { XCTAssertEqual(loaded.first { $0.id == call.id }, call) }
        }
    }

    func testOldDatabaseMigrationPreservesRecordsAndUsageOnRepeatedOpen() throws {
        try withTemporaryDatabase { path in
            try executeSQL(
                """
                CREATE TABLE dictations (
                    id TEXT PRIMARY KEY, created_at REAL NOT NULL, final_text TEXT NOT NULL,
                    raw_text TEXT NOT NULL, duration_seconds REAL NOT NULL, word_count INTEGER NOT NULL,
                    provider TEXT NOT NULL, model TEXT NOT NULL, target_app TEXT, target_bundle TEXT,
                    usage_category TEXT, insertion_status TEXT NOT NULL, audio_path TEXT, audio_expires_at REAL
                );
                INSERT INTO dictations VALUES ('old-record', 1700000000, 'Texte de test.', 'Texte de test.',
                    3, 3, 'xai', 'test-model', NULL, NULL, NULL, 'inserted', NULL, NULL);
                CREATE TABLE api_usage (
                    id TEXT PRIMARY KEY, created_at REAL NOT NULL, api TEXT NOT NULL, model TEXT NOT NULL,
                    audio_seconds REAL NOT NULL, input_tokens INTEGER NOT NULL, cached_tokens INTEGER NOT NULL,
                    output_tokens INTEGER NOT NULL, cost_usd REAL, latency_ms INTEGER NOT NULL, succeeded INTEGER NOT NULL
                );
                INSERT INTO api_usage VALUES ('old-usage', 1700000000, 'openai.stt.file', 'test-model',
                    3, 0, 0, 0, 0.012, 325, 1);
                """, at: path
            )
            var migrated: HistoryStore? = try HistoryStore(path: path)
            let records = try migrated!.dictations()
            XCTAssertEqual(records.count, 1)
            XCTAssertEqual(records.first?.id, "old-record")
            XCTAssertEqual(records.first?.finalText, "Texte de test.")
            let oldCalls = try migrated!.usageEvents()
            XCTAssertEqual(oldCalls.count, 1)
            XCTAssertNil(oldCalls.first?.fallback)
            XCTAssertEqual(oldCalls.first?.costUSD, 0.012)
            XCTAssertEqual(oldCalls.first?.latencyMs, 325)
            let newCall = event()
            try migrated!.insertUsage(newCall)
            migrated = nil
            for _ in 0..<2 {
                let reopened = try HistoryStore(path: path)
                XCTAssertEqual(try reopened.dictations(), records)
                let calls = try reopened.usageEvents()
                XCTAssertEqual(calls.count, 2)
                XCTAssertEqual(calls.first { $0.id == "old-usage" }, oldCalls.first)
                XCTAssertEqual(calls.first { $0.id == newCall.id }, newCall)
            }
        }
    }

    func testPartialOrUnknownFallbackMetadataIsIgnored() throws {
        try withTemporaryDatabase { path in
            var store: HistoryStore? = try HistoryStore(path: path)
            try store!.insertUsage(event(id: "incomplete"))
            try store!.insertUsage(event(id: "unknown"))
            store = nil
            try executeSQL(
                """
                UPDATE api_usage SET fallback_reason = NULL WHERE id = 'incomplete';
                UPDATE api_usage SET fallback_stage = 'future-stage' WHERE id = 'unknown';
                """, at: path
            )
            let reopened = try HistoryStore(path: path)
            let calls = try reopened.usageEvents()
            XCTAssertEqual(calls.count, 2)
            XCTAssertTrue(calls.allSatisfy { $0.fallback == nil })
        }
    }

    private func withTemporaryDatabase(_ body: (String) throws -> Void) throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("wispad-fallback-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try body(directory.appendingPathComponent("history.sqlite").path)
    }

    private func executeSQL(_ sql: String, at path: String) throws {
        var database: OpaquePointer?
        guard sqlite3_open(path, &database) == SQLITE_OK else {
            sqlite3_close(database)
            throw StoreError.message("Création de la base de test impossible")
        }
        defer { sqlite3_close(database) }
        guard sqlite3_exec(database, sql, nil, nil, nil) == SQLITE_OK else {
            throw StoreError.message(String(cString: sqlite3_errmsg(database)))
        }
    }
}
