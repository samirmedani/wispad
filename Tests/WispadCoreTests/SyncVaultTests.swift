import Foundation
import Testing
@testable import WispadCore

/// L'état de la synchro (numéros, appareils connus, boîte d'envoi) appartient à un coffre.
struct SyncVaultTests {
    private let key = SyncKey.generate()
    private let mac = DeviceIdentity(deviceId: "mac", deviceName: "Mac", platform: .macos)
    private let desk = DeviceIdentity(deviceId: "bureau", deviceName: "Bureau", platform: .macos)

    private func dictation(_ id: String, at date: Date = Date()) -> DictationRecord {
        DictationRecord(id: id, createdAt: date, finalText: "Arroser les tomates.", rawText: "Arroser les tomates.", durationSeconds: 1,
                        wordCount: 3, provider: "xai", model: "essai", insertionStatus: "inserted")
    }

    /// Base remplie, déjà envoyée en plusieurs lots dans un premier coffre.
    private func synced(in server: FakeWebDAV, place: String = "premier") async throws -> HistoryStore {
        let store = try HistoryStore(path: ":memory:")
        let vault = SyncVault(key: key, transport: server.transport, place: place)
        for index in 1...4 {
            try store.insert(dictation("d\(index)"))
            _ = try await vault.sync(store: store, device: mac)
        }
        try store.addTerm("Yatofix")
        try store.rememberRefusal("mope")
        try store.insertUsage(UsageEvent(id: "appel", api: .xaiStreaming, model: "essai", costUSD: 0.1))
        try store.deleteDictation(id: "d4")
        _ = try await vault.sync(store: store, device: mac)
        #expect(try store.pendingSyncCount() == 0)
        #expect(server.files.keys.contains("devices/mac/000005.wsp.enc"))
        return store
    }

    /// Le Mac envoyait son lot 6 dans un coffre vide : l'autre appareil attendait le lot 1 pour toujours, sans erreur nulle
    /// part, et l'historique n'était jamais renvoyé.
    @Test(arguments: [true, false])
    func anotherVaultReceivesTheWholeHistoryFromItsFirstLot(sameKey: Bool) async throws {
        let store = try await synced(in: FakeWebDAV(key: self.key))
        let key = sameKey ? self.key : SyncKey.generate(), server = FakeWebDAV(key: key)
        try store.insert(dictation("d5"))
        let report = try await SyncVault(key: key, transport: server.transport, place: "second").sync(store: store, device: mac)
        #expect(report.pushedSequence == 1 && report.pushedDictations == 5)
        #expect(try store.pendingSyncCount() == 0)

        let other = try HistoryStore(path: ":memory:")
        try other.insert(dictation("d4", at: Date(timeIntervalSinceNow: -60)))
        _ = try await SyncVault(key: key, transport: server.transport, place: "second").sync(store: other, device: desk)
        #expect(Set(try other.dictations().map(\.id)) == ["d1", "d2", "d3", "d5"], "suppression comprise")
        #expect(try other.dictionary().map(\.term) == ["Yatofix"])
        #expect(try other.refusedTerms() == ["mope"])
        #expect(try other.usageEvents().map(\.id) == ["appel"])
    }

    /// Coffre déplacé avec ses fichiers (autre disque, nouveau nom de serveur) : relu, mais rien n'est renvoyé.
    @Test func aVaultMovedWithItsFilesSendsNothingAgain() async throws {
        let first = FakeWebDAV(key: key), moved = FakeWebDAV(key: key)
        let store = try await synced(in: first)
        moved.seed(first.files)
        let report = try await SyncVault(key: key, transport: moved.transport, place: "second").sync(store: store, device: mac)
        #expect(report.pushedDictations == 0 && report.pushedAPICalls == 0)
        #expect(first.files.allSatisfy { moved.files[$0.key] == $0.value })
        #expect(try store.dictations().count == 3)
    }

