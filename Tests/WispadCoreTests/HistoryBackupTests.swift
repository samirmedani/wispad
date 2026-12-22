import Foundation
import Testing
@testable import WispadCore

/// Copie saine de la base, et ouverture malgré une base abîmée.
struct HistoryBackupTests {
    private let baseline = HistoryStoreFixture.baseline

    private func fill(_ store: HistoryStore, _ range: Range<Int>, at start: Double = 0) throws {
        for index in range {
            var record = HistoryStoreFixture.record("d\(index)", at: start + Double(index))
            record.finalText = String(repeating: "Rang numéro \(index) du potager inventé. ", count: 10)
            record.rawText = record.finalText
            try store.insert(record)
        }
    }

    private func withBase(_ body: (HistoryBackup, String) throws -> Void) throws {
        try HistoryStoreFixture.withDatabase { path in try body(HistoryBackup(database: URL(fileURLWithPath: path)), path) }
    }

    /// Recouvre une page de la base, app fermée.
    private func damage(_ path: String, pageAt offset: Int) throws {
        let file = try FileHandle(forWritingTo: URL(fileURLWithPath: path))
        try file.seek(toOffset: UInt64(offset / 4_096 * 4_096))
        try file.write(contentsOf: Data(repeating: 0xA5, count: 4_096))
        try file.close()
    }

