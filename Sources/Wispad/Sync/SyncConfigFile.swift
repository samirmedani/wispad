import Foundation
import os
import WispadCore

/// `sync-config.json` : la clé du coffre n'est écrite nulle part ailleurs sur ce Mac. Un fichier abîmé est mis de côté avant
/// d'être remplacé, et ce que cette version n'y comprend pas reste tel quel.
@MainActor
final class SyncConfigFile {
    private let url: URL
    /// Ce que contient le fichier, et ce que cette version en a lu.
    private var stored: [String: Any] = [:]
    private var read: [String: Any] = [:]
    /// Vrai : le fichier trouvé au lancement était abîmé, sa copie est à côté.
    private(set) var wasDamaged = false
    /// Une écriture à la fois, dans l'ordre des demandes : la dernière valeur gagne.
    private let queue = DispatchQueue(label: "wispad.sync-config", qos: .utility)
    nonisolated private static let log = Logger.wispad("synchro")

    init(url: URL) {
        self.url = url
    }

    /// Configuration enregistrée ; nil : aucune, ou plus rien de lisible.
    func load() -> SyncLocalConfig? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let block = (try? Data(contentsOf: url)).flatMap(StoredJSON.object(from:))
        if block?.intact != true { setAside() }
        guard let object = block?.object, let data = try? JSONSerialization.data(withJSONObject: object),
              let config = try? JSONDecoder().decode(SyncLocalConfig.self, from: data) else { return nil }
        (stored, read) = (object, Self.object(config))
        // Identité nouvelle : la même au prochain lancement.
        if !(object["deviceId"] is String) { save(config) }
        return config
    }

    /// Écrit hors du fil principal.
    func save(_ config: SyncLocalConfig) {
        let current = Self.object(config)
        stored = StoredJSON.merged(stored: stored, read: read, current: current) as? [String: Any] ?? current
        read = current
        guard let data = try? JSONSerialization.data(withJSONObject: stored, options: [.prettyPrinted, .sortedKeys]) else { return }
        queue.async { [url] in Self.write(data, to: url) }
    }

    /// Attend la dernière écriture, avant de quitter.
    func flush() { queue.sync {} }

    private static func object(_ config: SyncLocalConfig) -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: JSONEncoder().encode(config))) as? [String: Any] ?? [:]
    }

    /// Jamais écrasée : elle contient peut-être la seule clé du coffre.
    private func setAside() {
        wasDamaged = true
        let date = Date().formatted(.iso8601.dateSeparator(.omitted).timeSeparator(.omitted))
        let copy = url.deletingLastPathComponent().appendingPathComponent("sync-config.illisible-\(date).json")
        do {
            // Sans droit de lecture, elle se déplace encore.
            do { try FileManager.default.copyItem(at: url, to: copy) } catch { try FileManager.default.moveItem(at: url, to: copy) }
            Self.log.error("sync-config abîmé, copie gardée")
        } catch {
            Self.log.error("sync-config abîmé, copie impossible")
        }
    }

    /// Remplacement en un geste, réservé à cet utilisateur dès la création du fichier provisoire.
    nonisolated private static func write(_ data: Data, to url: URL) {
        let fm = FileManager.default, folder = url.deletingLastPathComponent()
        let staged = folder.appendingPathComponent(".sync-config-\(UUID().uuidString).json")
        do {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            guard fm.createFile(atPath: staged.path, contents: data, attributes: [.posixPermissions: 0o600]) else {
                throw CocoaError(.fileWriteNoPermission)
            }
            if fm.fileExists(atPath: url.path) {
                _ = try fm.replaceItemAt(url, withItemAt: staged)
            } else {
                try fm.moveItem(at: staged, to: url)
            }
            try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        } catch {
            try? fm.removeItem(at: staged)
            log.error("écriture sync-config impossible")
        }
    }
}
