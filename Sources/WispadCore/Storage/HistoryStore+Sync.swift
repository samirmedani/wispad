import Foundation
import SQLite3

/// Côté base de la synchronisation (`WispadSyncEngine`) : ce qui attend l'envoi, ce qui a été reçu, où en est chaque
/// appareil.
extension HistoryStore {
    // MARK: Coffre

    /// Coffre auquel appartiennent la numérotation, la lecture des autres appareils et la boîte d'envoi.
    public struct SyncBinding: Codable, Equatable, Sendable {
        /// Identifiant du coffre, tiré de sa clé.
        public var vault: String
        /// Empreinte de son emplacement, jamais l'adresse.
        public var place: String
        /// Faux : coffre supposé, repris d'une version qui ne le notait pas.
        public var proven: Bool

        public init(vault: String, place: String, proven: Bool = true) {
            self.vault = vault
            self.place = place
            self.proven = proven
        }

        public func isSame(as other: SyncBinding) -> Bool { vault == other.vault && place == other.place }
    }

    public func syncBinding() throws -> SyncBinding? {
        try metadata("sync_vault").flatMap { try? JSONDecoder().decode(SyncBinding.self, from: Data($0.utf8)) }
    }

    func setSyncBindingOnQueue(_ binding: SyncBinding) throws {
        try setMetadataOnQueue("sync_vault", String(decoding: try JSONEncoder().encode(binding), as: UTF8.self))
    }

    /// Base déjà synchronisée par une version qui ne notait pas son coffre : c'est celui de la configuration actuelle, et
    /// rien ne repart de zéro. Sans effet sur une base jamais synchronisée, ou dont le coffre est déjà connu.
    /// - Parameter settingsAt: date des derniers réglages partagés avec ce coffre, 0 si ceux d'ici restent à y envoyer.
    /// - Returns: le coffre de cette base.
    @discardableResult
    public func resumeSync(in vault: SyncBinding, settingsAt: Double?) throws -> SyncBinding? {
        if let known = try syncBinding() { return known }
        guard try !query("SELECT 1 FROM sync_peers LIMIT 1;", map: { _ in true }).isEmpty else { return nil }
        let supposed = SyncBinding(vault: vault.vault, place: vault.place, proven: false)
        try transaction {
            try setSyncBindingOnQueue(supposed)
            try setMetadataOnQueue("sync_settings_at", settingsAt.map { String($0) })
        }
        return supposed
    }

    /// Premier passage dans un coffre : rien de ce que cette base sait d'un autre n'y vaut, et tout ce qu'elle contient
    /// reste à y envoyer. Une seule transaction : une coupure ne laisse jamais un état à moitié changé.
    func startSync(in binding: SyncBinding) throws {
        try transaction {
            try executeOnQueue("DELETE FROM sync_peers;")
            try sendEverythingOnQueue()
            for key in ["sync_last_push_at", "sync_settings_at", "sync_settings_received"] { try setMetadataOnQueue(key, nil) }
            try setSyncBindingOnQueue(binding)
        }
    }

    /// Coffre supposé, reconnu sur place.
    /// - Parameter isComplete: faux si ce que cette base y croit envoyé n'y est pas : tout repart, à la suite de ses lots.
    func confirmSync(in binding: SyncBinding, isComplete: Bool) throws {
        try transaction {
            if !isComplete {
                try sendEverythingOnQueue()
                if try metadataOnQueue("sync_settings_at") != nil { try setMetadataOnQueue("sync_settings_at", "0") }
            }
            try setSyncBindingOnQueue(binding)
        }
    }

    func sendEverythingOnQueue() throws {
        try executeOnQueue(
            """
            INSERT OR IGNORE INTO sync_outbox (entity_type, entity_id)
            SELECT 'dictation', id FROM dictations
            UNION SELECT 'dictionary', id FROM dictionary
            UNION SELECT 'refusal', term FROM learning_refusals
            UNION SELECT 'api_call', id FROM api_usage
            UNION SELECT entity_type, entity_id FROM sync_tombstones WHERE entity_type IN ('dictation', 'dictionary');
            """
        )
    }

    // MARK: Réglages partagés

    /// Date des réglages partagés les plus récents que ce coffre contient ; nil : aucun vu jusqu'ici.
    func syncSettingsDate() throws -> Double? {
        try metadata("sync_settings_at").flatMap(Double.init)
    }

    private func noteSyncSettingsOnQueue(_ date: Double) throws {
        let known = try metadataOnQueue("sync_settings_at").flatMap(Double.init)
        try setMetadataOnQueue("sync_settings_at", String(max(date, known ?? 0)))
    }

    /// Réglages d'un autre appareil, gardés dans la base jusqu'à leur application : le lot qui les portait ne sera pas relu.
    public struct ReceivedSettings: Codable, Equatable, Sendable {
        public var settings: SyncSharedSettings
        /// Premiers réglages vus dans ce coffre : ils l'emportent sur ceux d'ici, même plus récents.
        public var joins: Bool
    }

