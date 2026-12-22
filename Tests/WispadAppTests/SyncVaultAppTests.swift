import Foundation
import Testing
@testable import WispadApp
@testable import WispadCore

/// Mise à jour, changement de stockage : le coffre en place reste le sien, un autre reçoit tout.
@MainActor
struct SyncVaultAppTests {
    private let clock = TestClock()

    private func model(_ home: URL, _ config: SyncLocalConfig, vaults: @escaping (SyncStorage) -> MemoryVault) throws -> AppModel {
        let model = try SyncFixtures.model(home)
        model.sync.environment.now = { [clock] in clock.now }
        model.sync.environment.transport = { vaults($0) }
        model.sync.config = config
        model.sync.config.syncSharedSettings = false
        // Comme au lancement, avec la configuration lue sur le disque.
        model.sync.attach(model.store)
        return model
    }

    /// Un Mac en place : la mise à jour ne renvoie rien et ne relit rien, quel que soit son stockage.
    @Test(arguments: [SyncBackendKind.s3, .webdav, .folder])
    func theUpdateKeepsTheVaultOfTheConfigurationItFinds(backend: SyncBackendKind) async throws {
        let home = try SyncFixtures.folder()
        defer { try? FileManager.default.removeItem(at: home) }
        let config = try JSONDecoder().decode(SyncLocalConfig.self, from: Data(SyncFixtures.configurationOf0911(backend).utf8))
        let vault = MemoryVault(key: config.key)
        do {
            let model = try model(home, config) { _ in vault }
            for index in 1...3 {
                try model.store.insert(SyncFixtures.dictation("d\(index)"))
                await model.sync.syncNow(model: model)
            }
            #expect(model.sync.pause == nil)
            // Ce que la base d'une 0.9.11 ne sait pas.
            try model.store.setMetadata("sync_vault", nil)
            try model.store.setMetadata("sync_settings_at", nil)
        }
        vault.forgetRequests()
        let model = try model(home, config) { _ in vault }
        #expect(!model.sync.startsOver(in: config.storage))
        await model.sync.syncNow(model: model)
        #expect(model.sync.pause == nil)
        #expect(!vault.requests.contains { $0.hasPrefix("PUT") })
        #expect(vault.requests.count == 4, "\(vault.requests)")
        try model.store.insert(SyncFixtures.dictation("d4"))
        await model.sync.syncNow(model: model)
        #expect(vault.files.keys.contains("devices/\(config.deviceId)/000004.wsp.enc"))
    }

    @Test func anotherStorageIsAnnouncedBeforeItReceivesEverything() async throws {
        let home = try SyncFixtures.folder()
        defer { try? FileManager.default.removeItem(at: home) }
        let config = try JSONDecoder().decode(SyncLocalConfig.self, from: Data(SyncFixtures.configurationOf0911(.webdav).utf8))
        let first = MemoryVault(key: config.key), second = MemoryVault()
        let model = try model(home, config) { $0.webdav.url.contains("nas") ? first : second }
        for index in 1...3 {
            try model.store.insert(SyncFixtures.dictation("d\(index)"))
            await model.sync.syncNow(model: model)
        }
        // Mot de passe renouvelé, https ajouté, barre finale : le même coffre.
        var same = config.storage
        same.webdav.password = "autre-mot-de-passe-invente"
        same.webdav.url = "http://NAS.exemple.invalid/dav/WispadSync/"
        #expect(!model.sync.startsOver(in: same))
        var other = config.storage
        other.webdav.url = "https://secours.exemple.invalid/coffre"
        #expect(model.sync.startsOver(in: other))

        // Le nouveau serveur ne répond pas : retour au premier, dont l'état est intact.
        second.fail(URLError(.timedOut))
        await model.sync.save(other, model: model)
        #expect(model.sync.pause?.failure == .timedOut)
        #expect(!model.sync.startsOver(in: config.storage))
        await model.sync.save(config.storage, model: model)
        #expect(model.sync.pause == nil)
        #expect(first.files.count == 4)

        second.fail(nil)
        await model.sync.save(other, model: model)
        #expect(model.sync.pause?.failure == .noVault && second.files.isEmpty)
        await model.sync.createVault(model: model)
        #expect(try model.store.pendingSyncCount() == 0)
        #expect(second.files.keys.sorted() == ["devices/\(config.deviceId)/000001.wsp.enc", "manifest.json"])
        #expect(!model.sync.startsOver(in: other) && model.sync.startsOver(in: config.storage))
    }

