import Foundation
import Testing
@testable import WispadApp
@testable import WispadCore

/// Réglages partagés : un réglage reçu s'applique toujours, et aucun appareil n'impose les siens par accident.
@MainActor
final class SyncSharedSettingsTests {
    private let vault = MemoryVault()
    private let clock = TestClock()
    private let key = SyncKey.generate()
    private let down = SyncTransportError.http(502, retryAfter: nil)
    private var homes: [URL] = []

    deinit { for home in homes { try? FileManager.default.removeItem(at: home) } }

    private func model(speed: Double? = nil) throws -> AppModel {
        homes.append(try SyncFixtures.folder())
        let model = try SyncFixtures.model(homes[homes.count - 1])
        SyncFixtures.connect(model, to: vault, clock: clock, key: key)
        if let speed { model.settings.typingWPM = speed }
        return model
    }

    /// Deux Mac déjà synchronisés, dont les derniers réglages communs datent d'hier.
    private func pair() async throws -> (AppModel, AppModel) {
        let first = try model(speed: 40), second = try model()
        first.sync.noteSettingsChanged(first.settings)
        first.sync.config.sharedSettingsUpdatedAt = Date().timeIntervalSince1970 - 86_400
        await first.sync.syncNow(model: first)
        await second.sync.syncNow(model: second)
        #expect(second.settings.typingWPM == 40)
        return (first, second)
    }

    private func change(_ model: AppModel, speed: Double) async {
        model.settings.typingWPM = speed
        model.saveSettings()
        await model.sync.syncNow(model: model)
    }

    /// Le lot était marqué comme lu, l'envoi échouait, et le réglage n'arrivait jamais.
    @Test func aReceivedSettingIsAppliedEvenIfThePushFails() async throws {
        let (first, second) = try await pair()
        await change(first, speed: 71)
        try second.store.insert(SyncFixtures.dictation("attente"))
        vault.fail(down) { $0.hasPrefix("PUT") }
        await second.sync.syncNow(model: second)
        #expect(second.sync.pause != nil)
        #expect(second.settings.typingWPM == 71)
        vault.fail(nil)
        await second.sync.syncNow(model: second)
        await first.sync.syncNow(model: first)
        #expect(first.settings.typingWPM == 71 && second.settings.typingWPM == 71)
        #expect(try second.store.receivedSettings() == nil)
    }

    /// Premier passage coupé : le Mac qui rejoint croyait le coffre sans réglages et imposait les siens à tous.
    @Test func aJoiningMacNeverImposesItsDefaultsAfterAFailedPass() async throws {
        let first = try model(speed: 71)
        await first.sync.syncNow(model: first)
        let second = try model(speed: 45)
        second.saveSettings()
        try second.store.insert(SyncFixtures.dictation("attente"))
        vault.fail(down) { $0.hasPrefix("PUT") }
        await second.sync.syncNow(model: second)
        vault.fail(nil)
        for model in [second, second, first] { await model.sync.syncNow(model: model) }
        #expect(first.settings.typingWPM == 71 && second.settings.typingWPM == 71)
    }

    /// App fermée entre la réception et l'application : la base les gardait, ils passent avant tout le reste.
    @Test func settingsReceivedBeforeAQuitAreAppliedAtTheNextLaunch() async throws {
        let (first, second) = try await pair()
        await change(first, speed: 71)
        _ = try await SyncVault(key: key, transport: vault, place: second.sync.config.storage.place)
            .sync(store: second.store, device: second.sync.deviceIdentity)
        #expect(second.settings.typingWPM == 40)
        vault.fail(down)
        await second.sync.syncNow(model: second)
        #expect(second.settings.typingWPM == 71)
    }

    /// Partage des réglages coupé, puis rétabli : ceux arrivés entre-temps attendaient dans la base.
    @Test func settingsReceivedWhileSharingIsOffWaitForItsReturn() async throws {
        let (first, second) = try await pair()
        second.sync.config.syncSharedSettings = false
        await change(first, speed: 71)
        await second.sync.syncNow(model: second)
        #expect(second.settings.typingWPM == 40)
        second.sync.config.syncSharedSettings = true
        await second.sync.syncNow(model: second)
        #expect(second.settings.typingWPM == 71)
    }

    /// Une version qui enrichit le bloc partagé le datait de son lancement : il écrasait un changement plus récent fait
    /// ailleurs, pas encore reçu ici.
    @Test func anAppUpdateNeverOverridesAChangeMadeElsewhere() async throws {
        let (first, second) = try await pair()
        await change(first, speed: 71)
        second.sync.config.sharedSettingsHash = "bloc-d-une-version-precedente"
        for model in [second, first] { await model.sync.syncNow(model: model) }
        #expect(first.settings.typingWPM == 71 && second.settings.typingWPM == 71)

        // Sans changement ailleurs, le bloc enrichi part bien.
        second.sync.config.sharedSettingsHash = "bloc-d-une-version-precedente"
        let before = vault.files.count
        await second.sync.syncNow(model: second)
        #expect(vault.files.count == before + 1)
    }

    /// Un bloc remplace le précédent en entier : un réglage inconnu ici doit repartir avec, ou il disparaît du coffre.
    @Test func aSettingUnknownHereSurvivesAChangeMadeHere() async throws {
        let (first, second) = try await pair()
        let json = try #require(SyncController.encodeSharedSettingsJSON(from: first.settings, keeping: ["pocketMode": "calm"]))
        first.sync.applySharedSettings(SyncSharedSettings(updatedAt: Date().timeIntervalSince1970 - 60, fieldsJSON: json), to: first)
        #expect(first.sync.config.foreignSettings.contains("pocketMode"))
        await change(first, speed: 71)
        await second.sync.syncNow(model: second)
        #expect(second.settings.typingWPM == 71)
        #expect(second.sync.config.foreignSettings == #"{"pocketMode":"calm"}"#)

        // Après une mise à jour qui le connaît, la valeur du coffre l'emporte sur celle d'origine.
        second.sync.config.foreignSettings = #"{"typingWPM":55}"#
        await second.sync.syncNow(model: second)
        #expect(second.settings.typingWPM == 55)
        #expect(second.sync.config.foreignSettings.isEmpty)
    }
}