    public func receivedSettings() throws -> ReceivedSettings? {
        Self.receivedSettings(try metadata("sync_settings_received"))
    }

    private static func receivedSettings(_ json: String?) -> ReceivedSettings? {
        json.flatMap { try? JSONDecoder().decode(ReceivedSettings.self, from: Data($0.utf8)) }
    }

    /// Dans la transaction du lot : jamais un lot marqué comme lu dont les réglages seraient perdus.
    private func receiveSettingsOnQueue(_ settings: SyncSharedSettings) throws {
        let known = try metadataOnQueue("sync_settings_at").flatMap(Double.init)
        guard settings.updatedAt > known ?? -1 else { return }
        let joins = try known == nil || Self.receivedSettings(metadataOnQueue("sync_settings_received"))?.joins == true
        let received = try JSONEncoder().encode(ReceivedSettings(settings: settings, joins: joins))
        try setMetadataOnQueue("sync_settings_received", String(decoding: received, as: UTF8.self))
        try noteSyncSettingsOnQueue(settings.updatedAt)
    }

    /// Réglages appliqués. D'autres reçus entre-temps restent à appliquer.
    public func forgetReceivedSettings(_ applied: ReceivedSettings) throws {
        try transaction {
            guard try Self.receivedSettings(metadataOnQueue("sync_settings_received")) == applied else { return }
            try setMetadataOnQueue("sync_settings_received", nil)
        }
    }

    // MARK: Lecture des autres appareils

    /// Dernier lot écrit par cet appareil.
    func syncCursor(for deviceID: String) throws -> Int {
        try query("SELECT last_sequence FROM sync_peers WHERE device_id = ?;", bind: { bind(deviceID, at: 1, $0) }) {
            Int(sqlite3_column_int64($0, 0))
        }.first ?? 0
    }

    /// Où en est la lecture d'un autre appareil.
    struct SyncPeer: Equatable, Sendable {
        /// Dernier lot reçu : tous ceux d'avant l'ont été aussi, sauf `skipped`.
        var receivedThrough = 0
        /// Dernière lecture de la liste de ses lots.
        var listedAt: Date?
        /// Son lot suivant manque ou ne se lit pas, alors qu'il en existe après lui : depuis quand.
        var gapSince: Date?
        /// Lots attendus un jour puis laissés de côté, reçus s'ils finissent par arriver.
        var skipped = IndexSet()
    }

    func syncPeer(_ deviceID: String) throws -> SyncPeer {
        try queue.sync { try syncPeerOnQueue(deviceID) }
    }

    private func syncPeerOnQueue(_ deviceID: String) throws -> SyncPeer {
        try queryOnQueue(
            "SELECT received_through, listed_at, gap_since, skipped FROM sync_peers WHERE device_id = ?;", bind: { bind(deviceID, at: 1, $0) }
        ) {
            let skipped = optionalColumn(3, $0).flatMap { try? JSONDecoder().decode(IndexSet.self, from: Data($0.utf8)) }
            return SyncPeer(receivedThrough: Int(sqlite3_column_int64($0, 0)), listedAt: optionalDate(1, $0), gapSince: optionalDate(2, $0),
                            skipped: skipped ?? IndexSet())
        }.first ?? SyncPeer()
    }

    /// Note ce qu'un passage a appris d'un appareil sans rien en recevoir.
    func noteSyncPeer(_ deviceID: String, _ peer: SyncPeer) throws {
        try transaction { try setSyncPeerOnQueue(deviceID, peer, lastSequence: peer.receivedThrough) }
    }

    private func setSyncPeerOnQueue(_ deviceID: String, _ peer: SyncPeer, lastSequence: Int) throws {
        let skipped = peer.skipped.isEmpty ? nil : String(decoding: try JSONEncoder().encode(peer.skipped), as: UTF8.self)
        try runOnQueue(
            """
            INSERT INTO sync_peers (device_id, last_sequence, updated_at, received_through, listed_at, gap_since, skipped) VALUES (?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(device_id) DO UPDATE SET last_sequence = MAX(last_sequence, excluded.last_sequence), updated_at = excluded.updated_at,
                received_through = excluded.received_through, listed_at = excluded.listed_at, gap_since = excluded.gap_since,
                skipped = excluded.skipped;
            """
        ) { statement in
            bind(deviceID, at: 1, statement)
            sqlite3_bind_int64(statement, 2, Int64(lastSequence))
            sqlite3_bind_double(statement, 3, Date().timeIntervalSince1970)
            sqlite3_bind_int64(statement, 4, Int64(peer.receivedThrough))
            bindOptional(peer.listedAt, at: 5, statement)
            bindOptional(peer.gapSince, at: 6, statement)
            bindOptional(skipped, at: 7, statement)
        }
    }