    /// Nouveau stockage injoignable, puis retour au premier : son état est intact, seul le neuf part.
    @Test func anUnreachableStorageChangesNothing() async throws {
        let server = FakeWebDAV(key: key)
        let store = try await synced(in: server)
        let down = FakeWebDAV(key: key)
        down.trouble { _ in .lostAnswer }
        await #expect(throws: SyncInterrupted.self) {
            _ = try await SyncVault(key: key, transport: down.transport, place: "second").sync(store: store, device: mac)
        }
        try store.insert(dictation("d5"))
        let report = try await SyncVault(key: key, transport: server.transport, place: "premier").sync(store: store, device: mac)
        #expect(report.pushedSequence == 6 && report.pushedDictations == 1)
    }

    /// Mise à jour depuis une version qui ne notait pas son coffre : le coffre configuré est le sien.
    @Test func theUpdateKeepsTheCurrentVault() async throws {
        let server = FakeWebDAV(key: key)
        let store = try await synced(in: server)
        try store.setMetadata("sync_vault", nil)
        try store.insert(dictation("d5"))
        let current = HistoryStore.SyncBinding(vault: key.vaultID, place: "premier")
        #expect(try store.resumeSync(in: current, settingsAt: nil)?.isSame(as: current) == true)
        let report = try await SyncVault(key: key, transport: server.transport, place: "premier").sync(store: store, device: mac)
        #expect(report.pushedSequence == 6 && report.pushedDictations == 1 && report.pulledDictations == 0)
        #expect(try store.syncBinding()?.proven == true)
        // Une base jamais synchronisée n'appartient à aucun coffre.
        #expect(try HistoryStore(path: ":memory:").resumeSync(in: current, settingsAt: nil) == nil)
    }

    /// Stockage déjà changé sous une version 0.9, sur deux Mac : l'historique d'avant n'est jamais arrivé dans le coffre
    /// actuel. Il y est envoyé à la suite, et l'autre Mac, qui attend le lot suivant, reçoit toujours les nouvelles dictées.
    @Test func aStorageChangedBeforeTheUpdateIsRepairedWithoutCuttingTheOtherMac() async throws {
        let first = FakeWebDAV(key: key), server = FakeWebDAV(key: key)
        let store = try await synced(in: first), other = try HistoryStore(path: ":memory:")
        _ = try await SyncVault(key: key, transport: first.transport, place: "premier").sync(store: other, device: desk)
        for base in [store, other] {
            try base.setMetadata("sync_vault", nil)
            try base.resumeSync(in: HistoryStore.SyncBinding(vault: key.vaultID, place: "second"), settingsAt: nil)
        }
        try store.insert(dictation("d5"))
        let report = try await SyncVault(key: key, transport: server.transport, place: "second").sync(store: store, device: mac)
        #expect(report.pushedSequence == 6)
        let path = WispadSyncEngine.deltaPath(deviceId: "mac", sequence: 6)
        let delta = try JSONDecoder().decode(SyncDelta.self, from: key.open(try #require(server.files[path]), relativePath: path))
        #expect(Set(delta.dictations.filter { $0.deletedAt == nil }.map(\.id)) == ["d1", "d2", "d3", "d5"])
        #expect(delta.dictations.contains { $0.id == "d4" && $0.deletedAt != nil })

        _ = try await SyncVault(key: key, transport: server.transport, place: "second").sync(store: other, device: desk)
        #expect(try other.dictations().contains { $0.id == "d5" })
    }

    // MARK: Créer et réparer

    /// Mauvaise adresse, ou dossier cloud pas encore descendu : un manifeste écrit là bloquait l'appareil d'origine.
    @Test func anEmptyStorageIsNeverWrittenWithoutBeingAsked() async throws {
        let server = FakeWebDAV(), store = try HistoryStore(path: ":memory:")
        try store.insert(dictation("d1"))
        await failsWith(.noVault) { try await SyncVault(key: key, transport: server.transport).sync(store: store, device: mac) }
        #expect(server.files.isEmpty && server.requests == ["GET manifest.json", "LIST devices"])

        try await WispadSyncEngine.createVault(transport: server.transport, key: key)
        #expect(try await SyncVault(key: key, transport: server.transport).sync(store: store, device: mac).pushedDictations == 1)
        // Deux fois de suite, ou avec une autre clé : le coffre en place reste.
        let files = server.files
        try await WispadSyncEngine.createVault(transport: server.transport, key: key)
        await #expect(throws: SyncEngineError.self) {
            try await WispadSyncEngine.createVault(transport: server.transport, key: .generate())
        }
        #expect(server.files == files)
    }

    @Test func aVanishedManifestIsSaidAndRepairedOnlyByAKeyThatOpensTheVault() async throws {
        let server = FakeWebDAV()
        try await WispadSyncEngine.createVault(transport: server.transport, key: key)
        let store = try await synced(in: server)
        let files = server.files, manifest = WispadSyncEngine.manifestPath
        server.seed(files.filter { $0.key != manifest })
        await failsWith(.missingManifest) { try await SyncVault(key: key, transport: server.transport, place: "premier").sync(store: store, device: mac) }
        // Un appareil qui n'est jamais venu ici le voit aussi, et ne peut ni créer un coffre par-dessus ni le réparer.
        let stranger = SyncKey.generate(), empty = try HistoryStore(path: ":memory:")
        await failsWith(.missingManifest) { try await SyncVault(key: stranger, transport: server.transport).sync(store: empty, device: desk) }
        await #expect(throws: SyncEngineError.missingManifest) { try await WispadSyncEngine.createVault(transport: server.transport, key: stranger) }
        await #expect(throws: SyncEngineError.self) { try await WispadSyncEngine.repairVault(transport: server.transport, key: stranger) }
        #expect(server.files[manifest] == nil)

        try await WispadSyncEngine.repairVault(transport: server.transport, key: key)
        let report = try await SyncVault(key: key, transport: server.transport, place: "premier").sync(store: store, device: mac)
        #expect(report.pushedSequence == nil && server.files.count == files.count)

        // Coffre connu, mais plus rien dans le stockage : il a disparu, ce n'est pas un nouveau.
        server.seed([:])
        await failsWith(.missingManifest) { try await SyncVault(key: key, transport: server.transport, place: "premier").sync(store: store, device: mac) }
    }

    private func failsWith(_ expected: SyncEngineError, _ pass: () async throws -> SyncReport) async {
        do {
            _ = try await pass()
            Issue.record("aurait dû échouer")
        } catch {
            #expect((error as? SyncInterrupted)?.underlying as? SyncEngineError == expected)
        }
    }
}
