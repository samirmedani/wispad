import Foundation
import Testing
@testable import WispadCore

/// Ce que la synchro demande au stockage. Un serveur a été arrêté parce qu'il relisait 2 172 fichiers chaque minute.
struct SyncLoadTests {
    enum Storage: CaseIterable, Sendable {
        case webdav, s3, folder

        func make() throws -> any CountedStorage {
            switch self {
            case .webdav: FakeWebDAV(key: key)
            case .s3: FakeS3(key: key)
            case .folder: try CountedFolder(key: key)
            }
        }
    }

    private static let key = SyncKey.generate()
    private let clock = ManualClock()
    private let mac = DeviceIdentity(deviceId: "mac", deviceName: "Mac", platform: .macos)

    private func vault(_ storage: any CountedStorage) -> SyncVault {
        SyncVault(key: Self.key, transport: storage.transport, now: { [clock] in clock.now })
    }

    private func dictation(_ id: String, _ text: String = "Arroser les tomates.") -> DictationRecord {
        DictationRecord(id: id, finalText: text, rawText: text, durationSeconds: 1, wordCount: 3, provider: "xai", model: "essai", insertionStatus: "inserted")
    }

    /// Lots d'un appareil : un appel d'API chacun.
    private static func lots(of device: String, _ range: ClosedRange<Int>) throws -> [String: Data] {
        try range.reduce(into: [:]) { files, sequence in
            let delta = SyncDelta(deviceId: device, deviceName: device, devicePlatform: "macos", sequence: sequence, createdAt: 1,
                                  apiCalls: [SyncApiCall(id: "\(device)-\(sequence)", createdAt: 1, api: "xai.stt.stream", model: "essai")])
            let path = WispadSyncEngine.deltaPath(deviceId: device, sequence: sequence)
            files[path] = try key.seal(JSONEncoder().encode(delta), relativePath: path)
        }
    }

    private static let bigVault = Result {
        try lots(of: "bureau", 1...1_200).merging(lots(of: "portable", 1...800)) { $1 }
            .merging([WispadSyncEngine.manifestPath: JSONEncoder().encode(SyncManifest(vaultId: key.vaultID))]) { $1 }
    }

    @Test(arguments: Storage.allCases)
    func aQuietPassAsksOnlyForTheNextLotOfEachDevice(_ kind: Storage) async throws {
        let storage = try kind.make()
        try storage.seed(Self.bigVault.get())
        let store = try HistoryStore(path: ":memory:")
        let vault = vault(storage)

        // Premier contact : tout est lu une fois, et la liste de chaque appareil demandée une fois, pour voir un trou.
        let first = try await vault.sync(store: store, device: mac)
        #expect(first.pulledAPICalls == 2_000 && first.waitingPeers == 0)
        let lists = storage.requests.filter { $0.hasPrefix("LIST") }
        #expect(lists == ["LIST devices", "LIST devices/bureau", "LIST devices/portable"])

        storage.forgetRequests()
        clock.advance(minutes: 5)
        _ = try await vault.sync(store: store, device: mac)
        #expect(storage.requests == ["LIST devices", "GET devices/bureau/001201.wsp.enc", "GET devices/portable/000801.wsp.enc"])
        #expect(storage.listedLines <= 3)

        // Une journée au repos : une liste par appareil, pas une de plus.
        storage.forgetRequests()
        for _ in 0..<96 {
            clock.advance(minutes: 15)
            _ = try await vault.sync(store: store, device: mac)
        }
        #expect(storage.requests.filter { $0.hasPrefix("LIST devices/") }.count == 2)
        #expect(storage.requests.filter { $0 == "GET manifest.json" }.count == 4)
        #expect(storage.requests.count == 294)
    }

