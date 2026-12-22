import Foundation
import Testing
@testable import WispadApp
@testable import WispadCore

/// `sync-config.json` : la clé du coffre n'existe nulle part ailleurs, elle ne doit jamais disparaître sans bruit.
@MainActor
final class SyncConfigFileTests {
    private let home: URL
    private var url: URL { home.appendingPathComponent("sync-config.json") }

    init() throws { home = try SyncFixtures.folder("config") }
    deinit { try? FileManager.default.removeItem(at: home) }

    private func open(_ json: String? = nil) throws -> SyncController {
        if let json { try Data(json.utf8).write(to: url) }
        return SyncController(supportURL: home, persists: true)
    }

    private func saved(_ sync: SyncController) throws -> [String: Any] {
        sync.flushConfig()
        return try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    }

    private func copies() throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: home, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix("sync-config.illisible-") }
    }

    /// Chaque configuration écrite par la 0.9.11 se lit en entier et se réécrit à l'identique, encore lisible par elle.
    @Test(arguments: [SyncBackendKind.s3, .webdav, .folder])
    func aConfigurationOf0911IsReadWhole(backend: SyncBackendKind) throws {
        let key = SyncKey.generate()
        let json = SyncFixtures.configurationOf0911(backend, key: key)
        let sync = try open(json)
        #expect(sync.config.enabled && sync.config.key == key && sync.config.backend == backend && sync.config.storage.isConfigured)
        #expect(sync.config.deviceId == "11111111-2222-4333-8444-555555555555" && sync.config.deviceName == "Mac du salon")
        #expect(sync.config.sharedSettingsAdopted && sync.config.sharedSettingsUpdatedAt == 1_800_000_000.25)
        switch backend {
        case .s3:
            #expect(sync.config.storage.effectiveS3Config == S3SyncConfig(
                endpoint: "https://compteinvente.r2.cloudflarestorage.com", bucket: "coffre", region: "auto", prefix: "wispad-sync",
                accessKeyId: "ACCES-INVENTE", secretAccessKey: "secret-invente"))
        case .webdav:
            #expect(sync.config.webdav == WebDAVSyncConfig(url: "https://nas.exemple.invalid/dav/WispadSync", username: "camille",
                                                           password: "mot-de-passe-invente"))
        default: #expect(sync.config.folderPath == "/Volumes/Partage/WispadSync")
        }
        #expect(sync.lastError == nil)
        #expect(try copies().isEmpty)

        let original = try #require(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        sync.saveConfig()
        #expect(StoredJSON.same(try saved(sync), original))
        sync.config.deviceName = "Mac du bureau"
        sync.saveConfig()
        // Des clés de plus au premier changement, que la 0.9.11 ignore.
        let after = try saved(sync)
        #expect(Set(after.keys).subtracting(original.keys) == ["foreignSettings", "machine", "previousKeys"])
        #expect(StoredJSON.same(after.filter { original[$0.key] != nil }, original.merging(["deviceName": "Mac du bureau"]) { $1 }))
        #expect(try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int == 0o600)
    }

    /// Un champ ajouté par une version ou un champ abîmé rendait toute la configuration illisible, clé comprise.
    @Test func aMissingOrDamagedFieldNeverCostsTheKey() throws {
        let key = SyncKey.generate()
        let sync = try open("""
            {"enabled":true,"deviceId":"mac-1","syncKeyBase64URL":"\(key.base64URL)","backend":"s3","useCustomS3Endpoint":true,
             "s3":{"endpoint":"https://s3.exemple.invalid","bucket":12},"webdav":"?","sharedSettingsUpdatedAt":"hier"}
            """)
        #expect(sync.config.key == key && sync.config.deviceId == "mac-1" && sync.config.enabled)
        #expect(sync.config.s3.endpoint == "https://s3.exemple.invalid" && sync.config.s3.region == "auto")
        sync.config.deviceName = "Mac du bureau"
        sync.saveConfig()
        let after = try saved(sync)
        #expect(after["syncKeyBase64URL"] as? String == key.base64URL)
        // Ce qui n'a pas été compris ni changé reste tel quel.
        #expect((after["s3"] as? [String: Any])?["bucket"] as? Int == 12)
        #expect(try copies().isEmpty)
    }

    @Test func aDamagedFileIsSetAsideBeforeItsReplacement() throws {
        let key = SyncKey.generate()
        let cut = "{\"deviceId\":\"mac-1\",\"syncKeyBase64URL\":\"\(key.base64URL)\",\"webdav\":{\"url\":\"https://nas.exe"
        let salvaged = try open(cut)
        #expect(salvaged.config.key == key && salvaged.config.deviceId == "mac-1")
        #expect(salvaged.lastError == "Tes réglages de synchro étaient abîmés : vérifie-les. Une copie est gardée à côté.")
        #expect(try saved(salvaged)["syncKeyBase64URL"] as? String == key.base64URL)
        #expect(try copies().map { try String(contentsOf: $0, encoding: .utf8) } == [cut])

        // Plus rien de lisible : une configuration neuve, et l'ancienne à côté, une seule fois.
        for copy in try copies() { try FileManager.default.removeItem(at: copy) }
        let noise = "\u{0}\u{0}\u{0}pas du JSON"
        let fresh = try open(noise)
        #expect(!fresh.config.enabled && fresh.config.key == nil)
        let id = try saved(fresh)["deviceId"] as? String
        #expect(try open().config.deviceId == id)
        #expect(try copies().map { try String(contentsOf: $0, encoding: .utf8) } == [noise])
    }

    /// Retour à cette version après une plus récente : ce qu'elle avait ajouté l'attend.
    @Test func whatANewerVersionWroteStays() throws {
        let sync = try open(#"{"deviceId":"mac-1","backend":"nouveau","instantanes":{"tousLes":30},"s3":{"classe":"froide"}}"#)
        sync.config.deviceName = "Mac du bureau"
        sync.config.s3.bucket = "autre"
        sync.saveConfig()
        let after = try saved(sync)
        #expect(after["backend"] as? String == "nouveau")
        #expect(StoredJSON.same(after["instantanes"] ?? "", ["tousLes": 30]))
        #expect((after["s3"] as? [String: Any])?["classe"] as? String == "froide")
        #expect((after["s3"] as? [String: Any])?["bucket"] as? String == "autre")
        #expect(after["deviceName"] as? String == "Mac du bureau")
    }

    /// Des écritures rapprochées partaient dans le désordre : le fichier gardait un mot de passe à moitié tapé.
    @Test func theLastValueTypedIsTheOneKept() throws {
        let sync = try open()
        for count in 1...60 {
            sync.config.webdav.password = String(repeating: "x", count: count)
            sync.saveConfig()
        }
        #expect(((try saved(sync)["webdav"]) as? [String: Any])?["password"] as? String == String(repeating: "x", count: 60))
    }

    /// Un lien d'appairage effaçait la seule clé du coffre précédent. Y revenir la retrouve.
    @Test func leavingAVaultKeepsItsKeyForTheWayBack() async throws {
        let key = SyncKey.generate(), other = SyncKey.generate()
        let first = MemoryVault(), second = MemoryVault(key: other), clock = TestClock()
        let model = try SyncFixtures.model(home)
        SyncFixtures.connect(model, to: first, clock: clock, key: key)
        model.sync.environment.transport = { $0.webdav.url.contains("autre") ? second : first }
        try model.store.insert(SyncFixtures.dictation("d1"))
        await model.sync.syncNow(model: model)
        let link = try SyncPairingConfig(syncKey: other.base64URL, backend: .webdav,
                                         webdav: WebDAVSyncConfig(url: "https://autre.exemple.invalid/coffre")).pairingURI()
        #expect(model.sync.applyPairingURI(link))
        await model.sync.syncNow(model: model)
        #expect(model.sync.config.key == other && model.sync.config.previousKeys == [key.base64URL])
        #expect(model.sync.pause == nil && second.files.count == 2)

        var back = model.sync.config.storage
        back.webdav.url = "https://nas.exemple.invalid/coffre"
        await model.sync.save(back, model: model)
        #expect(model.sync.pause == nil)
        #expect(model.sync.config.key == key && model.sync.config.previousKeys == [other.base64URL])
    }
}
