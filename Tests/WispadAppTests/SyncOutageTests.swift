import Foundation
import Testing
@testable import WispadApp
@testable import WispadCore

/// Panne du stockage : dite clairement, essais espacés, rien de relu pour rien.
@MainActor
struct SyncOutageTests {
    private let vault = MemoryVault()
    private let clock = TestClock()
    private let key = SyncKey.generate()
    private let down = SyncTransportError.http(502, retryAfter: nil)

    private func model(_ folder: URL, online: @escaping () -> Bool = { true }) throws -> AppModel {
        let model = try SyncFixtures.model(folder, online: online)
        SyncFixtures.connect(model, to: vault, clock: clock, key: key)
        return model
    }

    @Test func anOutageIsExplainedAndRetriedLaterNotAtEachDictation() async throws {
        let home = try SyncFixtures.folder()
        defer { try? FileManager.default.removeItem(at: home) }
        let model = try model(home)
        for index in 0..<3 { try model.store.insert(SyncFixtures.dictation("d\(index)")) }
        vault.fail(down)
        await model.sync.syncNow(model: model, automatic: true)

        let pause = try #require(model.sync.pause)
        #expect(pause.failure == .server(502))
        #expect(pause.pending == 3)
        #expect(pause.since == clock.now)
        let next = try #require(pause.nextAttempt)
        #expect((54...66).contains(next.timeIntervalSince(clock.now)))
        #expect(pause.cause == "Ton serveur ne répond pas (erreur 502).")
        #expect(pause.outlook?.hasPrefix("3 éléments attendent sur ce Mac, rien n'est perdu. Prochain essai à ") == true)

        // Ni une dictée ni la minuterie n'avancent l'essai ; l'heure venue, un seul.
        vault.forgetRequests()
        await model.sync.attempt(.change, model: model)
        await model.sync.syncNow(model: model, automatic: true)
        #expect(vault.requests.isEmpty)
        clock.advance(minutes: 1.2)
        await model.sync.syncNow(model: model, automatic: true)
        #expect(vault.requests.count == 1)

        // « Réessayer » passe tout de suite ; le service revenu, tout repart et la pause disparaît.
        vault.fail(nil)
        await model.sync.syncNow(model: model)
        #expect(model.sync.pause == nil && model.sync.lastError == nil)
        #expect(try model.store.pendingSyncCount() == 0)
        #expect(try model.store.syncOutage() == nil)
    }

    /// L'historique entier était relu à chaque échec : 63 ms de fil principal bloqué par minute de panne.
    @Test func aFailureRereadsOnlyWhatWasReceivedBeforeIt() async throws {
        let homes = try [SyncFixtures.folder(), SyncFixtures.folder()]
        defer { for home in homes { try? FileManager.default.removeItem(at: home) } }
        let sender = try model(homes[0]), receiver = try model(homes[1])
        sender.sync.config.syncSharedSettings = false
        receiver.sync.config.syncSharedSettings = false

        vault.fail(down)
        let before = receiver.historyRevision
        await receiver.sync.syncNow(model: receiver)
        #expect(receiver.sync.pause != nil && receiver.historyRevision == before)

        vault.fail(nil)
        try sender.store.insert(SyncFixtures.dictation("recue"))
        await sender.sync.syncNow(model: sender)
        try receiver.store.insert(SyncFixtures.dictation("a-envoyer"))
        vault.fail(down) { $0.hasPrefix("PUT") }
        await receiver.sync.syncNow(model: receiver)
        #expect(receiver.sync.pause?.failure == .server(502))
        #expect(receiver.history.contains { $0.id == "recue" })
        #expect(receiver.historyRevision == before + 1)
    }