    /// Le même coffre sous une 0.9.11, qui ne notait ni liste ni trou : rien n'est relu ni renvoyé.
    @Test func anUpdatedAppStartsFromWhereThePreviousOneStopped() async throws {
        let server = FakeWebDAV(key: Self.key)
        server.seed(try Self.bigVault.get().merging(Self.lots(of: "mac", 1...172)) { $1 })
        let store = try HistoryStore(path: ":memory:")
        try store.execute("""
            INSERT INTO sync_peers (device_id, last_sequence, updated_at, received_through)
            VALUES ('bureau', 1200, 1, 1200), ('portable', 799, 1, 799), ('mac', 172, 1, 0);
            """)
        try store.resumeSync(in: HistoryStore.SyncBinding(vault: Self.key.vaultID, place: ""), settingsAt: nil)
        for index in 0..<1_100 { try store.insertUsage(UsageEvent(id: "attente-\(index)", api: .xaiStreaming, model: "essai", costUSD: nil)) }
        let report = try await vault(server).sync(store: store, device: mac)
        #expect(report.pulledAPICalls == 1 && report.pushedAPICalls == 1_100 && report.pushedSequence == 175)
        #expect(try store.pendingSyncCount() == 0)
        #expect(server.files.count == 2_176)
        #expect(server.requests.filter { !$0.hasPrefix("MKCOL") } == [
            // Le lot 1 de ce Mac est là : c'est bien le coffre où il a commencé.
            "GET manifest.json", "GET devices/mac/000001.wsp.enc", "LIST devices",
            "GET devices/bureau/001201.wsp.enc", "LIST devices/bureau",
            "GET devices/portable/000800.wsp.enc", "GET devices/portable/000801.wsp.enc", "LIST devices/portable",
            "GET devices/mac/000173.wsp.enc", "PUT devices/mac/000173.wsp.enc",
            "GET devices/mac/000174.wsp.enc", "PUT devices/mac/000174.wsp.enc",
            "GET devices/mac/000175.wsp.enc", "PUT devices/mac/000175.wsp.enc",
        ])
    }

    @Test func foldersAreMadeOnceAndAgainOnlyIfTheyVanish() async throws {
        let server = FakeWebDAV(key: Self.key)
        let store = try HistoryStore(path: ":memory:")
        let vault = vault(server)
        for id in ["un", "deux", "trois"] {
            try store.insert(dictation(id))
            _ = try await vault.sync(store: store, device: mac)
        }
        #expect(server.requests.filter { $0.hasPrefix("MKCOL") } == ["MKCOL ", "MKCOL devices", "MKCOL devices/mac"])
        server.erase("devices/mac")
        try store.insert(dictation("quatre"))
        _ = try await vault.sync(store: store, device: mac)
        #expect(server.files.keys.contains("devices/mac/000004.wsp.enc"))
        #expect(try store.pendingSyncCount() == 0)
    }

    /// Le serveur a rangé le lot, sa réponse s'est perdue : un autre appareil l'a peut-être déjà lu, il ne doit plus changer.
    @Test func aLotWhoseAnswerWasLostIsNeverRewritten() async throws {
        let server = FakeWebDAV(key: Self.key)
        let store = try HistoryStore(path: ":memory:"), other = try HistoryStore(path: ":memory:")
        let vault = vault(server)
        try store.insert(dictation("premiere"))
        server.trouble { $0.httpMethod == "PUT" && $0.url!.path.contains("000001") ? .lostAnswer : nil }
        await #expect(throws: SyncInterrupted.self) { _ = try await vault.sync(store: store, device: mac) }
        server.trouble(nil)
        let desk = DeviceIdentity(deviceId: "bureau", deviceName: "Bureau", platform: .macos)
        _ = try await WispadSyncEngine.sync(store: other, device: desk, key: Self.key, transport: server.transport)
        let sent = server.files["devices/mac/000001.wsp.enc"]

        try store.insert(dictation("seconde"))
        let report = try await vault.sync(store: store, device: mac)
        #expect(server.files["devices/mac/000001.wsp.enc"] == sent)
        // La première est déjà dans le coffre : seule la seconde part.
        #expect(report.pushedSequence == 2 && report.pushedDictations == 1)
        _ = try await WispadSyncEngine.sync(store: other, device: desk, key: Self.key, transport: server.transport)
        #expect(Set(try other.dictations().map(\.id)) == ["premiere", "seconde"])
    }

    /// Base perdue, ou restaurée d'une copie ancienne : ce que ce Mac avait envoyé revient, et la suite se numérote après.
    @Test(arguments: [false, true])
    func aRestoredDatabaseReadsBackWhatItHadSent(fromCopy: Bool) async throws {
        let server = FakeWebDAV(key: Self.key)
        let copy = FileManager.default.temporaryDirectory.appendingPathComponent("wispad-copie-\(UUID().uuidString).sqlite").path
        defer { for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: copy + suffix) } }
        do {
            let store = try HistoryStore(path: ":memory:"), vault = vault(server)
            for index in 1...4 {
                try store.insert(dictation("d\(index)"))
                _ = try await vault.sync(store: store, device: mac)
                if fromCopy, index == 2 { try store.execute("VACUUM INTO '\(copy)';") }
            }
        }
        let restored = try HistoryStore(path: fromCopy ? copy : ":memory:")
        #expect(try restored.dictations().count == (fromCopy ? 2 : 0))
        try restored.insert(dictation("apres"))
        let before = server.files
        let report = try await vault(server).sync(store: restored, device: mac)
        #expect(Set(try restored.dictations().map(\.id)) == ["d1", "d2", "d3", "d4", "apres"])
        #expect(report.pushedSequence == 5 && report.pushedDictations == 1)
        #expect(before.allSatisfy { server.files[$0.key] == $0.value })
    }

    @Test func aHoleIsSeenOnceADayAndStaysKnown() async throws {
        let server = FakeWebDAV(key: Self.key)
        var files = try Self.lots(of: "bureau", 1...5)
        server.seed(files)
        let store = try HistoryStore(path: ":memory:")
        let vault = vault(server)
        #expect(try await vault.sync(store: store, device: mac).waitingPeers == 0)

        files.merge(try Self.lots(of: "bureau", 7...9)) { $1 }
        server.seed(files)
        clock.advance(minutes: 5)
        #expect(try await vault.sync(store: store, device: mac).waitingPeers == 0)
        clock.advance(minutes: 24 * 60)
        #expect(try await vault.sync(store: store, device: mac).waitingPeers == 1)
        clock.advance(minutes: 5)
        #expect(try await vault.sync(store: store, device: mac).waitingPeers == 1)

        files.merge(try Self.lots(of: "bureau", 6...6)) { $1 }
        server.seed(files)
        clock.advance(minutes: 5)
        let filled = try await vault.sync(store: store, device: mac)
        #expect(filled.pulledAPICalls == 4 && filled.waitingPeers == 0)
    }

    /// Session d'un portail expirée : l'envoi est redirigé vers sa page de connexion, qui répond 200.
    @Test func anUploadAnsweredByALoginPageIsNotSent() async throws {
        let server = FakeWebDAV(key: Self.key)
        let store = try HistoryStore(path: ":memory:")
        let vault = vault(server)
        try store.insert(dictation("un"))
        server.trouble { $0.httpMethod == "PUT" && $0.url!.path.contains("devices") ? .portal : nil }
        await #expect(throws: SyncInterrupted.self) { _ = try await vault.sync(store: store, device: mac) }
        #expect(try store.pendingSyncCount() == 1)
    }

    /// Un relais devant le serveur peut annoncer d'autres chemins que ceux demandés : la liste restait vide, sans erreur.
    @Test func listsAreReadBehindARelayThatRenamesPaths() async throws {
        let server = FakeWebDAV(key: Self.key)
        server.announcedRoot = "/interne/x"
        server.seed(try Self.lots(of: "bureau", 1...2))
        let entries = try await server.transport.entries(in: "devices/bureau", after: nil)
        #expect(entries.map(\.name).sorted() == ["000001.wsp.enc", "000002.wsp.enc"])
        #expect(try await server.transport.entries(in: "devices", after: nil) == [SyncEntry(name: "bureau", isFolder: true)])
        #expect(try await server.transport.entries(in: "absent", after: nil).isEmpty)
    }

    /// Partage réseau dont le serveur a disparu : l'appel ne répond plus, la synchro le dit au lieu de rester « en cours ».
    @Test func aFrozenShareIsSaidInsteadOfWaitingForever() async throws {
        let queue = BlockingQueue(label: "wispad.essai.partage"), server = DispatchSemaphore(value: 0)
        await #expect(throws: BlockingQueue.Overdue.self) { try await queue.run(within: 0.05) { server.wait() } }
        // Le serveur revient : l'appel abandonné finit, et le suivant passe après lui.
        server.signal()
        #expect(try await queue.run(within: 60) { "lu" } == "lu")
    }
}