    /// Cet identifiant devient celui d'un autre appareil : la base contient déjà tout ce qu'il avait envoyé.
    public func retireSyncIdentity(_ deviceID: String) throws {
        try run("UPDATE sync_peers SET received_through = last_sequence, gap_since = NULL, listed_at = NULL WHERE device_id = ?;") {
            bind(deviceID, at: 1, $0)
        }
    }

    /// Nom d'un autre appareil, tel que ses dernières dictées le donnent.
    func syncDeviceName(_ deviceID: String) throws -> String? {
        try query(
            "SELECT source_device_name FROM dictations WHERE source_device_id = ? AND source_device_name <> '' ORDER BY created_at DESC LIMIT 1;",
            bind: { bind(deviceID, at: 1, $0) }
        ) { column(0, $0) }.first
    }

    /// Panne de synchro en cours, gardée d'un lancement à l'autre : son début, et si la bulle l'a déjà dite.
    public struct SyncOutage: Codable, Equatable, Sendable {
        public var since: Date
        public var announced: Bool

        public init(since: Date, announced: Bool = false) {
            self.since = since
            self.announced = announced
        }
    }

    public func syncOutage() throws -> SyncOutage? {
        try metadata("sync_outage").flatMap { try? JSONDecoder().decode(SyncOutage.self, from: Data($0.utf8)) }
    }

    public func setSyncOutage(_ outage: SyncOutage?) throws {
        try setMetadata("sync_outage", outage.map { String(decoding: try JSONEncoder().encode($0), as: UTF8.self) })
    }

    /// Lot de mutations locales en attente d'envoi dans `sync_outbox`.
    public struct SyncOutboxBatch: Sendable {
        public var dictations: [SyncDictation]
        public var dictionary: [SyncDictionaryTerm]
        public var refusals: [SyncRefusal]
        public var apiCalls: [SyncApiCall] = []

        fileprivate var revisions: [(type: String, id: String, revision: String)] = []

        public var isEmpty: Bool {
            dictations.isEmpty && dictionary.isEmpty && refusals.isEmpty && apiCalls.isEmpty
        }
    }

