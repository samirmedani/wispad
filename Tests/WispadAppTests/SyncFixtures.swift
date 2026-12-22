import Foundation
@testable import WispadApp
@testable import WispadCore

/// Coffre en mémoire, partagé par les appareils d'un test : aucun réseau, chaque demande comptée, panne à volonté.
final class MemoryVault: SyncTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [String: Data] = [:]
    private var log: [String] = []
    private var broken: ((String) -> (any Error)?)?

    /// - Parameter key: clé du coffre déjà créé dans ce stockage ; nil : stockage vide.
    init(key: SyncKey? = nil) { if let key { create(key) } }

    func create(_ key: SyncKey) {
        lock.withLock { stored[WispadSyncEngine.manifestPath] = try! JSONEncoder().encode(SyncManifest(vaultId: key.vaultID)) }
    }

    var files: [String: Data] {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }

    /// Demandes reçues, dans l'ordre : « GET manifest.json ».
    var requests: [String] { lock.withLock { log } }
    func forgetRequests() { lock.withLock { log = [] } }

    /// Erreur rendue aux demandes que `match` choisit ; nil : tout fonctionne.
    func fail(_ error: (any Error)?, when match: @escaping (String) -> Bool = { _ in true }) {
        lock.withLock { broken = error.map { error in { match($0) ? error : nil } } }
    }

    private func note<T>(_ request: String, _ work: (inout [String: Data]) -> T) throws -> T {
        try lock.withLock {
            log.append(request)
            if let error = broken?(request) { throw error }
            return work(&stored)
        }
    }

    func entries(in folder: String, after name: String?) async throws -> [SyncEntry] {
        try note("LIST \(folder)") { files in
            let below = files.keys.filter { $0.hasPrefix(folder + "/") }.map { $0.dropFirst(folder.count + 1) }
            return Set(below.map { $0.split(separator: "/")[0] }).map { name in
                SyncEntry(name: String(name), isFolder: below.contains { $0.hasPrefix(name + "/") })
            }
        }
    }
    func get(path: String) async throws -> Data? { try note("GET \(path)") { $0[path] } }
    func put(path: String, data: Data) async throws { try note("PUT \(path)") { $0[path] = data } }
    func delete(path: String) async throws { try note("DELETE \(path)") { $0[path] = nil } }
}

/// Heure du test, avancée à la main. Lue aussi par le moteur, hors du fil principal.
final class TestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var date = Date(timeIntervalSince1970: 1_800_000_000)
    var now: Date { lock.withLock { date } }
    func advance(minutes: Double) { lock.withLock { date += minutes * 60 } }
}

@MainActor
enum SyncFixtures {
    static func folder(_ name: String = "synchro") throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("wispad-\(name)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// App sans micro, sans clé, sans bulle à l'écran.
    static func model(_ folder: URL, settings: AppSettings = AppSettings(), online: @escaping () -> Bool = { true }) throws -> AppModel {
        var dependencies = AppDependencies()
        dependencies.requestMicrophone = { false }
        dependencies.loadKey = { _ in nil }
        dependencies.refreshKeys = { false }
        dependencies.isOnline = online
        let model = try AppModel(supportDirectory: folder, settings: settings, dependencies: dependencies)
        model.overlay.displaysPanel = false
        return model
    }

    /// Relie l'app à ce coffre en mémoire, comme à un serveur WebDAV. Même clé : même coffre, créé s'il n'existe pas.
    static func connect(_ model: AppModel, to vault: MemoryVault, clock: TestClock, key: SyncKey) {
        if vault.files.isEmpty { vault.create(key) }
        model.sync.environment.now = { clock.now }
        model.sync.environment.transport = { _ in vault }
        model.sync.config.backend = .webdav
        model.sync.config.webdav.url = "https://nas.exemple.invalid/coffre"
        model.sync.config.syncKeyBase64URL = key.base64URL
        model.sync.config.enabled = true
    }

    /// `sync-config.json` exactement comme la 0.9.11 l'écrit, avec des valeurs inventées.
    static func configurationOf0911(_ backend: SyncBackendKind, key: SyncKey = .generate()) -> String {
        let s3 = backend == .s3, webdav = backend == .webdav
        return #"""
        {
          "backend" : "\#(backend.rawValue)",
          "cloudflareAccountId" : "\#(s3 ? "compteinvente" : "")",
          "deviceId" : "11111111-2222-4333-8444-555555555555",
          "deviceName" : "Mac du salon",
          "enabled" : true,
          "folderPath" : "\#(backend == .folder ? #"\/Volumes\/Partage\/WispadSync"# : "")",
          "s3" : {
            "accessKeyId" : "\#(s3 ? "ACCES-INVENTE" : "")",
            "bucket" : "\#(s3 ? "coffre" : "wispad-sync")",
            "endpoint" : "",
            "prefix" : "wispad-sync",
            "region" : "auto",
            "secretAccessKey" : "\#(s3 ? "secret-invente" : "")"
          },
          "sharedSettingsAdopted" : true,
          "sharedSettingsDirty" : false,
          "sharedSettingsHash" : "9f86d081884c7d65",
          "sharedSettingsUpdatedAt" : 1800000000.25,
          "syncKeyBase64URL" : "\#(key.base64URL)",
          "syncSharedSettings" : true,
          "useCustomS3Endpoint" : false,
          "webdav" : {
            "password" : "\#(webdav ? "mot-de-passe-invente" : "")",
            "prefix" : "",
            "url" : "\#(webdav ? #"https:\/\/nas.exemple.invalid\/dav\/WispadSync"# : "")",
            "username" : "\#(webdav ? "camille" : "")"
          }
        }
        """#
    }

    static func dictation(_ id: String, _ text: String = "Arroser les tomates.", audio: String? = nil, expires: Date? = nil) -> DictationRecord {
        DictationRecord(id: id, finalText: text, rawText: text, durationSeconds: 2, wordCount: 3, provider: "xai", model: "essai",
                        insertionStatus: "inserted", audioPath: audio, audioExpiresAt: expires)
    }
}
