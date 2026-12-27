import Foundation
import SQLite3

/// Copie saine de la base, une seule, à côté d'elle : faite avant chaque évolution, puis chaque jour. Une base qui ne se
/// lit plus est remplacée, au lieu d'empêcher Wispad de s'ouvrir. Tout ce qui écrit ici attend le disque : hors du fil
/// principal, sauf pour ouvrir.
public struct HistoryBackup: Sendable {
    /// Comment une base abîmée a été remplacée.
    public enum Rescue: Equatable, Sendable {
        /// Tout s'y lisait encore (seul un index était abîmé, par exemple) : rien n'est perdu.
        case repaired
        /// Reprise ligne par ligne, la copie comblant les trous : quelques dictées peuvent manquer.
        case partial
        /// Aucune dictée ne s'y lisait : repartie de la copie de cette date.
        case restored(Date)
        /// Ni base lisible ni copie : historique vide.
        case empty
    }

    /// L'entretien passe chaque jour (`AppModel.startUpkeep`) : à 24 h pile, quelques secondes d'avance feraient sauter un jour.
    static let period: TimeInterval = 20 * 3_600
    /// La base abîmée reste à côté ce temps-là, pour qui voudrait en tirer davantage.
    static let asideLifetime: TimeInterval = 30 * 86_400
    /// Plus grosse, la copie ne part pas dans Time Machine : la base y est déjà.
    var backedUpSize = 50_000_000

    private let database: URL
    private var files: FileManager { .default }

    public init(database: URL) { self.database = database }

    var copy: URL { sibling("copie.sqlite") }
    /// Dossier où une copie s'écrit avant d'être mise en place.
    private var staging: URL { sibling("provisoire") }
    /// Remplacement d'une base abîmée, en préparation.
    private var ready: URL { sibling("reparee.sqlite") }

    private func sibling(_ suffix: String) -> URL { database.deletingPathExtension().appendingPathExtension(suffix) }

    // MARK: Copier

    /// Date de ce que la copie contient ; nil : aucune copie.
    public var date: Date? {
        try? files.attributesOfItem(atPath: copy.path)[.modificationDate] as? Date
    }

    /// Base d'une version précédente, que l'ouverture va faire évoluer.
    public var isDueBeforeOpening: Bool {
        guard files.fileExists(atPath: database.path), let version = try? HistoryStore(opening: database.path).schemaVersion() else { return false }
        return version < HistoryStore.schemaVersion
    }

    /// Une copie de la veille, ou qui garde encore ce que la base a supprimé depuis.
    public func isDue(for store: HistoryStore, now: Date = Date()) -> Bool {
        guard let date else { return true }
        let deleted = (try? store.lastDeletion()) ?? nil
        return now.timeIntervalSince(date) >= Self.period || deleted.map { $0 >= date } == true
    }