    public func pendingSyncBatch(localDevice: DeviceIdentity, limit: Int = 500) throws -> SyncOutboxBatch {
        let cap = max(1, limit)
        let batchChunkSize = 400
        return try queue.sync {
            var remaining = cap
            var dictations: [SyncDictation] = []
            var terms: [SyncDictionaryTerm] = []
            var refusals: [SyncRefusal] = []

            var revisions: [(type: String, id: String, revision: String)] = []
            func pendingIDs(_ type: String) throws -> [String] {
                try queryOnQueue(
                    "SELECT entity_id, revision FROM sync_outbox WHERE entity_type = ? LIMIT ?;",
                    bind: {
                        bind(type, at: 1, $0)
                        sqlite3_bind_int64($0, 2, Int64(remaining))
                    }
                ) { statement in
                    let id = column(0, statement)
                    revisions.append((type, id, column(1, statement)))
                    return id
                }
            }

            func tombstonesMap(entityType: String, ids: [String]) throws -> [String: Double] {
                var result: [String: Double] = [:]
                for start in stride(from: 0, to: ids.count, by: batchChunkSize) {
                    let chunk = Array(ids[start..<min(ids.count, start + batchChunkSize)])
                    let marks = Array(repeating: "?", count: chunk.count).joined(separator: ",")
                    let rows: [(String, Double)] = try queryOnQueue(
                        "SELECT entity_id, deleted_at FROM sync_tombstones WHERE entity_type = ? AND entity_id IN (\(marks));",
                        cache: false,
                        bind: { statement in
                            bind(entityType, at: 1, statement)
                            for (offset, id) in chunk.enumerated() {
                                bind(id, at: Int32(offset + 2), statement)
                            }
                        }
                    ) { statement in
                        (column(0, statement), sqlite3_column_double(statement, 1))
                    }
                    for (id, deletedAt) in rows { result[id] = deletedAt }
                }
                return result
            }

            func clearMissingOutbox(entityType: String, ids: [String]) throws {
                for start in stride(from: 0, to: ids.count, by: batchChunkSize) {
                    let chunk = Array(ids[start..<min(ids.count, start + batchChunkSize)])
                    let marks = Array(repeating: "?", count: chunk.count).joined(separator: ",")
                    try runOnQueue(
                        "DELETE FROM sync_outbox WHERE entity_type = ? AND entity_id IN (\(marks));",
                        cache: false
                    ) { statement in
                        bind(entityType, at: 1, statement)
                        for (offset, id) in chunk.enumerated() {
                            bind(id, at: Int32(offset + 2), statement)
                        }
                    }
                }
            }

            let dictIDs = try pendingIDs("dictation")
            if !dictIDs.isEmpty {
                var liveByID: [String: SyncDictation] = [:]
                for start in stride(from: 0, to: dictIDs.count, by: batchChunkSize) {
                    let chunk = Array(dictIDs[start..<min(dictIDs.count, start + batchChunkSize)])
                    let marks = Array(repeating: "?", count: chunk.count).joined(separator: ",")
                    let rows: [SyncDictation] = try queryOnQueue(
                        """
                        SELECT id, created_at, final_text, raw_text, duration_seconds, word_count,
                            provider, model, target_app, target_bundle, usage_category, insertion_status,
                            source_device_id, source_device_name, source_device_platform, COALESCE(updated_at, created_at)
                        FROM dictations WHERE id IN (\(marks));
                        """,
                        cache: false,
                        bind: { statement in
                            for (offset, id) in chunk.enumerated() { bind(id, at: Int32(offset + 1), statement) }
                        }
                    ) { statement in
                        SyncDictation(
                            id: column(0, statement),
                            createdAt: sqlite3_column_double(statement, 1),
                            updatedAt: sqlite3_column_double(statement, 15),
                            deletedAt: nil,
                            finalText: column(2, statement),
                            rawText: column(3, statement),
                            durationSeconds: Self.duration(sqlite3_column_double(statement, 4)),
                            wordCount: Int(sqlite3_column_int(statement, 5)),
                            provider: column(6, statement),
                            model: column(7, statement),
                            targetApp: optionalColumn(8, statement),
                            targetBundle: optionalColumn(9, statement),
                            usageCategory: optionalColumn(10, statement),
                            insertionStatus: column(11, statement),
                            sourceDeviceId: optionalColumn(12, statement) ?? localDevice.deviceId,
                            sourceDeviceName: optionalColumn(13, statement) ?? localDevice.deviceName,
                            sourceDevicePlatform: optionalColumn(14, statement) ?? localDevice.platform.rawValue
                        )
                    }
                    for row in rows { liveByID[row.id] = row }
                }
                let missing = dictIDs.filter { liveByID[$0] == nil }
                let tombstones = missing.isEmpty ? [:] : try tombstonesMap(entityType: "dictation", ids: missing)
                var orphaned: [String] = []
                for id in dictIDs {
                    if let row = liveByID[id] {
                        dictations.append(row)
                    } else if let ts = tombstones[id] {
                        dictations.append(SyncDictation(
                            id: id, createdAt: ts, updatedAt: ts, deletedAt: ts,
                            finalText: "", rawText: "", durationSeconds: 0, wordCount: 0,
                            provider: "", model: "", insertionStatus: "deleted",
                            sourceDeviceId: localDevice.deviceId,
                            sourceDeviceName: localDevice.deviceName,
                            sourceDevicePlatform: localDevice.platform.rawValue
                        ))
                    } else {
                        orphaned.append(id)
                    }
                }
                if !orphaned.isEmpty { try clearMissingOutbox(entityType: "dictation", ids: orphaned) }
                remaining = max(0, remaining - dictations.count)
            }

            if remaining > 0 {
                let termIDs = try pendingIDs("dictionary")
                if !termIDs.isEmpty {
                    var liveByID: [String: SyncDictionaryTerm] = [:]
                    for start in stride(from: 0, to: termIDs.count, by: batchChunkSize) {
                        let chunk = Array(termIDs[start..<min(termIDs.count, start + batchChunkSize)])
                        let marks = Array(repeating: "?", count: chunk.count).joined(separator: ",")
                        let rows: [SyncDictionaryTerm] = try queryOnQueue(
                            """
                            SELECT id, term, created_at, COALESCE(confirmed_at, created_at), origin, judge_provider, judge_model, heard, source
                            FROM dictionary WHERE id IN (\(marks));
                            """,
                            cache: false,
                            bind: { statement in
                                for (offset, id) in chunk.enumerated() { bind(id, at: Int32(offset + 1), statement) }
                            }
                        ) { statement in
                            SyncDictionaryTerm(
                                id: column(0, statement),
                                term: column(1, statement),
                                createdAt: sqlite3_column_double(statement, 2),
                                updatedAt: sqlite3_column_double(statement, 3),
                                deletedAt: nil,
                                origin: optionalColumn(4, statement),
                                judgeProvider: optionalColumn(5, statement),
                                judgeModel: optionalColumn(6, statement),
                                heard: optionalColumn(7, statement),
                                source: optionalColumn(8, statement)
                            )
                        }
                        for row in rows { liveByID[row.id] = row }
                    }
                    let missing = termIDs.filter { liveByID[$0] == nil }
                    let tombstones = missing.isEmpty ? [:] : try tombstonesMap(entityType: "dictionary", ids: missing)
                    var orphaned: [String] = []
                    for id in termIDs {
                        if let row = liveByID[id] {
                            terms.append(row)
                        } else if let ts = tombstones[id] {
                            terms.append(SyncDictionaryTerm(id: id, term: "", createdAt: ts, updatedAt: ts, deletedAt: ts))
                        } else {
                            orphaned.append(id)
                        }
                    }
                    if !orphaned.isEmpty { try clearMissingOutbox(entityType: "dictionary", ids: orphaned) }
                    remaining = max(0, remaining - terms.count)
                }
            }

            if remaining > 0 {
                let refTerms = try pendingIDs("refusal")
                if !refTerms.isEmpty {
                    var refusalsByKey: [String: SyncRefusal] = [:]
                    for start in stride(from: 0, to: refTerms.count, by: batchChunkSize) {
                        let chunk = Array(refTerms[start..<min(refTerms.count, start + batchChunkSize)])
                        let marks = Array(repeating: "?", count: chunk.count).joined(separator: ",")
                        let rows: [SyncRefusal] = try queryOnQueue(
                            "SELECT term, created_at FROM learning_refusals WHERE term IN (\(marks));",
                            cache: false,
                            bind: { statement in
                                for (offset, term) in chunk.enumerated() { bind(term, at: Int32(offset + 1), statement) }
                            }
                        ) { statement in
                            SyncRefusal(term: column(0, statement), createdAt: sqlite3_column_double(statement, 1))
                        }
                        for row in rows { refusalsByKey[row.term.lowercased()] = row }
                    }
                    var orphaned: [String] = []
                    for term in refTerms {
                        if let row = refusalsByKey[term.lowercased()] {
                            refusals.append(row)
                        } else {
                            orphaned.append(term)
                        }
                    }
                    if !orphaned.isEmpty { try clearMissingOutbox(entityType: "refusal", ids: orphaned) }
                    remaining = max(0, remaining - refusals.count)
                }
            }

            var apiCalls: [SyncApiCall] = []
            if remaining > 0 {
                let callIDs = try pendingIDs("api_call")
                if !callIDs.isEmpty {
                    var callsByID: [String: SyncApiCall] = [:]
                    for start in stride(from: 0, to: callIDs.count, by: batchChunkSize) {
                        let chunk = Array(callIDs[start..<min(callIDs.count, start + batchChunkSize)])
                        let marks = Array(repeating: "?", count: chunk.count).joined(separator: ",")
                        let rows: [SyncApiCall] = try queryOnQueue(
                            """
                            SELECT id, created_at, api, model, audio_seconds, input_tokens, cached_tokens, output_tokens,
                                cost_usd, latency_ms, succeeded, fallback_from_api, fallback_stage, fallback_reason,
                                failure_cause, retry_of
                            FROM api_usage WHERE id IN (\(marks));
                            """,
                            cache: false,
                            bind: { statement in
                                for (offset, id) in chunk.enumerated() { bind(id, at: Int32(offset + 1), statement) }
                            }
                        ) { statement in
                            SyncApiCall(
                                id: column(0, statement),
                                createdAt: sqlite3_column_double(statement, 1),
                                api: column(2, statement),
                                model: column(3, statement),
                                audioSeconds: sqlite3_column_double(statement, 4),
                                inputTokens: Int(sqlite3_column_int64(statement, 5)),
                                cachedTokens: Int(sqlite3_column_int64(statement, 6)),
                                outputTokens: Int(sqlite3_column_int64(statement, 7)),
                                costUSD: sqlite3_column_type(statement, 8) == SQLITE_NULL
                                    ? nil : sqlite3_column_double(statement, 8),
                                latencyMs: Int(sqlite3_column_int64(statement, 9)),
                                succeeded: sqlite3_column_int(statement, 10) != 0,
                                fallbackFromAPI: optionalColumn(11, statement),
                                fallbackStage: optionalColumn(12, statement),
                                fallbackReason: optionalColumn(13, statement),
                                failureCause: optionalColumn(14, statement),
                                retryOf: optionalColumn(15, statement)
                            )
                        }
                        for row in rows { callsByID[row.id] = row }
                    }
                    var orphaned: [String] = []
                    for id in callIDs {
                        if let row = callsByID[id] {
                            apiCalls.append(row)
                        } else {
                            orphaned.append(id)
                        }
                    }
                    if !orphaned.isEmpty { try clearMissingOutbox(entityType: "api_call", ids: orphaned) }
                }
            }

            return SyncOutboxBatch(
                dictations: dictations, dictionary: terms, refusals: refusals, apiCalls: apiCalls, revisions: revisions
            )
        }
    }

