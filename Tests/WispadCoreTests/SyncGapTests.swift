import Foundation
import Testing
@testable import WispadCore

/// Un lot perdu, abîmé ou trop récent chez un autre appareil : dit, attendu, jamais un blocage sans sortie.
struct SyncGapTests {
    private static let key = SyncKey.generate()
    private let clock = ManualClock()
    private let mac = DeviceIdentity(deviceId: "mac", deviceName: "Mac", platform: .macos)
    private let day: Double = 24 * 60

    private func vault(_ server: FakeWebDAV) -> SyncVault { SyncVault(key: Self.key, transport: server.transport, now: { [clock] in clock.now }) }

    /// Une dictée par lot : « b3 » dans le lot 3 de l'appareil « bureau ».
    private func lots(_ sequences: [Int], version: Int = 1) throws -> [String: Data] {
        try Dictionary(uniqueKeysWithValues: sequences.map { sequence in
            let path = WispadSyncEngine.deltaPath(deviceId: "bureau", sequence: sequence)
            let dictation = SyncDictation(id: "b\(sequence)", createdAt: Double(sequence), updatedAt: Double(sequence), finalText: "Arroser les tomates.",
                                          rawText: "", durationSeconds: 1, wordCount: 3, provider: "xai", model: "essai", insertionStatus: "inserted",
                                          sourceDeviceId: "bureau", sourceDeviceName: "PC Bureau", sourceDevicePlatform: "windows")
            let delta = SyncDelta(version: version, deviceId: "bureau", deviceName: "PC Bureau", devicePlatform: "windows", sequence: sequence,
                                  dictations: [dictation])
            return (path, try Self.key.seal(JSONEncoder().encode(delta), relativePath: path))
        })
    }

    private func received(_ store: HistoryStore) throws -> [Int] {
        try store.dictations().compactMap { Int($0.id.dropFirst()) }.sorted()
    }

    /// Ce qui suivait un lot effacé du stockage n'arrivait plus jamais.
    @Test func whatFollowsALostLotIsReceivedAfterADay() async throws {
        let server = FakeWebDAV(key: Self.key), store = try HistoryStore(path: ":memory:")
        var files = try lots([1, 2, 4, 5, 8])
        server.seed(files)
        var report = try await vault(server).sync(store: store, device: mac)
        #expect(try received(store) == [1, 2])
        #expect(report.gaps == [SyncGap(kind: .missing, device: "PC Bureau")] && report.waitingPeers == 1)

        // Une relance ne remet pas l'attente à zéro.
        clock.advance(minutes: day - 1)
        report = try await vault(server).sync(store: store, device: mac)
        #expect(try received(store) == [1, 2] && report.waitingPeers == 1)
        clock.advance(minutes: 1)
        report = try await vault(server).sync(store: store, device: mac)
        #expect(try received(store) == [1, 2, 4, 5, 8])
        #expect(report.gaps == [SyncGap(kind: .skipped, device: "PC Bureau")] && report.waitingPeers == 0)

        // La suite arrive normalement, sans liste. Le retardataire est reçu à la vérification du jour.
        files.merge(try lots([3, 9])) { $1 }
        server.seed(files)
        server.forgetRequests()
        clock.advance(minutes: 5)
        _ = try await vault(server).sync(store: store, device: mac)
        #expect(try received(store) == [1, 2, 4, 5, 8, 9])
        #expect(!server.requests.contains("LIST devices/bureau"))
        clock.advance(minutes: day)
        report = try await vault(server).sync(store: store, device: mac)
        #expect(try received(store) == [1, 2, 3, 4, 5, 8, 9])
        #expect(report.gaps.map(\.kind) == [.skipped], "les lots 6 et 7 manquent encore")
        files.merge(try lots([6, 7])) { $1 }
        server.seed(files)
        clock.advance(minutes: day)
        #expect(try await vault(server).sync(store: store, device: mac).gaps.isEmpty)
        #expect(try received(store) == Array(1...9))
    }

    /// Un lot tardif ne défait rien : ce qui a été supprimé ou réécrit depuis le reste.
    @Test func aLateLotUndoesNothing() async throws {
        let server = FakeWebDAV(key: Self.key), store = try HistoryStore(path: ":memory:")
        var files = try lots([1, 3])
        server.seed(files)
        for _ in 0..<2 { _ = try await vault(server).sync(store: store, device: mac); clock.advance(minutes: day) }
        #expect(try received(store) == [1, 3])
        // Supprimée ici depuis : reçue par un autre chemin, elle ne doit pas revenir.
        try store.insert(DictationRecord(id: "b2", finalText: "Arroser les tomates.", rawText: "", durationSeconds: 1, wordCount: 3,
                                         provider: "xai", model: "essai", insertionStatus: "inserted"))
        try store.deleteDictation(id: "b2")
        files.merge(try lots([2])) { $1 }
        server.seed(files)
        #expect(try await vault(server).sync(store: store, device: mac).gaps.isEmpty)
        #expect(try received(store) == [1, 3])
    }

    @Test func aDamagedLotIsLeftBehindAfterADayAndReadOnceRepaired() async throws {
        let server = FakeWebDAV(key: Self.key), store = try HistoryStore(path: ":memory:")
        var files = try lots([1, 2, 3])
        let damaged = WispadSyncEngine.deltaPath(deviceId: "bureau", sequence: 2)
        files[damaged] = Data("à moitié écrit".utf8)
        server.seed(files)
        #expect(try await vault(server).sync(store: store, device: mac).waitingPeers == 1)
        #expect(try received(store) == [1])
        clock.advance(minutes: day)
        #expect(try await vault(server).sync(store: store, device: mac).gaps.map(\.kind) == [.skipped])
        #expect(try received(store) == [1, 3])
        files.merge(try lots([2])) { $1 }
        server.seed(files)
        clock.advance(minutes: day)
        #expect(try await vault(server).sync(store: store, device: mac).gaps.isEmpty)
        #expect(try received(store) == [1, 2, 3])
    }

    /// Le passer ferait perdre pour toujours ce que cette version ne sait pas lire.
    @Test func aLotFromANewerVersionWaitsForTheUpdateHoweverLong() async throws {
        let server = FakeWebDAV(key: Self.key), store = try HistoryStore(path: ":memory:")
        var files = try lots([1, 3])
        // Format à venir : la version se lit, le reste non.
        let path = WispadSyncEngine.deltaPath(deviceId: "bureau", sequence: 2)
        files[path] = try Self.key.seal(Data(#"{"version":2,"contenu":"inconnu"}"#.utf8), relativePath: path)
        server.seed(files)
        for _ in 0..<4 {
            let report = try await vault(server).sync(store: store, device: mac)
            #expect(report.gaps == [SyncGap(kind: .newerVersion, device: "PC Bureau")] && report.waitingPeers == 1)
            #expect(try received(store) == [1])
            clock.advance(minutes: day)
        }
        files.merge(try lots([2], version: 2)) { $1 }
        server.seed(files)
        #expect(try await vault(server).sync(store: store, device: mac).gaps.map(\.kind) == [.newerVersion])
        files.merge(try lots([2])) { $1 }
        server.seed(files)
        #expect(try await vault(server).sync(store: store, device: mac).gaps.isEmpty)
        #expect(try received(store) == [1, 2, 3])
    }
}
