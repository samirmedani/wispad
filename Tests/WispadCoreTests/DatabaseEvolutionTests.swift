import Foundation
import Testing
@testable import WispadCore

/// Ce qu'une mise à jour change dans la base, et ce qu'une version 0.9.11 réinstallée en fait.
struct DatabaseEvolutionTests {
    /// Ce que la 0.9.11 exécute à l'ouverture d'une base sans index, à l'identique.
    private static let indexOf0911 = """
        CREATE VIRTUAL TABLE IF NOT EXISTS dictations_fts USING fts5(
            id UNINDEXED,
            final_text,
            raw_text,
            alternative_text,
            tokenize='unicode61 remove_diacritics 2'
        );
        DELETE FROM dictations_fts;
        INSERT INTO dictations_fts (id, final_text, raw_text, alternative_text)
        SELECT id, final_text, raw_text, alternative_text FROM dictations;
        INSERT OR IGNORE INTO app_metadata (key, value) VALUES ('dictations_fts_v1', '1');
        """

    private func fill(_ store: HistoryStore, _ range: Range<Int>) throws {
        for index in range {
            var record = HistoryStoreFixture.record("d\(index)", at: Double(index))
            record.finalText = String(repeating: "Arroser le rang numéro \(index) du potager inventé. ", count: 10)
            record.rawText = record.finalText
            try store.insert(record)
        }
    }

    @Test func theUnusedSearchIndexGoesAwayAndItsSpaceComesBackOnce() throws {
        try HistoryStoreFixture.withDatabase { path in
            try fill(HistoryStore(path: path), 0..<300)
            let file = try SQLiteFile(path)
            #expect(file.execute(Self.indexOf0911) == 0)
            #expect(file.execute("PRAGMA wal_checkpoint(TRUNCATE);") == 0)
            let before = HistoryStoreFixture.size(path)

            let store = try HistoryStore(path: path)
            #expect(file.strings("SELECT name FROM sqlite_master WHERE name LIKE 'dictations_fts%';") == [])
            #expect(file.strings("SELECT key FROM app_metadata WHERE key = 'dictations_fts_v1';") == [])
            try store.compactIfNeeded()
            let after = HistoryStoreFixture.size(path)
            #expect(after < before * 3 / 4, "\(before) puis \(after)")
            #expect(try store.dictations().count == 300)
            #expect(try store.metadata("compact_pending") == nil, "une seule fois")
        }
    }

    /// Retour arrière : la 0.9.11 remet son index, y retrouve toutes les dictées, et la mise à jour suivante le retire encore.
    @Test func version0911CanStillOpenTheDatabase() throws {
        try HistoryStoreFixture.withDatabase { path in
            let file = try SQLiteFile(path)
            do {
                let store = try HistoryStore(path: path)
                try fill(store, 0..<20)
            }
            #expect(file.execute(Self.indexOf0911) == 0)
            #expect(file.strings("SELECT id FROM dictations_fts WHERE dictations_fts MATCH '\"12\"*';") == ["d12"])
            // Une dictée écrite par la 0.9.11, avec son index.
            #expect(file.execute("""
                INSERT INTO dictations (id, created_at, final_text, raw_text, duration_seconds, word_count, provider, model,
                    target_app, target_bundle, usage_category, insertion_status, audio_path, audio_expires_at, alternative_text,
                    source_device_id, source_device_name, source_device_platform, updated_at)
                VALUES ('vieille', 1800000000, 'Semer des radis.', 'semer des radis', 2, 3, 'xai', 'essai', NULL, NULL, NULL,
                    'inserted', NULL, NULL, NULL, NULL, NULL, NULL, 1800000000);
                DELETE FROM dictations_fts WHERE id = 'vieille';
                INSERT INTO dictations_fts (id, final_text, raw_text, alternative_text) VALUES ('vieille', 'Semer des radis.', 'semer des radis', NULL);
                """) == 0)
            let store = try HistoryStore(path: path)
            #expect(try store.dictations().count == 21)
            #expect(try !store.hasTable("dictations_fts"))
            try store.deleteDictation(id: "vieille")
        }
    }
}