    /// Éléments de ce Mac pas encore envoyés. Les réunions qu'une version 0.9 y aurait remises ne partent plus.
    public func pendingSyncCount() throws -> Int {
        try query("SELECT COUNT(*) FROM sync_outbox WHERE entity_type <> 'meeting';") { Int(sqlite3_column_int64($0, 0)) }.first ?? 0
    }

    /// Lot écrit dans le coffre : la boîte d'envoi, le numéro et l'heure avancent ensemble.
    func confirmSyncPush(_ batch: SyncOutboxBatch, settings: SyncSharedSettings? = nil, device deviceID: String, sequence: Int,
                         at timestamp: Double) throws {
        try transaction {
            // Une deuxième modification du même objet pendant le PUT reste à envoyer.
            for item in batch.revisions {
                try runOnQueue("DELETE FROM sync_outbox WHERE entity_type = ? AND entity_id = ? AND revision = ?;") {
                    bind(item.type, at: 1, $0)
                    bind(item.id, at: 2, $0)
                    bind(item.revision, at: 3, $0)
                }
            }
            try runOnQueue(
                """
                INSERT INTO sync_peers (device_id, last_sequence, updated_at) VALUES (?, ?, ?)
                ON CONFLICT(device_id) DO UPDATE SET last_sequence = excluded.last_sequence, updated_at = excluded.updated_at;
                """
            ) { statement in
                bind(deviceID, at: 1, statement)
                sqlite3_bind_int64(statement, 2, Int64(sequence))
                sqlite3_bind_double(statement, 3, timestamp)
            }
            // Lue par une version 0.9 réinstallée.
            try setMetadataOnQueue("sync_last_push_at", String(timestamp))
            if let settings { try noteSyncSettingsOnQueue(settings.updatedAt) }
        }
    }

