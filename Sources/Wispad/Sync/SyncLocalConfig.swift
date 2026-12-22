import CryptoKit
import Foundation
import IOKit
import SystemConfiguration
import WispadCore

/// Où est le coffre : ce que l'écran Synchro modifie.
struct SyncStorage: Equatable, Sendable {
    var backend: SyncBackendKind = .folder
    var folderPath = ""
    var cloudflareAccountId = ""
    var useCustomS3Endpoint = false
    var s3 = S3SyncConfig()
    var webdav = WebDAVSyncConfig()

    var effectiveS3Config: S3SyncConfig {
        var resolved = s3
        let account = cloudflareAccountId.trimmingCharacters(in: .whitespacesAndNewlines)
        if !useCustomS3Endpoint, !account.isEmpty {
            resolved.endpoint = S3SyncConfig.cloudflareR2Endpoint(accountID: account)
            if resolved.region.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                resolved.region = "auto"
            }
        }
        return resolved
    }

    func makeTransport() throws -> any SyncTransport {
        switch backend {
        case .off:
            throw SyncTransportError.invalidConfiguration
        case .folder:
            guard let folder else { throw SyncTransportError.invalidConfiguration }
            return FolderSyncTransport(rootURL: folder)
        case .s3:
            let resolved = effectiveS3Config
            guard resolved.isConfigured else { throw SyncTransportError.invalidConfiguration }
            return S3SyncTransport(config: resolved)
        case .webdav:
            guard webdav.isConfigured else { throw SyncTransportError.invalidConfiguration }
            return WebDAVSyncTransport(config: webdav)
        }
    }

    /// Assez rempli pour être essayé.
    var isConfigured: Bool {
        switch backend {
        case .off: return false
        case .folder: return folder != nil
        case .s3: return effectiveS3Config.isConfigured
        case .webdav: return webdav.isConfigured
        }
    }

    /// Dossier choisi, « ~ » compris ; nil s'il ne l'est pas encore.
    var folder: URL? {
        let path = folderPath.trimmingCharacters(in: .whitespacesAndNewlines)
        return path.isEmpty ? nil : URL(fileURLWithPath: (path as NSString).expandingTildeInPath, isDirectory: true).standardizedFileURL
    }

    /// Empreinte de l'emplacement : reconnaît un coffre d'un lancement à l'autre sans noter son adresse dans la base. Une clé
    /// d'accès renouvelée ou un passage de http à https n'en font pas un autre coffre.
    var place: String {
        let parts: [String] = switch backend {
        case .off: []
        case .folder: [folder?.path ?? ""]
        case .s3: [Self.server(effectiveS3Config.endpoint), s3.bucket, s3.prefix]
        // Sur beaucoup de serveurs, la même adresse mène chaque utilisateur chez lui.
        case .webdav: [Self.server(webdav.url), webdav.prefix, "@" + webdav.username]
        }
        let edges = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "/"))
        let text = ([backend.rawValue] + parts.map { $0.trimmingCharacters(in: edges) }.filter { !$0.isEmpty }).joined(separator: "/")
        return SHA256.hash(data: Data(text.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    /// Hôte, port s'il n'est pas celui d'usage, et chemin.
    private static func server(_ address: String) -> String {
        let address = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URLComponents(string: address), let host = url.host else { return address }
        let port = url.port.flatMap { [80, 443].contains($0) ? nil : ":\($0)" } ?? ""
        return host.lowercased() + port + url.path
    }
}

/// Configuration locale de synchronisation BYOS E2EE, stockée dans `sync-config.json` (permissions 0600),
/// jamais dans `AppSettings` (UserDefaults) ni dans les exports de configuration.
struct SyncLocalConfig: Codable, Equatable, Sendable {
    var enabled = false
    var deviceId: String
    var deviceName: String
    /// Empreinte du Mac auquel cet identifiant appartient ; vide : pas encore notée. Ne quitte jamais ce fichier.
    var machine = ""
    var backend: SyncBackendKind = .folder
    var syncKeyBase64URL = ""
    /// Clés des coffres quittés : revenir à l'un d'eux la retrouve.
    var previousKeys: [String] = []
    var folderPath = ""
    var cloudflareAccountId = ""
    var useCustomS3Endpoint = false
    var s3 = S3SyncConfig()
    var webdav = WebDAVSyncConfig()
    var syncSharedSettings = true
    var sharedSettingsHash = ""
    var sharedSettingsUpdatedAt: Double = 0
    var sharedSettingsDirty = false
    /// Faux jusqu'à la première synchro : les réglages déjà présents dans le coffre l'emportent alors sur ceux de cet
    /// appareil, pour qu'un appareil qui rejoint le coffre n'impose pas ses réglages par défaut aux autres.
    var sharedSettingsAdopted = false
    /// Réglages du coffre que cette version ne connaît pas (autre plateforme, version plus récente), en JSON : renvoyés tels
    /// quels avec ceux de ce Mac, sinon son bloc les effacerait du coffre.
    var foreignSettings = ""

    static func defaultDeviceName() -> String {
        if let name = SCDynamicStoreCopyComputerName(nil, nil) as String?,
           !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return name
        }
        let host = ProcessInfo.processInfo.hostName
            .replacingOccurrences(of: ".local", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return host.isEmpty ? "Mac" : host
    }

    init(deviceId: String = UUID().uuidString, deviceName: String = SyncLocalConfig.defaultDeviceName()) {
        self.deviceId = deviceId
        self.deviceName = deviceName
    }

    /// Champ par champ : une valeur absente ou illisible prend sa valeur par défaut, les autres restent. Jamais un champ
    /// obligatoire de plus : les configurations déjà enregistrées ne l'ont pas.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init()
        enabled = c.tolerant(.enabled, enabled)
        deviceId = c.tolerant(.deviceId, deviceId)
        deviceName = c.tolerant(.deviceName, deviceName)
        machine = c.tolerant(.machine, machine)
        backend = c.tolerant(.backend, backend)
        syncKeyBase64URL = c.tolerant(.syncKeyBase64URL, syncKeyBase64URL)
        previousKeys = c.tolerant(.previousKeys, previousKeys)
        folderPath = c.tolerant(.folderPath, folderPath)
        cloudflareAccountId = c.tolerant(.cloudflareAccountId, cloudflareAccountId)
        useCustomS3Endpoint = c.tolerant(.useCustomS3Endpoint, useCustomS3Endpoint)
        s3 = c.tolerant(.s3, s3)
        webdav = c.tolerant(.webdav, webdav)
        syncSharedSettings = c.tolerant(.syncSharedSettings, syncSharedSettings)
        sharedSettingsHash = c.tolerant(.sharedSettingsHash, sharedSettingsHash)
        sharedSettingsUpdatedAt = c.tolerant(.sharedSettingsUpdatedAt, sharedSettingsUpdatedAt)
        sharedSettingsDirty = c.tolerant(.sharedSettingsDirty, sharedSettingsDirty)
        // Configuration d'une version précédente : ses réglages ont déjà été comparés au coffre s'ils ont un horodatage.
        sharedSettingsAdopted = c.tolerant(.sharedSettingsAdopted, sharedSettingsUpdatedAt > 0)
        foreignSettings = c.tolerant(.foreignSettings, foreignSettings)
    }

    /// Vrai si cette configuration vient d'un autre Mac (Assistant de migration, dossier recopié). Avec le même
    /// identifiant, les deux s'ignoreraient et écriraient les mêmes lots.
    func isCopied(on machineID: String) -> Bool { !machine.isEmpty && machine != mark(machineID) }

    mutating func sign(on machineID: String) { machine = mark(machineID) }

    /// L'identifiant de l'appareil sale l'empreinte : elle ne dit rien du Mac à qui lirait ce fichier.
    private func mark(_ machineID: String) -> String {
        SHA256.hash(data: Data("\(deviceId):\(machineID)".utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    /// Identifiant matériel de ce Mac.
    static func machineID() -> String? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPlatformExpertDevice"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        return IORegistryEntryCreateCFProperty(service, kIOPlatformUUIDKey as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? String
    }

    /// Change de coffre. L'ancienne clé reste dans le fichier : elle seule relit ce qu'elle a chiffré.
    mutating func replaceKey(with key: String) {
        let old = syncKeyBase64URL.trimmingCharacters(in: .whitespacesAndNewlines)
        previousKeys.removeAll { $0 == key || $0 == old }
        if !old.isEmpty, old != key { previousKeys.append(old) }
        syncKeyBase64URL = key
    }

    /// Clé du coffre ; nil : aucune, ou illisible.
    var key: SyncKey? { try? SyncKey(base64URL: syncKeyBase64URL) }

    var storage: SyncStorage {
        get {
            SyncStorage(backend: backend, folderPath: folderPath, cloudflareAccountId: cloudflareAccountId,
                        useCustomS3Endpoint: useCustomS3Endpoint, s3: s3, webdav: webdav)
        }
        set {
            backend = newValue.backend
            folderPath = newValue.folderPath
            cloudflareAccountId = newValue.cloudflareAccountId
            useCustomS3Endpoint = newValue.useCustomS3Endpoint
            s3 = newValue.s3
            webdav = newValue.webdav
        }
    }
}