    /// Un coffre rejoint par son lien impose ses réglages, même à un Mac déjà synchronisé ailleurs avec des plus récents.
    @Test func joiningAnotherVaultTakesItsSettings() async throws {
        let homes = try [SyncFixtures.folder(), SyncFixtures.folder()]
        defer { for home in homes { try? FileManager.default.removeItem(at: home) } }
        let shared = MemoryVault(), alone = MemoryVault()
        let first = try model(homes[0], SyncLocalConfig()) { _ in shared }
        SyncFixtures.connect(first, to: shared, clock: clock, key: .generate())
        first.sync.config.syncSharedSettings = true
        first.settings.typingWPM = 71
        first.saveSettings()
        await first.sync.syncNow(model: first)

        let second = try model(homes[1], SyncLocalConfig()) { $0.webdav.url.contains("seul") ? alone : shared }
        SyncFixtures.connect(second, to: alone, clock: clock, key: .generate())
        second.sync.config.syncSharedSettings = true
        second.sync.config.webdav.url = "https://seul.exemple.invalid/coffre"
        second.settings.typingWPM = 45
        second.saveSettings()
        await second.sync.syncNow(model: second)

        #expect(second.sync.applyPairingURI(try #require(first.sync.pairingURI())))
        second.sync.environment.transport = { _ in shared }
        await second.sync.syncNow(model: second)
        #expect(second.settings.typingWPM == 71)
        await first.sync.syncNow(model: first)
        #expect(first.settings.typingWPM == 71)
    }

    // MARK: Créer un coffre

    @Test func aVaultIsCreatedOnlyWhenAsked() async throws {
        let home = try SyncFixtures.folder()
        defer { try? FileManager.default.removeItem(at: home) }
        let vault = MemoryVault()
        let model = try model(home, SyncLocalConfig()) { _ in vault }
        model.sync.config.backend = .webdav
        model.sync.config.webdav.url = "https://nas.exemple.invalid/coffre"
        model.sync.config.enabled = true
        try model.store.insert(SyncFixtures.dictation("d1"))
        await model.sync.testConnection(model.sync.config.storage)
        #expect(model.sync.connectionStatus == .empty && model.sync.lastError == nil)
        await model.sync.syncNow(model: model)
        #expect(model.sync.pause?.failure == .noVault)
        #expect(vault.files.isEmpty && model.sync.config.key == nil)

        await model.sync.createVault(model: model)
        #expect(model.sync.pause == nil && model.sync.shouldKeepKey)
        #expect(vault.files.count == 2)
        #expect(model.sync.pairingURI() != nil)
        await model.sync.testConnection(model.sync.config.storage)
        #expect(model.sync.connectionStatus == .ok)
    }