    /// Ce qu'un lot reçu a changé dans la base.
    struct RemoteChanges: Equatable, Sendable {
        var dictations = 0
        var terms = 0
        var apiCalls = 0
        /// Dictées supprimées par l'autre appareil, comptées aussi dans `dictations`.
        var deleted: [DeletedDictation] = []
    }

    /// Applique un delta distant et avance le curseur de son appareil dans une unique transaction atomique SQLite
    /// (jamais de ré-ajout dans `sync_outbox` -> zéro boucle d'écho).
    /// - Parameter peer: où en est cet appareil une fois ce lot reçu ; nil : à ce lot.
    @discardableResult
    func applyRemoteDelta(
        _ delta: SyncDelta,
        peerDeviceID: String,
        sequence: Int,
        peer: SyncPeer? = nil
    ) throws -> RemoteChanges {
        try transaction {
            var changes = RemoteChanges()
            for item in delta.dictations { try applySyncedDictationOnQueue(item, into: &changes) }
            for term in delta.dictionary {
                if try applySyncedDictionaryTermOnQueue(term) { changes.terms += 1 }
            }
            for refusal in delta.refusals {
                try applySyncedRefusalOnQueue(refusal.term, createdAt: refusal.createdAt)
            }
            // Appels d'un autre appareil : comptés ici, jamais renvoyés (pas de `sync_outbox`), jamais en double.
            for call in delta.apiCalls ?? [] where !call.id.isEmpty && !call.api.isEmpty {
                try runOnQueue(
                    """
                    INSERT OR IGNORE INTO api_usage (
                        id, created_at, api, model, audio_seconds, input_tokens, cached_tokens,
                        output_tokens, cost_usd, latency_ms, succeeded,
                        fallback_from_api, fallback_stage, fallback_reason, failure_cause, retry_of
                    ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
                    """
                ) { statement in
                    bind(call.id, at: 1, statement)
                    sqlite3_bind_double(statement, 2, call.createdAt)
                    bind(call.api, at: 3, statement)
                    bind(call.model, at: 4, statement)
                    sqlite3_bind_double(statement, 5, call.audioSeconds)
                    sqlite3_bind_int64(statement, 6, Int64(call.inputTokens))
                    sqlite3_bind_int64(statement, 7, Int64(call.cachedTokens))
                    sqlite3_bind_int64(statement, 8, Int64(call.outputTokens))
                    if let cost = call.costUSD {
                        sqlite3_bind_double(statement, 9, cost)
                    } else {
                        sqlite3_bind_null(statement, 9)
                    }
                    sqlite3_bind_int64(statement, 10, Int64(call.latencyMs))
                    sqlite3_bind_int(statement, 11, call.succeeded ? 1 : 0)
                    bindOptional(call.fallbackFromAPI, at: 12, statement)
                    bindOptional(call.fallbackStage, at: 13, statement)
                    bindOptional(call.fallbackReason, at: 14, statement)
                    bindOptional(call.failureCause, at: 15, statement)
                    bindOptional(call.retryOf, at: 16, statement)
                }
                if changesOnQueue > 0 { changes.apiCalls += 1 } else { try clearOutboxOnQueue(entityType: "api_call", entityID: call.id) }
            }
            try setSyncPeerOnQueue(peerDeviceID, peer ?? SyncPeer(receivedThrough: sequence), lastSequence: sequence)
            if let settings = delta.sharedSettings { try receiveSettingsOnQueue(settings) }
            return changes
        }
    }