    @Test func aRefusedPasswordWaitsForYou() async throws {
        let home = try SyncFixtures.folder()
        defer { try? FileManager.default.removeItem(at: home) }
        let model = try model(home)
        vault.fail(SyncTransportError.http(401, retryAfter: nil))
        await model.sync.syncNow(model: model, automatic: true)
        #expect(model.sync.pause?.nextAttempt == nil)
        #expect(model.sync.pause?.cause == "Ton serveur refuse l'identifiant ou le mot de passe." && model.sync.pause?.outlook == nil)
        vault.forgetRequests()
        clock.advance(minutes: 7 * 24 * 60)
        await model.sync.syncNow(model: model, automatic: true)
        await model.sync.attempt(.wake, model: model)
        #expect(vault.requests.isEmpty)
        await model.sync.syncNow(model: model)
        #expect(!vault.requests.isEmpty)
    }

    @Test func offlineNothingIsAskedUntilTheNetworkIsBack() async throws {
        let home = try SyncFixtures.folder()
        defer { try? FileManager.default.removeItem(at: home) }
        var online = false
        let model = try model(home, online: { online })
        await model.sync.syncNow(model: model, automatic: true)
        #expect(vault.requests.isEmpty)
        #expect(model.sync.pause?.cause == "Ce Mac est hors ligne." && model.sync.pause?.outlook == "Reprise dès le retour du réseau.")
        online = true
        await model.sync.attempt(.wake, model: model)
        #expect(model.sync.pause == nil && !vault.requests.isEmpty)
    }

    @Test func aLongOutageIsSaidOnceInTheBubbleAndKeepsItsStartAcrossLaunches() async throws {
        let home = try SyncFixtures.folder()
        defer { try? FileManager.default.removeItem(at: home) }
        vault.fail(down)
        let start = clock.now
        do {
            let model = try model(home)
            await model.sync.syncNow(model: model, automatic: true)
            #expect(model.sync.pause?.shortLine(now: start) == nil && !StatusMenu.items(model: model, target: nil).contains { $0.title.hasPrefix("Synchro") })
            #expect(model.coordinator.notice == nil)
        }
        clock.advance(minutes: 26 * 60)
        let model = try model(home)
        await model.sync.syncNow(model: model, automatic: true)
        #expect(model.sync.pause?.since == start)
        #expect(model.sync.pause?.shortLine(now: clock.now) == "Synchro en pause depuis hier")
        #expect(StatusMenu.items(model: model, target: nil).contains { $0.title == "Synchro en pause depuis hier" })
        #expect(model.coordinator.notice == "Tes dictées ne se synchronisent plus depuis hier.")
        #expect(model.sync.pause?.shortLine(now: start.addingTimeInterval(4 * 86_400)) == "Synchro en pause depuis 4 jours")
        #expect(model.sync.pause?.shortLine(now: start.addingTimeInterval(3 * 3_600)) == "Synchro en pause depuis 3 heures")

        // Une fois par panne, même après une relance.
        model.coordinator.dismissCurrentNotice()
        clock.advance(minutes: 70)
        await model.sync.syncNow(model: model, automatic: true)
        #expect(model.coordinator.notice == nil)
        for _ in 0..<200 where try model.store.syncOutage()?.announced != true { try await Task.sleep(for: .milliseconds(10)) }
        let relaunched = try self.model(home)
        await relaunched.sync.syncNow(model: relaunched, automatic: true)
        #expect(relaunched.coordinator.notice == nil)
    }

    /// Coupée pendant une panne, la synchro restait « en pause » au menu, et la bulle s'en plaignait le lendemain.
    @Test func turningSyncOffEndsTheOutage() async throws {
        let home = try SyncFixtures.folder()
        defer { try? FileManager.default.removeItem(at: home) }
        let model = try model(home)
        vault.fail(down)
        await model.sync.syncNow(model: model, automatic: true)
        clock.advance(minutes: 3 * 60)
        #expect(StatusMenu.items(model: model, target: nil).contains { $0.title == "Synchro en pause depuis 3 heures" })

        await model.sync.setEnabled(false, model: model)
        #expect(!StatusMenu.items(model: model, target: nil).contains { $0.title.hasPrefix("Synchro") })
        #expect(model.sync.pause == nil && model.sync.lastError == nil && model.sync.nextPass == nil)
        #expect(model.sync.connectionStatus == .idle)
        #expect(try model.store.syncOutage() == nil)

        // Réactivée plus tard : la panne ne date pas d'avant la coupure.
        clock.advance(minutes: 10 * 24 * 60)
        await model.sync.setEnabled(true, model: model)
        #expect(model.sync.pause?.since == clock.now)
        #expect(model.coordinator.notice == nil)
    }