    /// Un Mac sans clé, ou dont la clé est abîmée, devant le coffre d'un autre : à rejoindre, jamais à remplacer.
    @Test(arguments: ["", "cle-abimee"])
    func someoneElsesVaultIsNeverReplaced(key: String) async throws {
        let home = try SyncFixtures.folder()
        defer { try? FileManager.default.removeItem(at: home) }
        let vault = MemoryVault(key: .generate())
        let model = try model(home, SyncLocalConfig()) { _ in vault }
        SyncFixtures.connect(model, to: vault, clock: clock, key: .generate())
        model.sync.config.syncKeyBase64URL = key
        let files = vault.files
        await model.sync.syncNow(model: model)
        #expect(model.sync.pause?.failure == .otherVault)
        await model.sync.createVault(model: model)
        #expect(model.sync.pause?.failure == .otherVault && !model.sync.shouldKeepKey)
        #expect(vault.files == files)
        if !key.isEmpty { #expect(model.sync.config.previousKeys == [key]) }
    }

    @Test func aMissingFolderIsAVaultToCreateOnlyWhereNoneWasEverSeen() async throws {
        let home = try SyncFixtures.folder(), cloud = try SyncFixtures.folder("nuage")
        defer { for url in [home, cloud] { try? FileManager.default.removeItem(at: url) } }
        let model = try SyncFixtures.model(home)
        let folder = cloud.appendingPathComponent("WispadSync")
        model.sync.config.backend = .folder
        model.sync.config.folderPath = folder.path
        model.sync.config.enabled = true
        try model.store.insert(SyncFixtures.dictation("d1"))
        await model.sync.testConnection(model.sync.config.storage)
        #expect(model.sync.connectionStatus == .empty)
        await model.sync.syncNow(model: model)
        #expect(model.sync.pause?.failure == .noVault)
        #expect(!FileManager.default.fileExists(atPath: folder.path))
        await model.sync.createVault(model: model)
        #expect(model.sync.pause == nil)
        #expect(FileManager.default.fileExists(atPath: folder.appendingPathComponent("manifest.json").path))

        // Le même dossier disparaît ensuite : un disque débranché, jamais un coffre à refaire.
        try FileManager.default.moveItem(at: folder, to: cloud.appendingPathComponent("ailleurs"))
        await model.sync.syncNow(model: model)
        #expect(model.sync.pause?.failure == .folderMissing)
        // Ni dossier ni parent : rien à créer là.
        model.sync.config.folderPath = cloud.appendingPathComponent("absent/WispadSync").path
        await model.sync.syncNow(model: model)
        #expect(model.sync.pause?.failure == .folderMissing)
    }

    // MARK: Identité

    /// L'Assistant de migration copie tout le dossier : deux Mac avec le même identifiant s'ignoraient, sans aucune erreur.
    @Test func aCopyOnAnotherMacTakesItsOwnIdentity() async throws {
        let homes = try [SyncFixtures.folder(), SyncFixtures.folder()]
        defer { for home in homes { try? FileManager.default.removeItem(at: home) } }
        let vault = MemoryVault(), key = SyncKey.generate()
        let original = try SyncFixtures.model(homes[0])
        SyncFixtures.connect(original, to: vault, clock: clock, key: key)
        original.sync.config.syncSharedSettings = false
        original.sync.config.machine = ""
        original.sync.environment.machineID = { "premier-mac" }
        original.sync.attach(original.store)
        for index in 1...2 {
            try original.store.insert(SyncFixtures.dictation("d\(index)"))
            await original.sync.syncNow(model: original)
        }
        try original.store.execute("PRAGMA wal_checkpoint(TRUNCATE);")
        try FileManager.default.removeItem(at: homes[1])
        try FileManager.default.copyItem(at: homes[0], to: homes[1])

        let copy = try SyncFixtures.model(homes[1])
        SyncFixtures.connect(copy, to: vault, clock: clock, key: key)
        copy.sync.config = original.sync.config
        copy.sync.config.deviceName = "Mac du salon"
        copy.sync.environment.machineID = { "second-mac" }
        copy.sync.attach(copy.store)
        #expect(copy.sync.config.deviceId != original.sync.config.deviceId)
        #expect(copy.sync.config.deviceName == SyncLocalConfig.defaultDeviceName())

        try original.store.insert(SyncFixtures.dictation("du-premier"))
        try copy.store.insert(SyncFixtures.dictation("du-second"))
        for model in [original, copy, original] { await model.sync.syncNow(model: model) }
        for model in [original, copy] {
            #expect(model.sync.pause == nil)
            #expect(Set(try model.store.dictations().map(\.id)) == ["d1", "d2", "du-premier", "du-second"])
        }
        // L'historique copié n'est pas renvoyé : trois lots du premier, un du second, et le manifeste.
        #expect(vault.files.count == 5)

        // Relancés, les deux gardent leur identité.
        for model in [original, copy] {
            let id = model.sync.config.deviceId
            model.sync.attach(model.store)
            #expect(model.sync.config.deviceId == id)
        }
    }
}