    /// Fusionne une dictée reçue par synchro : préserve l'audio local s'il existe déjà, sinon laisse
    /// `audio_path = NULL` et conserve `source_device_name` / `source_device_platform`.
    private func applySyncedDictationOnQueue(_ item: SyncDictation, into changes: inout RemoteChanges) throws {
        if let deletedAt = item.deletedAt {
            let existing = try queryOnQueue(
                "SELECT COALESCE(updated_at, created_at), audio_path FROM dictations WHERE id = ?;",
                bind: { bind(item.id, at: 1, $0) }
            ) { (updated: sqlite3_column_double($0, 0), audio: optionalColumn(1, $0)) }.first
            if let existing, existing.updated > deletedAt { return }
            try runOnQueue("DELETE FROM dictations WHERE id = ?;") { bind(item.id, at: 1, $0) }
            try recordTombstoneOnQueue(entityType: "dictation", entityID: item.id, at: deletedAt)
            try clearOutboxOnQueue(entityType: "dictation", entityID: item.id)
            if let existing {
                changes.dictations += 1
                changes.deleted.append(DeletedDictation(id: item.id, audioPath: existing.audio))
            }
            return
        }
        let localTombstone = try queryOnQueue(
            "SELECT deleted_at FROM sync_tombstones WHERE entity_type = 'dictation' AND entity_id = ?;",
            bind: { bind(item.id, at: 1, $0) }
        ) { sqlite3_column_double($0, 0) }.first
        if let localTombstone, localTombstone >= item.updatedAt { return }

        let existing = try queryOnQueue(
            "SELECT COALESCE(updated_at, created_at) FROM dictations WHERE id = ?;", bind: { bind(item.id, at: 1, $0) }
        ) { sqlite3_column_double($0, 0) }.first
        if let existing, existing >= item.updatedAt {
            // Même version : elle est déjà dans le coffre, inutile de l'y renvoyer.
            if existing == item.updatedAt { try clearOutboxOnQueue(entityType: "dictation", entityID: item.id) }
            return
        }

        try runOnQueue(
            """
            INSERT INTO dictations (
                id, created_at, final_text, raw_text, duration_seconds, word_count,
                provider, model, target_app, target_bundle, usage_category,
                insertion_status, audio_path, audio_expires_at, alternative_text,
                source_device_id, source_device_name, source_device_platform, updated_at
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, NULL, NULL, NULL, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET
                final_text = excluded.final_text,
                raw_text = excluded.raw_text,
                word_count = excluded.word_count,
                target_app = COALESCE(excluded.target_app, dictations.target_app),
                target_bundle = COALESCE(excluded.target_bundle, dictations.target_bundle),
                usage_category = COALESCE(excluded.usage_category, dictations.usage_category),
                insertion_status = excluded.insertion_status,
                source_device_id = COALESCE(dictations.source_device_id, excluded.source_device_id),
                source_device_name = COALESCE(dictations.source_device_name, excluded.source_device_name),
                source_device_platform = COALESCE(dictations.source_device_platform, excluded.source_device_platform),
                updated_at = excluded.updated_at;
            """
        ) { statement in
            bind(item.id, at: 1, statement)
            sqlite3_bind_double(statement, 2, item.createdAt)
            bind(item.finalText, at: 3, statement)
            bind(item.rawText, at: 4, statement)
            sqlite3_bind_double(statement, 5, Self.duration(item.durationSeconds))
            sqlite3_bind_int(statement, 6, Int32(clamping: item.wordCount))
            bind(item.provider, at: 7, statement)
            bind(item.model, at: 8, statement)
            bindOptional(item.targetApp, at: 9, statement)
            bindOptional(item.targetBundle, at: 10, statement)
            bindOptional(item.usageCategory, at: 11, statement)
            bind(item.insertionStatus, at: 12, statement)
            bind(item.sourceDeviceId, at: 13, statement)
            bind(item.sourceDeviceName, at: 14, statement)
            bind(item.sourceDevicePlatform, at: 15, statement)
            sqlite3_bind_double(statement, 16, item.updatedAt)
        }
        try clearOutboxOnQueue(entityType: "dictation", entityID: item.id)
        changes.dictations += 1
    }

    private func applySyncedDictionaryTermOnQueue(_ item: SyncDictionaryTerm) throws -> Bool {
        if let deletedAt = item.deletedAt {
            let existing = try queryOnQueue("SELECT COALESCE(confirmed_at, created_at) FROM dictionary WHERE id = ?;", bind: { bind(item.id, at: 1, $0) }) {
                sqlite3_column_double($0, 0)
            }.first
            if let existing, existing > deletedAt { return false }
            try runOnQueue("DELETE FROM dictionary WHERE id = ?;") { bind(item.id, at: 1, $0) }
            try recordTombstoneOnQueue(entityType: "dictionary", entityID: item.id, at: deletedAt)
            try clearOutboxOnQueue(entityType: "dictionary", entityID: item.id)
            return existing != nil
        }
        let localTombstone = try queryOnQueue(
            "SELECT deleted_at FROM sync_tombstones WHERE entity_type = 'dictionary' AND entity_id = ?;",
            bind: { bind(item.id, at: 1, $0) }
        ) { sqlite3_column_double($0, 0) }.first
        if let localTombstone, localTombstone >= item.updatedAt { return false }

        let cleaned = item.term.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return false }
        let conflictOther = try queryOnQueue(
            "SELECT id FROM dictionary WHERE term = ? COLLATE NOCASE AND id <> ? LIMIT 1;",
            bind: { bind(cleaned, at: 1, $0); bind(item.id, at: 2, $0) }
        ) { column(0, $0) }.first
        guard conflictOther == nil else { return false }