    /// Coupée pendant un passage : son échec, arrivé après, n'a plus à être signalé.
    @Test func aPassThatFailsAfterSyncIsTurnedOffIsNotAnOutage() async throws {
        let home = try SyncFixtures.folder()
        defer { try? FileManager.default.removeItem(at: home) }
        let model = try model(home), slow = SlowVault()
        model.sync.environment.transport = { _ in slow }
        let pass = Task { await model.sync.syncNow(model: model, automatic: true) }
        await slow.asked()
        await model.sync.setEnabled(false, model: model)
        await slow.fail(down)
        await pass.value
        #expect(model.sync.pause == nil && model.sync.lastError == nil && !model.sync.isSyncing)
        #expect(try model.store.syncOutage() == nil)
    }

    /// Sans panne : le coffre reste ouvert d'un passage à l'autre, et une rafale de dictées fait un seul envoi.
    @Test func theVaultStaysOpenBetweenPassesAndABurstLeavesTogether() async throws {
        let home = try SyncFixtures.folder()
        defer { try? FileManager.default.removeItem(at: home) }
        let model = try model(home)
        model.sync.config.syncSharedSettings = false
        await model.sync.syncNow(model: model, automatic: true)
        #expect(vault.requests.filter { $0 == "GET manifest.json" }.count == 1)
        #expect(model.sync.nextPass == clock.now.addingTimeInterval(5 * 60))

        vault.forgetRequests()
        clock.advance(minutes: 1)
        let first = clock.now
        for index in 0..<3 {
            try model.store.insert(SyncFixtures.dictation("d\(index)"))
            model.sync.scheduleSyncIfEnabled(model: model)
            clock.advance(minutes: 0.1)
        }
        #expect(model.sync.nextPass == first.addingTimeInterval(SyncPace.grouping))
        await model.sync.syncNow(model: model, automatic: true)
        let id = model.sync.config.deviceId
        #expect(vault.requests == ["LIST devices", "GET devices/\(id)/000001.wsp.enc", "PUT devices/\(id)/000001.wsp.enc"])

        // Un autre stockage : le coffre ouvert ne vaut plus.
        vault.forgetRequests()
        model.sync.config.webdav.url = "https://nas.exemple.invalid/autre"
        await model.sync.syncNow(model: model)
        #expect(vault.requests.first == "GET manifest.json")
    }

    @Test func anUnfinishedConfigurationIsNotAnOutage() async throws {
        let home = try SyncFixtures.folder()
        defer { try? FileManager.default.removeItem(at: home) }
        let model = try model(home)
        model.sync.config.webdav.url = " "
        await model.sync.syncNow(model: model, automatic: true)
        #expect(model.sync.pause == nil && model.sync.lastError == nil)
        await model.sync.syncNow(model: model)
        #expect(model.sync.pause == nil)
        #expect(model.sync.lastError == "Réglages de synchro incomplets : vérifie les champs.")
        #expect(vault.requests.isEmpty)
    }
}

/// Stockage qui garde chaque demande en suspens jusqu'à `fail` : le passage reste en cours.
private actor SlowVault: SyncTransport {
    private var request: CheckedContinuation<Void, any Error>?
    private var arrival: CheckedContinuation<Void, Never>?

    /// Attend la première demande.
    func asked() async {
        if request == nil { await withCheckedContinuation { arrival = $0 } }
    }

    func fail(_ error: any Error) {
        request?.resume(throwing: error)
        request = nil
    }

    private func hold() async throws {
        try await withCheckedThrowingContinuation {
            request = $0
            arrival?.resume()
            arrival = nil
        }
    }

    func entries(in folder: String, after name: String?) async throws -> [SyncEntry] {
        try await hold()
        return []
    }

    func get(path: String) async throws -> Data? {
        try await hold()
        return nil
    }

    func put(path: String, data: Data) async throws { try await hold() }
    func delete(path: String) async throws { try await hold() }
}