    private func losePage(holding text: String, in path: String) throws {
        let content = try Data(contentsOf: URL(fileURLWithPath: path))
        try damage(path, pageAt: try #require(content.range(of: Data(text.utf8))).lowerBound)
    }

    private func rootPage(of name: String, in path: String) throws -> Int {
        try #require(try SQLiteFile(path).strings("SELECT rootpage FROM sqlite_master WHERE name = '\(name)';")?.first.flatMap(Int.init))
    }

    private func outbox(_ store: HistoryStore, _ type: String) throws -> [String] {
        try store.query("SELECT entity_id FROM sync_outbox WHERE entity_type = '\(type)';") { store.column(0, $0) }
    }

    private func names(beside path: String) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: (path as NSString).deletingLastPathComponent).sorted()
    }

    @Test func theBaseIsCopiedBeforeItEvolvesThenEveryWeek() throws {
        try withBase { backup, path in
            #expect(!backup.isDueBeforeOpening, "première installation : rien à copier")
            do { try fill(backup.open().store, 0..<20) }
            // Base laissée par une version qui ne notait pas son évolution.
            #expect(try SQLiteFile(path).execute("PRAGMA user_version = 0;") == 0)
            #expect(backup.isDueBeforeOpening)
            let now = Date()
            try backup.make(now: now)
            #expect(try FileManager.default.attributesOfItem(atPath: backup.copy.path)[.posixPermissions] as? Int == 0o600)

            let store = try backup.open().store
            #expect(!backup.isDueBeforeOpening)
            #expect(try HistoryStore(opening: backup.copy.path).schemaVersion() == 0, "copiée avant d'évoluer")
            #expect(!backup.isDue(for: store, now: now.addingTimeInterval(6 * 86_400)))
            #expect(backup.isDue(for: store, now: now.addingTimeInterval(8 * 86_400)))
            // Une dictée supprimée ne reste pas dans la copie.
            try store.deleteDictation(id: "d3")
            #expect(backup.isDue(for: store))
            try backup.make()
            #expect(!backup.isDue(for: store))
            #expect(try HistoryStore(opening: backup.copy.path).dictations().count == 19)
            #expect(try names(beside: path).filter { $0.hasSuffix(".sqlite") } == ["history.copie.sqlite", "history.sqlite"])
        }
    }

    @Test func aLargeCopyStaysOutOfTimeMachine() throws {
        try withBase { backup, _ in
            var backup = backup
            try fill(backup.open().store, 0..<5)
            func excluded() throws -> Bool? {
                // Relu sur le disque : une URL garde ses valeurs en mémoire.
                try URL(fileURLWithPath: backup.copy.path).resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup
            }
            try backup.make()
            #expect(try excluded() == false)
            backup.backedUpSize = 1_000
            try backup.make()
            #expect(try excluded() == true)
        }
    }

    @Test func aDamagedIndexIsRepairedWithoutLosingAnything() throws {
        try withBase { backup, path in
            do { try fill(backup.open().store, 0..<300) }
            try damage(path, pageAt: (try rootPage(of: "dictations_created", in: path) - 1) * 4_096)
            let opened = try backup.open()
            #expect(opened.rescue == .repaired)
            #expect(try opened.store.dictations().count == 300)
            #expect(backup.asides.count == 1)
            #expect(try backup.open().rescue == nil, "réparée une fois")
        }
    }

    /// Ce qui se lit encore dans la base abîmée l'emporte ; la copie comble le trou.
    @Test func aLostPageIsFilledFromTheCopy() throws {
        try withBase { backup, path in
            do {
                let store = try backup.open().store
                try fill(store, 0..<300)
                try backup.make(now: baseline.addingTimeInterval(1_000))
                try fill(store, 300..<320, at: 2_000)
                try store.updateTranscript(id: "d7", finalText: "Corrigé après la copie.", rawText: "corrigé après la copie", wordCount: 4)
                try store.addTerm("Tomatier", origin: .user)
                try store.deleteDictation(id: "d5")
            }
            try losePage(holding: "Rang numéro 100 ", in: path)
            #expect(throws: StoreError.self, "abîmée, elle ne remplace pas sa copie") { try backup.make() }

            let opened = try backup.open()
            #expect(opened.rescue == .partial)
            let dictations = try opened.store.dictations()
            #expect(Set(dictations.map(\.id)) == Set((0..<320).map { "d\($0)" }).subtracting(["d5"]))
            #expect(dictations.first { $0.id == "d7" }?.finalText == "Corrigé après la copie.")
            #expect(try opened.store.dictionary().map(\.term) == ["Tomatier"])
            #expect(try opened.store.isSound())
        }
    }

    /// Première ouverture de la 1.0 sur une base déjà abîmée : aucune copie n'existe encore.
    @Test func aLostPageOnlyCostsItsOwnDictationsWithoutACopy() throws {
        try withBase { backup, path in
            do {
                let store = try backup.open().store
                try fill(store, 0..<300)
                for index in 0..<1_200 { try store.insertUsage(HistoryStoreFixture.call("a\(index)", at: Double(index))) }
            }
            // Une évolution de la 1.0 qui reste à faire.
            #expect(try SQLiteFile(path).execute("""
                PRAGMA user_version = 0;
                DELETE FROM app_metadata WHERE key = 'retired_meetings_v1';
                INSERT INTO sync_outbox (entity_type, entity_id) VALUES ('meeting', 'm1');
                """) == 0)
            try losePage(holding: "Rang numéro 100 ", in: path)
            let opened = try backup.open()
            #expect(opened.rescue == .partial)
            #expect(try outbox(opened.store, "meeting").isEmpty, "les lignes reprises évoluent aussi")
            let kept = Set(try opened.store.dictations().map(\.id))
            #expect(!kept.contains("d100") && kept.count >= 290, "\(kept.count) dictées reprises")
            #expect(try opened.store.usageEvents().count == 1_200)
            #expect(try opened.store.isSound())
        }
    }

    /// Sans la liste de ce qui restait à envoyer, tout repart : le coffre reconnaît ce qu'il a déjà.
    @Test func aLostOutboxSendsEverythingAgain() throws {
        try withBase { backup, path in
            do {
                let store = try backup.open().store
                try fill(store, 0..<50)
                try store.execute("DELETE FROM sync_outbox;")
            }
            try damage(path, pageAt: (try rootPage(of: "sync_outbox", in: path) - 1) * 4_096)
            let store = try backup.open().store
            #expect(try store.dictations().count == 50 && outbox(store, "dictation").count == 50)
        }
    }

    @Test func anUnreadableBaseRestartsFromItsCopy() throws {
        try withBase { backup, path in
            let copied = baseline.addingTimeInterval(1_000)
            do {
                let store = try backup.open().store
                try fill(store, 0..<20)
                try backup.make(now: copied)
                try fill(store, 20..<25, at: 2_000)
            }
            try Data(repeating: 0x5A, count: 100_000).write(to: URL(fileURLWithPath: path))
            let opened = try backup.open()
            #expect(opened.rescue == .restored(copied))
            #expect(try opened.store.dictations().count == 20)
        }
    }

    @Test func wispadStartsEmptyWhenNothingCanBeRead() throws {
        try withBase { backup, path in
            let garbage = Data(repeating: 0x5A, count: 100_000)
            func breakAgain() throws { try garbage.write(to: URL(fileURLWithPath: path)) }
            try breakAgain()
            do {
                let opened = try backup.open()
                #expect(opened.rescue == .empty)
                #expect(try opened.store.dictations().isEmpty)
                try fill(opened.store, 0..<1)
            }
            #expect(try backup.asides.map { try Data(contentsOf: $0) } == [garbage])
            // Gardée un mois, sauf si elle porte encore un texte supprimé.
            let now = Date()
            backup.clean(now: now.addingTimeInterval(29 * 86_400))
            backup.clean(deleted: now.addingTimeInterval(60))
            #expect(backup.asides.count == 1)
            backup.clean(deleted: baseline)
            #expect(backup.asides.isEmpty)
            try breakAgain()
            _ = try backup.open()
            #expect(backup.asides.count == 1)
            backup.clean(now: now.addingTimeInterval(31 * 86_400))
            #expect(backup.asides.isEmpty)
            // Tout l'historique supprimé : la copie aussi.
            try backup.make()
            backup.clean(everything: true)
            #expect(backup.date == nil)
        }
    }

    /// Disque plein, dossier protégé : la base abîmée reste à sa place, à réessayer plus tard.
    @Test func aRescueThatCannotBeWrittenLeavesTheBaseInPlace() throws {
        try withBase { backup, path in
            try Data(repeating: 0x5A, count: 10_000).write(to: URL(fileURLWithPath: path))
            let folder = (path as NSString).deletingLastPathComponent
            try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder)
            defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder) }
            #expect(throws: (any Error).self) { try backup.open() }
            #expect(try names(beside: path) == ["history.sqlite"])
        }
    }
}