        let existing = try queryOnQueue("SELECT term FROM dictionary WHERE id = ?;", bind: { bind(item.id, at: 1, $0) }) {
            column(0, $0)
        }.first
        if existing == cleaned { return false }

        try runOnQueue(
            """
            INSERT INTO dictionary (id, term, created_at, origin, judge_provider, judge_model, heard, source)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET
                term = excluded.term,
                origin = COALESCE(dictionary.origin, excluded.origin),
                judge_provider = COALESCE(dictionary.judge_provider, excluded.judge_provider),
                judge_model = COALESCE(dictionary.judge_model, excluded.judge_model),
                heard = COALESCE(dictionary.heard, excluded.heard),
                source = COALESCE(dictionary.source, excluded.source);
            """
        ) { statement in
            bind(item.id, at: 1, statement)
            bind(cleaned, at: 2, statement)
            sqlite3_bind_double(statement, 3, item.createdAt)
            bindOptional(item.origin, at: 4, statement)
            bindOptional(item.judgeProvider, at: 5, statement)
            bindOptional(item.judgeModel, at: 6, statement)
            bindOptional(item.heard, at: 7, statement)
            bindOptional(item.source, at: 8, statement)
        }
        try clearOutboxOnQueue(entityType: "dictionary", entityID: item.id)
        return true
    }

    private func applySyncedRefusalOnQueue(_ term: String, createdAt: Double) throws {
        let cleaned = term.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return }
        try runOnQueue("INSERT OR IGNORE INTO learning_refusals (term, created_at) VALUES (?, ?);") { statement in
            bind(cleaned, at: 1, statement)
            sqlite3_bind_double(statement, 2, createdAt)
        }
        try clearOutboxOnQueue(entityType: "refusal", entityID: cleaned)
    }

    /// Date d'une nouvelle version d'une dictée : l'heure d'ici, ou juste après la version qu'elle remplace quand l'horloge de
    /// l'autre appareil avance. Datée d'avant, elle serait ignorée partout et l'ancienne version reviendrait.
    static let newVersionDate = "MAX(?, COALESCE(updated_at, created_at) + 0.001)"

    /// Suppression à transmettre, notée juste avant d'effacer la ligne.
    /// - Parameter id: nil : toutes les dictées.
    func recordDictationDeletionOnQueue(id: String?) throws {
        let rows = "FROM dictations WHERE \(id == nil ? "true" : "id = ?")"
        try runOnQueue(
            """
            INSERT INTO sync_tombstones (entity_type, entity_id, deleted_at) SELECT 'dictation', id, \(Self.newVersionDate) \(rows)
            ON CONFLICT(entity_type, entity_id) DO UPDATE SET deleted_at = MAX(sync_tombstones.deleted_at, excluded.deleted_at);
            """
        ) {
            sqlite3_bind_double($0, 1, Date().timeIntervalSince1970)
            if let id { bind(id, at: 2, $0) }
        }
        try runOnQueue(
            """
            INSERT INTO sync_outbox (entity_type, entity_id, revision) SELECT 'dictation', id, hex(randomblob(16)) \(rows)
            ON CONFLICT(entity_type, entity_id) DO UPDATE SET revision = excluded.revision;
            """
        ) { if let id { bind(id, at: 1, $0) } }
    }

    func markOutboxOnQueue(entityType: String, entityID: String) throws {
        try runOnQueue(
            """
            INSERT INTO sync_outbox (entity_type, entity_id, revision) VALUES (?, ?, hex(randomblob(16)))
            ON CONFLICT(entity_type, entity_id) DO UPDATE SET revision = excluded.revision;
            """
        ) { statement in
            bind(entityType, at: 1, statement)
            bind(entityID, at: 2, statement)
        }
    }

    private func clearOutboxOnQueue(entityType: String, entityID: String) throws {
        try runOnQueue("DELETE FROM sync_outbox WHERE entity_type = ? AND entity_id = ?;") { statement in
            bind(entityType, at: 1, statement)
            bind(entityID, at: 2, statement)
        }
    }

    func recordTombstoneOnQueue(entityType: String, entityID: String, at timestamp: Double) throws {
        try runOnQueue(
            """
            INSERT INTO sync_tombstones (entity_type, entity_id, deleted_at) VALUES (?, ?, ?)
            ON CONFLICT(entity_type, entity_id) DO UPDATE SET deleted_at = MAX(sync_tombstones.deleted_at, excluded.deleted_at);
            """
        ) { statement in
            bind(entityType, at: 1, statement)
            bind(entityID, at: 2, statement)
            sqlite3_bind_double(statement, 3, timestamp)
        }
    }
}