    /// Remplace la copie. Une base abîmée ne remplace jamais une copie saine.
    public func make(now: Date = Date()) throws {
        guard try HistoryStore(opening: database.path).isSound() else { throw StoreError.damaged("base abîmée") }
        try? files.removeItem(at: staging)
        defer { try? files.removeItem(at: staging) }
        // SQLite crée lui-même le fichier, lisible par les autres comptes : son dossier leur est fermé.
        try files.createDirectory(at: staging, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        var staged = staging.appendingPathComponent("base.sqlite")
        try HistoryStore(opening: database.path).write(into: staged.path)
        guard try HistoryStore(opening: staged.path).isSound() else { throw StoreError.damaged("copie illisible") }
        // Date du début : une suppression faite pendant la copie la rend à refaire.
        try files.setAttributes([.posixPermissions: 0o600, .modificationDate: now], ofItemAtPath: staged.path)
        var values = URLResourceValues()
        values.isExcludedFromBackup = (try staged.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) > backedUpSize
        try? staged.setResourceValues(values)
        guard rename(staged.path, copy.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
    }

    // MARK: Ouvrir

    /// Ouvre la base. Illisible, elle est mise de côté et remplacée ; tout autre refus (disque plein, base occupée) est rendu tel
    /// quel, sans toucher à rien.
    public func open() throws -> (store: HistoryStore, rescue: Rescue?) {
        do {
            // Vérifiée avant toute écriture : une base abîmée n'évolue pas.
            if files.fileExists(atPath: database.path), try !HistoryStore(opening: database.path).isSound() { throw StoreError.damaged("base abîmée") }
            return (try HistoryStore(path: database.path), nil)
        } catch StoreError.damaged {
            let rescue = try prepareReplacement()
            try replaceDatabase()
            return (try HistoryStore(path: database.path), rescue)
        }
    }

    /// Prépare le remplacement en entier avant de toucher à la base : un disque plein la laisse en place.
    private func prepareReplacement() throws -> Rescue {
        remove(ready)
        let store = try HistoryStore(path: ready.path)
        let found = try store.recover(from: database, copy: date == nil ? nil : copy)
        // Fermée avec tout dans un seul fichier, qui changera seul de nom.
        try store.emptyJournal()
        if found.isWhole { return .repaired }
        if found.dictations > 0 { return .partial }
        return try date.flatMap { try store.isEmpty() ? nil : .restored($0) } ?? .empty
    }

    /// La base abîmée reçoit un second nom, puis son remplacement prend sa place d'un seul geste : jamais un instant sans base.
    private func replaceDatabase() throws {
        let aside = sibling("illisible-\(Int(Date().timeIntervalSince1970)).sqlite")
        do { try files.linkItem(at: database, to: aside) } catch { try files.moveItem(at: database, to: aside) }
        // Le journal suit sa base : appliqué à une autre, il l'abîmerait.
        if files.fileExists(atPath: database.path + "-wal") {
            try files.moveItem(atPath: database.path + "-wal", toPath: aside.path + "-wal")
        }
        try? files.removeItem(atPath: database.path + "-shm")
        guard rename(ready.path, database.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
    }

    private func remove(_ base: URL) {
        for suffix in ["", "-wal", "-shm"] { try? files.removeItem(atPath: base.path + suffix) }
    }

    // MARK: Nettoyer

    /// Bases mises de côté, encore là.
    public var asides: [URL] {
        let prefix = sibling("illisible-").lastPathComponent
        return ((try? files.contentsOfDirectory(at: database.deletingLastPathComponent(), includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.lastPathComponent.hasPrefix(prefix) && $0.pathExtension == "sqlite" }
    }

    /// Efface les bases mises de côté depuis longtemps, et celles qui gardent encore un texte supprimé.
    /// - Parameters:
    ///   - deleted: date du plus ancien texte supprimé.
    ///   - everything: tout l'historique est supprimé ; la copie part aussi.
    public func clean(deleted: Date? = nil, everything: Bool = false, now: Date = Date()) {
        // Travail coupé par une fermeture de l'app.
        try? files.removeItem(at: staging)
        remove(ready)
        for aside in asides {
            let stamp = aside.deletingPathExtension().lastPathComponent.split(separator: "-").last.flatMap { TimeInterval($0) } ?? 0
            // Son nom compte en secondes entières.
            let holdsDeleted = deleted.map { $0.timeIntervalSince1970 < stamp + 1 } ?? false
            if everything || holdsDeleted || now.timeIntervalSince1970 - stamp > Self.asideLifetime { remove(aside) }
        }
        if everything { try? files.removeItem(at: copy) }
    }
}

extension HistoryStore {
    /// Version de la base sur le disque ; 0 avant la 1.0.
    func schemaVersion() throws -> Int { try query("PRAGMA user_version;") { Int(sqlite3_column_int64($0, 0)) }.first ?? 0 }

    /// Vrai si toutes les pages se lisent.
    func isSound() throws -> Bool { try query("PRAGMA quick_check(1);") { column(0, $0) } == ["ok"] }

    /// Écrit la base dans un nouveau fichier, sans arrêter les écritures de l'app.
    func write(into path: String) throws { try run("VACUUM INTO ?;") { bind(path, at: 1, $0) } }

    func lastDeletion() throws -> Date? {
        try query("SELECT MAX(deleted_at) FROM sync_tombstones;") { optionalDate(0, $0) }.first ?? nil
    }

    func isEmpty() throws -> Bool { try query("SELECT 1 FROM dictations LIMIT 1;") { _ in true }.isEmpty }

    /// Reprend dans cette base toute neuve ce qui se lit encore dans une base abîmée ; sa copie comble les trous.
    /// - Returns: nombre de dictées lues dans la base abîmée ; `isWhole` : il n'y manquait rien.
    func recover(from damaged: URL, copy: URL?) throws -> (dictations: Int, isWhole: Bool) {
        try queue.sync {
            // Une table peut passer avant celle dont elle dépend.
            try executeOnQueue("PRAGMA foreign_keys = OFF;")
            defer { try? executeOnQueue("PRAGMA foreign_keys = ON;") }
            // Marqueurs de la base reprise : ses évolutions qui manquent se feront à l'ouverture.
            try executeOnQueue("DELETE FROM app_metadata;")
            var lost = try queryOnQueue("SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'sqlite_%';", map: { column(0, $0) })
            var dictations = 0
            try attach(damaged) {
                lost = try lost.filter { table in
                    let found = try copyRowsOnQueue(of: table)
                    if table == "dictations" { dictations = found.count }
                    return !found.isWhole
                }
            }
            guard !lost.isEmpty else { return (dictations, true) }
            if let copy { try attach(copy) { for table in lost { _ = try copyRowsOnQueue(of: table) } } }
            // Supprimé depuis la copie.
            for (table, type, version) in [("dictations", "dictation", "COALESCE(updated_at, created_at)"), ("dictionary", "dictionary", "created_at")] {
                try executeOnQueue("""
                    DELETE FROM \(table) WHERE EXISTS (SELECT 1 FROM sync_tombstones
                        WHERE entity_type = '\(type)' AND entity_id = \(table).id AND deleted_at >= \(version));
                    """)
            }
            try executeOnQueue("DELETE FROM dictation_traces WHERE dictation_id NOT IN (SELECT id FROM dictations);")
            // Boîte d'envoi incomplète : tout repart vers le coffre, où ce qui y est déjà sera reconnu.
            if lost.contains("sync_outbox") { try sendEverythingOnQueue() }
            return (dictations, false)
        }
    }

    /// Ouvre une autre base à côté de celle-ci, sous le nom `source`. Ne fait rien si elle n'a plus rien de lisible.
    private func attach(_ base: URL, _ work: () throws -> Void) throws {
        do {
            try runOnQueue("ATTACH DATABASE ? AS source;", cache: false) { bind(base.path, at: 1, $0) }
        } catch StoreError.damaged { return }
        defer { try? executeOnQueue("DETACH DATABASE source;") }
        try work()
    }

    /// Copie les lignes de `source` absentes d'ici. Par paquets, puis une par une dans un paquet abîmé : une page perdue
    /// n'emporte que ses lignes.
    private func copyRowsOnQueue(of table: String) throws -> (count: Int, isWhole: Bool) {
        func columns(_ base: String) throws -> [String] { try queryOnQueue("PRAGMA \(base).table_info(\(table));", cache: false) { column(1, $0) } }
        let known = Set(try columns("main"))
        guard let names = try? columns("source").filter(known.contains).joined(separator: ", ") else { return (0, false) }
        // Table plus récente que la base reprise.
        guard !names.isEmpty else { return (0, true) }
        // L'index connaît les lignes d'une page perdue ; la table, lue par chaque bout, celles d'un index perdu.
        var rows = Set<Int64>(), isWhole = false
        for order in ["INDEXED BY sqlite_autoindex_\(table)_1", "NOT INDEXED ORDER BY rowid DESC", "NOT INDEXED ORDER BY rowid"] {
            isWhole = (try? queryOnQueue("SELECT rowid FROM source.\(table) \(order);", cache: false) { rows.insert(sqlite3_column_int64($0, 0)) }) != nil
        }
        var count = 0
        func copy(_ first: Int64, _ last: Int64) throws -> Bool {
            do {
                try runOnQueue("INSERT OR IGNORE INTO main.\(table) (\(names)) SELECT \(names) FROM source.\(table) WHERE rowid BETWEEN ? AND ?;") {
                    sqlite3_bind_int64($0, 1, first)
                    sqlite3_bind_int64($0, 2, last)
                }
                count += changesOnQueue
                return true
            } catch StoreError.damaged { return false }
        }
        let sorted = rows.sorted()
        for start in stride(from: 0, to: sorted.count, by: 500) {
            let batch = sorted[start..<min(start + 500, sorted.count)]
            guard let first = batch.first, let last = batch.last, try !copy(first, last) else { continue }
            for row in batch { _ = try copy(row, row) }
        }
        return (count, isWhole && count == rows.count)
    }
}
