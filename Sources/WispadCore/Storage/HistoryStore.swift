import Foundation
import SQLite3

public struct DictationRecord: Identifiable, Equatable, Sendable {
    public var id: String
    public var createdAt: Date
    public var finalText: String
    public var rawText: String
    public var durationSeconds: Double
    public var wordCount: Int
    public var provider: String
    public var model: String
    public var targetApp: String?
    public var targetBundle: String?
    public var usageCategory: String?
    public var insertionStatus: String
    public var audioPath: String?
    public var audioExpiresAt: Date?
    /// Autre écoute du même audio (le flux en direct) quand le fichier retenu dit autre chose. Reste sur le Mac,
    /// comme le texte : elle sert à comprendre un désaccord et au banc des erreurs signalées.
    public var alternativeText: String?
    /// Appareil d'origine de la dictée (rempli pour la synchro multiplateforme ; l'audio reste local sur cet appareil).
    public var sourceDeviceID: String?
    public var sourceDeviceName: String?
    public var sourceDevicePlatform: String?

    public init(
        id: String = UUID().uuidString,
        createdAt: Date = Date(),
        finalText: String,
        rawText: String,
        durationSeconds: Double,
        wordCount: Int,
        provider: String,
        model: String,
        targetApp: String? = nil,
        targetBundle: String? = nil,
        usageCategory: String? = nil,
        insertionStatus: String,
        audioPath: String? = nil,
        audioExpiresAt: Date? = nil,
        alternativeText: String? = nil,
        sourceDeviceID: String? = nil,
        sourceDeviceName: String? = nil,
        sourceDevicePlatform: String? = nil
    ) {
        self.id = id
        self.createdAt = createdAt
        self.finalText = finalText
        self.rawText = rawText
        self.durationSeconds = durationSeconds
        self.wordCount = wordCount
        self.provider = provider
        self.model = model
        self.targetApp = targetApp
        self.targetBundle = targetBundle
        self.usageCategory = usageCategory
        self.insertionStatus = insertionStatus
        self.audioPath = audioPath
        self.audioExpiresAt = audioExpiresAt
        self.alternativeText = alternativeText
        self.sourceDeviceID = sourceDeviceID
        self.sourceDeviceName = sourceDeviceName
        self.sourceDevicePlatform = sourceDevicePlatform
    }

    /// Vrai si cette dictée a été enregistrée sur un autre appareil (synchro texte seul, audio resté là-bas).
    public func isFromRemoteDevice(localDeviceID: String?) -> Bool {
        guard let source = sourceDeviceID, !source.isEmpty else { return false }
        return source != localDeviceID
    }
}

public struct DictionaryEntry: Identifiable, Equatable, Sendable {
    public var id: String
    public var term: String
    public var createdAt: Date
    /// Qui a ajouté le mot ; `.unknown` pour un mot d'avant le suivi de l'origine.
    public var origin: DictionaryOrigin
    /// Ce que la reconnaissance avait écrit à la place du terme (« revenu quatre » pour « RevenueCat »), quand le
    /// terme vient d'une correction ; nil sinon.
    public var heard: String?
    /// D'où vient le terme, en plus de qui l'a décidé ; nil pour un mot tapé ou d'avant ce suivi.
    public var source: DictionarySource?

    public init(id: String = UUID().uuidString, term: String, createdAt: Date = Date(),
                origin: DictionaryOrigin = .unknown,
                heard: String? = nil, source: DictionarySource? = nil) {
        self.id = id
        self.term = term
        self.createdAt = createdAt
        self.origin = origin
        self.heard = heard
        self.source = source
    }
}

public enum StoreError: Error, CustomStringConvertible {
    case message(String)
    /// La base ne se lit plus : fichier abîmé, ou qui n'en est pas une.
    case damaged(String)

    public var description: String {
        switch self {
        case .message(let message), .damaged(let message): return message
        }
    }
}

public final class HistoryStore: @unchecked Sendable {
    private static let busyTimeout: Int32 = 2_000
    private var db: OpaquePointer?
    let queue = DispatchQueue(label: "com.yatofix.wispad.sqlite")
    private var statementCache: [String: OpaquePointer] = [:]
    private let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    /// Notée dans la base (`user_version`), à augmenter avec chaque évolution : une base plus ancienne est copiée avant
    /// (`HistoryBackup`). Une version précédente de Wispad n'en tient pas compte.
    static let schemaVersion = 1

    public convenience init(path: String) throws {
        try self.init(opening: path, creates: true)
        try prepare(path)
    }

    /// Connexion seule : la base reste telle quelle.
    init(opening path: String, creates: Bool = false) throws {
        var connection: OpaquePointer?
        let flags = (creates ? SQLITE_OPEN_CREATE : 0) | SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX
        if sqlite3_open_v2(path, &connection, flags, nil) != SQLITE_OK {
            let message = connection.map { String(cString: sqlite3_errmsg($0)) } ?? "ouverture impossible"
            sqlite3_close(connection)
            throw StoreError.message(message)
        }
        db = connection
        sqlite3_busy_timeout(connection, Self.busyTimeout)
    }

    private func prepare(_ path: String) throws {
        if path != ":memory:", !path.isEmpty {
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path)
            for suffix in ["-wal", "-shm"] {
                let sidecar = path + suffix
                if FileManager.default.fileExists(atPath: sidecar) {
                    try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: sidecar)
                }
            }
        }
        try execute("PRAGMA journal_mode = WAL;")
        if path != ":memory:", !path.isEmpty {
            for suffix in ["-wal", "-shm"] {
                let sidecar = path + suffix
                if FileManager.default.fileExists(atPath: sidecar) {
                    try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: sidecar)
                }
            }
        }
        try execute("PRAGMA foreign_keys = ON;")
        try execute("PRAGMA synchronous = NORMAL;")
        try execute("PRAGMA temp_store = MEMORY;")
        try execute("PRAGMA cache_size = -16000;")
        try execute(
            """
            CREATE TABLE IF NOT EXISTS dictations (
                id TEXT PRIMARY KEY,
                created_at REAL NOT NULL,
                final_text TEXT NOT NULL,
                raw_text TEXT NOT NULL,
                duration_seconds REAL NOT NULL,
                word_count INTEGER NOT NULL,
                provider TEXT NOT NULL,
                model TEXT NOT NULL,
                target_app TEXT,
                target_bundle TEXT,
                usage_category TEXT,
                insertion_status TEXT NOT NULL,
                audio_path TEXT,
                audio_expires_at REAL
            );
            """
        )
        let dictationColumns = Set(try query("PRAGMA table_info(dictations);") { column(1, $0) })
        let extraDictationColumns = [
            ("alternative_text", "TEXT"),
            ("source_device_id", "TEXT"),
            ("source_device_name", "TEXT"),
            ("source_device_platform", "TEXT"),
            ("updated_at", "REAL"),
        ]
        for (name, type) in extraDictationColumns where !dictationColumns.contains(name) {
            try execute("ALTER TABLE dictations ADD COLUMN \(name) \(type);")
        }
        try execute("CREATE INDEX IF NOT EXISTS dictations_created ON dictations(created_at DESC);")
        try execute(
            """
            CREATE TABLE IF NOT EXISTS sync_peers (
                device_id TEXT PRIMARY KEY,
                last_sequence INTEGER NOT NULL,
                updated_at REAL NOT NULL
            );
            """
        )
        try execute(
            """
            CREATE TABLE IF NOT EXISTS sync_tombstones (
                entity_type TEXT NOT NULL,
                entity_id TEXT NOT NULL,
                deleted_at REAL NOT NULL,
                PRIMARY KEY (entity_type, entity_id)
            );
            """
        )
        // Boîte d'envoi locale : suit uniquement les mutations locales à pousser (évite toute boucle d'écho
        // et toute perte par dérive d'horloge, sans toucher au schéma de `dictionary`).
        try execute(
            """
            CREATE TABLE IF NOT EXISTS sync_outbox (
                entity_type TEXT NOT NULL,
                entity_id TEXT NOT NULL,
                PRIMARY KEY (entity_type, entity_id)
            );
            """
        )
        // Les anciens curseurs indiquent le maximum observé, sans garantir que les fichiers
        // précédents soient tous arrivés. Revalider une fois la suite reçue, jamais le numéro d'envoi.
        let peerColumns = Set(try query("PRAGMA table_info(sync_peers);") { column(1, $0) })
        for (name, type) in [("received_through", "INTEGER NOT NULL DEFAULT 0"), ("listed_at", "REAL"), ("gap_since", "REAL"),
                             ("skipped", "TEXT")]
        where !peerColumns.contains(name) {
            try execute("ALTER TABLE sync_peers ADD COLUMN \(name) \(type);")
        }
        let outboxColumns = try query("PRAGMA table_info(sync_outbox);") { column(1, $0) }
        if !outboxColumns.contains("revision") {
            try execute("ALTER TABLE sync_outbox ADD COLUMN revision TEXT NOT NULL DEFAULT '';")
        }
        // Les détails se chargent à la demande ; la liste des dictées ne lit pas cette table.
        try execute(
            """
            CREATE TABLE IF NOT EXISTS dictation_traces (
                id TEXT PRIMARY KEY,
                dictation_id TEXT REFERENCES dictations(id) ON DELETE CASCADE,
                created_at REAL NOT NULL,
                payload TEXT NOT NULL
            );
            """
        )
        try execute("CREATE INDEX IF NOT EXISTS dictation_traces_recent ON dictation_traces(created_at DESC, id DESC);")
        try execute("CREATE INDEX IF NOT EXISTS dictation_traces_dictation ON dictation_traces(dictation_id, created_at DESC, id DESC);")
        try execute(
            """
            CREATE TABLE IF NOT EXISTS dictionary (
                id TEXT PRIMARY KEY,
                term TEXT NOT NULL UNIQUE COLLATE NOCASE,
                created_at REAL NOT NULL,
                origin TEXT,
                judge_provider TEXT,
                judge_model TEXT,
                confirmed_at REAL,
                heard TEXT,
                source TEXT
            );
            """
        )
        // Origine des mots : les colonnes s'ajoutent aux anciennes bases sans toucher aux mots, et restent NULL sur
        // les mots d'avant ce suivi (origine inconnue) : l'historique ne relie aucun appel de jugement à un mot,
        // rien ne permet de la retrouver de façon sûre.
        let dictionaryColumns = Set(try query("PRAGMA table_info(dictionary);") { column(1, $0) })
        let originColumns = [("origin", "TEXT"), ("judge_provider", "TEXT"), ("judge_model", "TEXT"), ("confirmed_at", "REAL"),
                             ("heard", "TEXT"), ("source", "TEXT")]
        for (name, type) in originColumns where !dictionaryColumns.contains(name) {
            try execute("ALTER TABLE dictionary ADD COLUMN \(name) \(type);")
        }
        try execute(
            """
            CREATE TABLE IF NOT EXISTS api_usage (
                id TEXT PRIMARY KEY,
                created_at REAL NOT NULL,
                api TEXT NOT NULL,
                model TEXT NOT NULL,
                audio_seconds REAL NOT NULL,
                input_tokens INTEGER NOT NULL,
                cached_tokens INTEGER NOT NULL,
                output_tokens INTEGER NOT NULL,
                cost_usd REAL,
                latency_ms INTEGER NOT NULL,
                succeeded INTEGER NOT NULL,
                fallback_from_api TEXT,
                fallback_stage TEXT,
                fallback_reason TEXT,
                failure_cause TEXT,
                retry_of TEXT
            );
            """
        )
        // Les colonnes restent NULL sur les anciennes lignes : une API de destination
        // ne suffit pas à distinguer un choix explicite d'une bascule automatique.
        let usageColumns = Set(try query("PRAGMA table_info(api_usage);") { column(1, $0) })
        for name in ["fallback_from_api", "fallback_stage", "fallback_reason", "failure_cause", "retry_of"] where !usageColumns.contains(name) {
            try execute("ALTER TABLE api_usage ADD COLUMN \(name) TEXT;")
        }
        try execute("CREATE INDEX IF NOT EXISTS api_usage_created ON api_usage(created_at DESC);")
        try execute("CREATE TABLE IF NOT EXISTS app_metadata (key TEXT PRIMARY KEY, value TEXT NOT NULL);")
        // Refus d'un mot proposé après une dictée : ne plus jamais le renvoyer au juge.
        try execute(
            """
            CREATE TABLE IF NOT EXISTS learning_refusals (
                term TEXT PRIMARY KEY COLLATE NOCASE,
                created_at REAL NOT NULL
            );
            """
        )
        // Une base déjà à jour s'ouvre sans rien écrire, donc sans attendre le verrou d'écriture : un autre Wispad ou
        // un outil qui le tient plus de 2 s n'empêche pas le lancement. Chaque écriture ci-dessous n'a lieu que si
        // son marqueur manque ; les migrations le relisent dans leur transaction, au cas où une autre instance passe.
        let metadata = Set(try query("SELECT key FROM app_metadata;") { column(0, $0) })
        if !metadata.contains("learning_refusals_v1") {
            try execute("INSERT OR IGNORE INTO app_metadata (key, value) VALUES ('learning_refusals_v1', '1');")
        }
        // Ancienne date de début du suivi financier, sans usage depuis la fin de la séparation
        // Utilisation / Développement. Les appels eux-mêmes restent intacts.
        if metadata.contains("financial_tracking_started_at") {
            try execute("DELETE FROM app_metadata WHERE key = 'financial_tracking_started_at';")
        }
        if !metadata.contains("usage_accuracy_v1") { try migrateUsageAccuracy() }
        if !metadata.contains("retired_values_v1") { try forgetRetiredValues() }
        // Index de recherche de la 0.9, jamais interrogé : plus du tiers de la base, et chaque écriture le parcourait en entier.
        // Cherché à chaque ouverture : une 0.9 réinstallée le recrée. Une base occupée le garde sans dommage jusqu'à la suivante.
        if try hasTable("dictations_fts") { try? dropSearchIndex() }
        // Réunions retirées en 1.0 : leurs envois en attente ne partiraient jamais.
        if !metadata.contains("retired_meetings_v1") {
            try execute("DELETE FROM sync_outbox WHERE entity_type = 'meeting';")
            try execute("INSERT OR IGNORE INTO app_metadata (key, value) VALUES ('retired_meetings_v1', '1');")
        }
        if !metadata.contains("sync_outbox_v1") { try seedSyncOutbox() }
        if !metadata.contains("sync_outbox_api_v1") { try seedSyncApiOutbox() }
        if try schemaVersion() < Self.schemaVersion { try? execute("PRAGMA user_version = \(Self.schemaVersion);") }
        // Un texte supprimé est recouvert de zéros dans la base, pas seulement marqué comme libre.
        try execute("PRAGMA secure_delete = ON;")
    }

    /// Enregistre une seule fois dans `sync_outbox` les appels d'API déjà comptés avant leur synchronisation : à cette
    /// ouverture, la table ne contient que les appels de cet appareil.
    private func seedSyncApiOutbox() throws {
        try transaction {
            let done = try queryOnQueue("SELECT value FROM app_metadata WHERE key = 'sync_outbox_api_v1';") { column(0, $0) }
            guard done.isEmpty else { return }
            try executeOnQueue("INSERT OR IGNORE INTO sync_outbox (entity_type, entity_id) SELECT 'api_call', id FROM api_usage;")
            try executeOnQueue("INSERT OR IGNORE INTO app_metadata (key, value) VALUES ('sync_outbox_api_v1', '1');")
        }
    }

    /// Retire aussi le marqueur de l'index : une 0.9 réinstallée le remplit de nouveau. La place revient au disque plus tard,
    /// au repos (`compactIfNeeded`).
    private func dropSearchIndex() throws {
        try transaction {
            try executeOnQueue("DROP TABLE IF EXISTS dictations_fts;")
            try setMetadataOnQueue("dictations_fts_v1", nil)
            try setMetadataOnQueue("compact_pending", "1")
        }
    }

    /// Enregistre dans `sync_outbox` les données déjà présentes avant l'introduction du suivi dirty par boîte d'envoi.
    private func seedSyncOutbox() throws {
        try transaction {
            let done = try queryOnQueue("SELECT value FROM app_metadata WHERE key = 'sync_outbox_v1';") { column(0, $0) }
            guard done.isEmpty else { return }
            try executeOnQueue("INSERT OR IGNORE INTO sync_outbox (entity_type, entity_id) SELECT 'dictation', id FROM dictations;")
            try executeOnQueue("INSERT OR IGNORE INTO sync_outbox (entity_type, entity_id) SELECT 'dictionary', id FROM dictionary;")
            try executeOnQueue("INSERT OR IGNORE INTO sync_outbox (entity_type, entity_id) SELECT 'refusal', term FROM learning_refusals;")
            try executeOnQueue("INSERT OR IGNORE INTO app_metadata (key, value) VALUES ('sync_outbox_v1', '1');")
        }
    }

    /// Répare une seule fois les estimations anciennes, sans reconstruire de jetons perdus.
    /// Les tarifs DeepSeek actuels sont entrés en vigueur le 16 août 2026 à 16 h UTC.
    private func migrateUsageAccuracy() throws {
        try transaction {
            let done = try queryOnQueue("SELECT value FROM app_metadata WHERE key = 'usage_accuracy_v1';") {
                column(0, $0)
            }
            guard done.isEmpty else { return }
            // Un résultat échoué ne prouve pas que le fournisseur n'a rien traité.
            // Les anciens succès texte sans aucun compteur ne prouvent pas non plus la gratuité.
            try executeOnQueue("""
                UPDATE api_usage SET cost_usd = NULL
                WHERE cost_usd = 0 AND (
                    succeeded = 0 OR (
                        api IN ('deepseek.cleanup', 'xai.cleanup', 'openai.cleanup', 'typesafe.judge')
                        AND input_tokens = 0 AND cached_tokens = 0 AND output_tokens = 0
                    )
                );
                """)
            let repriced = try queryOnQueue("""
                SELECT id, created_at, model, input_tokens, cached_tokens, output_tokens
                FROM api_usage
                WHERE api = 'deepseek.cleanup' AND model = 'deepseek-flash'
                    AND created_at >= 1786896000 AND cost_usd IS NOT NULL
                    AND (input_tokens > 0 OR cached_tokens > 0 OR output_tokens > 0);
                """) { statement in
                (id: column(0, statement), date: Date(timeIntervalSince1970: sqlite3_column_double(statement, 1)),
                 model: column(2, statement), tokens: TokenUsage(
                    input: Int(sqlite3_column_int64(statement, 3)),
                    cachedInput: Int(sqlite3_column_int64(statement, 4)),
                    output: Int(sqlite3_column_int64(statement, 5))))
            }
            for event in repriced {
                let cost = Pricing.tokenCost(model: event.model, tokens: event.tokens, at: event.date)
                try runOnQueue("UPDATE api_usage SET cost_usd = ? WHERE id = ?;") { statement in
                    if let cost { sqlite3_bind_double(statement, 1, cost) }
                    else { sqlite3_bind_null(statement, 1) }
                    bind(event.id, at: 2, statement)
                }
            }
            try executeOnQueue("INSERT INTO app_metadata (key, value) VALUES ('usage_accuracy_v1', '1');")
        }
    }

    /// Une seule fois : retire ce qui cite une valeur de fonction retirée (transcription sur le Mac, serveur de
    /// correction compatible OpenAI). Ces traces ne se décodent plus et rendraient illisibles le détail et le
    /// diagnostic ; ces appels, gratuits ou de tarif inconnu, ne sont plus lus par l'écran Consommation.
    private func forgetRetiredValues() throws {
        try transaction {
            let done = try queryOnQueue("SELECT value FROM app_metadata WHERE key = 'retired_values_v1';") {
                column(0, $0)
            }
            guard done.isEmpty else { return }
            try executeOnQueue("""
                DELETE FROM dictation_traces
                WHERE payload LIKE '%"modelUnavailable"%' OR payload LIKE '%"custom.cleanup"%';
                """)
            try executeOnQueue("DELETE FROM api_usage WHERE api = 'custom.cleanup' OR fallback_from_api = 'custom.cleanup';")
            try executeOnQueue("INSERT INTO app_metadata (key, value) VALUES ('retired_values_v1', '1');")
        }
    }

    deinit {
        queue.sync {
            for statement in statementCache.values {
                sqlite3_finalize(statement)
            }
            statementCache.removeAll()
            sqlite3_close(db)
            db = nil
        }
    }

    public func insert(_ record: DictationRecord) throws {
        let updated = record.createdAt.timeIntervalSince1970
        try transaction {
            try runOnQueue(
                """
                INSERT INTO dictations (
                    id, created_at, final_text, raw_text, duration_seconds, word_count,
                    provider, model, target_app, target_bundle, usage_category,
                    insertion_status, audio_path, audio_expires_at, alternative_text,
                    source_device_id, source_device_name, source_device_platform, updated_at
                ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
                """
            ) { statement in
                bind(record.id, at: 1, statement)
                sqlite3_bind_double(statement, 2, record.createdAt.timeIntervalSince1970)
                bind(record.finalText, at: 3, statement)
                bind(record.rawText, at: 4, statement)
                sqlite3_bind_double(statement, 5, Self.duration(record.durationSeconds))
                // Colonne lue en Int32 : un compte démesuré y est borné au lieu de faire planter l'écriture.
                sqlite3_bind_int(statement, 6, Int32(clamping: record.wordCount))
                bind(record.provider, at: 7, statement)
                bind(record.model, at: 8, statement)
                bindOptional(record.targetApp, at: 9, statement)
                bindOptional(record.targetBundle, at: 10, statement)
                bindOptional(record.usageCategory, at: 11, statement)
                bind(record.insertionStatus, at: 12, statement)
                bindOptional(record.audioPath, at: 13, statement)
                if let expires = record.audioExpiresAt {
                    sqlite3_bind_double(statement, 14, expires.timeIntervalSince1970)
                } else {
                    sqlite3_bind_null(statement, 14)
                }
                bindOptional(record.alternativeText, at: 15, statement)
                bindOptional(record.sourceDeviceID, at: 16, statement)
                bindOptional(record.sourceDeviceName, at: 17, statement)
                bindOptional(record.sourceDevicePlatform, at: 18, statement)
                sqlite3_bind_double(statement, 19, updated)
            }
            try markOutboxOnQueue(entityType: "dictation", entityID: record.id)
        }
    }

    public func dictations() throws -> [DictationRecord] {
        try query(
            """
            SELECT id, created_at, final_text, raw_text, duration_seconds, word_count,
                provider, model, target_app, target_bundle, usage_category,
                insertion_status, audio_path, audio_expires_at, alternative_text,
                source_device_id, source_device_name, source_device_platform
            FROM dictations ORDER BY created_at DESC;
            """
        ) { statement in
            DictationRecord(
                id: column(0, statement),
                createdAt: Date(timeIntervalSince1970: sqlite3_column_double(statement, 1)),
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
                audioPath: optionalColumn(12, statement),
                audioExpiresAt: sqlite3_column_type(statement, 13) == SQLITE_NULL
                    ? nil
                    : Date(timeIntervalSince1970: sqlite3_column_double(statement, 13)),
                alternativeText: optionalColumn(14, statement),
                sourceDeviceID: optionalColumn(15, statement),
                sourceDeviceName: optionalColumn(16, statement),
                sourceDevicePlatform: optionalColumn(17, statement)
            )
        }
    }

    public func updateTranscript(id: String, finalText: String, rawText: String, wordCount: Int) throws {
        let now = Date().timeIntervalSince1970
        try transaction {
            try runOnQueue("UPDATE dictations SET final_text = ?, raw_text = ?, word_count = ?, updated_at = \(Self.newVersionDate) WHERE id = ?;") { statement in
                bind(finalText, at: 1, statement)
                bind(rawText, at: 2, statement)
                sqlite3_bind_int(statement, 3, Int32(clamping: wordCount))
                sqlite3_bind_double(statement, 4, now)
                bind(id, at: 5, statement)
            }
            try markOutboxOnQueue(entityType: "dictation", entityID: id)
        }
    }

    public func updateStatus(id: String, status: String) throws {
        try transaction {
            try runOnQueue("UPDATE dictations SET insertion_status = ?, updated_at = \(Self.newVersionDate) WHERE id = ?;") { statement in
                bind(status, at: 1, statement)
                sqlite3_bind_double(statement, 2, Date().timeIntervalSince1970)
                bind(id, at: 3, statement)
            }
            try markOutboxOnQueue(entityType: "dictation", entityID: id)
        }
    }

    /// Dictée livrée plus tard (« Coller la dernière dictée ») : nouveau statut et app où elle a été collée.
    /// Une app inconnue (nil) laisse celle déjà enregistrée, sauf si la destination a explicitement changé.
    public func updateDelivery(id: String, status: String, targetApp: String?, targetBundle: String?, usageCategory: String?,
                               preserveUnknownTarget: Bool = true) throws {
        try transaction {
            try runOnQueue(
                """
                UPDATE dictations SET insertion_status = ?, target_app = \(preserveUnknownTarget ? "COALESCE(?, target_app)" : "?"),
                    target_bundle = \(preserveUnknownTarget ? "COALESCE(?, target_bundle)" : "?"),
                    usage_category = \(preserveUnknownTarget ? "COALESCE(?, usage_category)" : "?"),
                    updated_at = \(Self.newVersionDate)
                WHERE id = ?;
                """
            ) { statement in
                bind(status, at: 1, statement)
                bindOptional(targetApp, at: 2, statement)
                bindOptional(targetBundle, at: 3, statement)
                bindOptional(usageCategory, at: 4, statement)
                sqlite3_bind_double(statement, 5, Date().timeIntervalSince1970)
                bind(id, at: 6, statement)
            }
            try markOutboxOnQueue(entityType: "dictation", entityID: id)
        }
    }

    public func updateAudio(id: String, path: String?, expiresAt: Date?) throws {
        try run("UPDATE dictations SET audio_path = ?, audio_expires_at = ? WHERE id = ?;") { statement in
            bindOptional(path, at: 1, statement)
            if let expiresAt {
                sqlite3_bind_double(statement, 2, expiresAt.timeIntervalSince1970)
            } else {
                sqlite3_bind_null(statement, 2)
            }
            bind(id, at: 3, statement)
        }
    }

    /// Purge : oublie l'audio de plusieurs dictées en une seule transaction, sans toucher au reste. Une écriture par
    /// audio attendait chaque fois une base occupée (jusqu'à 2 s), sur le fil principal. Tout ou rien.
    public func clearAudio(ids: [String]) throws {
        guard !ids.isEmpty else { return }
        try transaction(interactive: true) {
            for id in ids {
                try runOnQueue("UPDATE dictations SET audio_path = NULL, audio_expires_at = NULL WHERE id = ?;") { statement in
                    bind(id, at: 1, statement)
                }
            }
        }
    }

    public func deleteDictation(id: String) throws {
        try transaction(interactive: true) {
            try recordDictationDeletionOnQueue(id: id)
            // La clé étrangère supprime aussi les traces, dans la même opération SQLite.
            try runOnQueue("DELETE FROM dictations WHERE id = ?;") { statement in
                bind(id, at: 1, statement)
            }
        }
    }

    public func deleteAllDictations() throws {
        try transaction(interactive: true) {
            try recordDictationDeletionOnQueue(id: nil)
            try executeOnQueue("DELETE FROM dictations;")
        }
    }

    /// Le record associé doit déjà exister. Les captures sans dictée sont bornées à 100 et les traces liées à 500
    /// pour éviter la croissance illimitée de la base locale.
    public func saveTrace(_ trace: DictationTrace) throws {
        try transaction {
            try writeTraceOnQueue(trace)
            if trace.dictationID == nil {
                let overflow: [Int] = try queryOnQueue(
                    "SELECT 1 FROM dictation_traces WHERE dictation_id IS NULL LIMIT 1 OFFSET 100;"
                ) { _ in 1 }
                if !overflow.isEmpty {
                    try executeOnQueue(
                        """
                        DELETE FROM dictation_traces WHERE dictation_id IS NULL AND id NOT IN (
                            SELECT id FROM dictation_traces WHERE dictation_id IS NULL
                            ORDER BY created_at DESC, id DESC LIMIT 100
                        );
                        """
                    )
                }
            } else {
                let overflow: [Int] = try queryOnQueue(
                    "SELECT 1 FROM dictation_traces WHERE dictation_id IS NOT NULL LIMIT 1 OFFSET 500;"
                ) { _ in 1 }
                if !overflow.isEmpty {
                    try executeOnQueue(
                        """
                        DELETE FROM dictation_traces WHERE dictation_id IS NOT NULL AND id NOT IN (
                            SELECT id FROM dictation_traces WHERE dictation_id IS NOT NULL
                            ORDER BY created_at DESC, id DESC LIMIT 500
                        );
                        """
                    )
                }
            }
        }
    }

    public func traces(dictationID: String) throws -> [DictationTrace] {
        try query(
            "SELECT payload FROM dictation_traces WHERE dictation_id = ? ORDER BY created_at DESC, id DESC;",
            bind: { bind(dictationID, at: 1, $0) }
        ) { try decodeTrace($0) }
    }

    public func trace(id: String) throws -> DictationTrace? {
        try query(
            "SELECT payload FROM dictation_traces WHERE id = ?;",
            bind: { bind(id, at: 1, $0) }
        ) { try decodeTrace($0) }.first
    }

    public func recentTraces(limit: Int = 50) throws -> [DictationTrace] {
        guard limit > 0 else { return [] }
        return try query(
            "SELECT payload FROM dictation_traces ORDER BY created_at DESC, id DESC LIMIT ?;",
            bind: { sqlite3_bind_int64($0, 1, Int64(limit)) }
        ) { try decodeTrace($0) }
    }

    /// Un apprentissage tardif ne recrée jamais une trace supprimée avec sa dictée.
    public func appendTraceCalls(id: String, calls: [DictationAPICall]) throws {
        guard !calls.isEmpty else { return }
        try transaction {
            guard var trace = try queryOnQueue(
                "SELECT payload FROM dictation_traces WHERE id = ?;",
                bind: { bind(id, at: 1, $0) }, map: { try decodeTrace($0) }
            ).first else { return }
            var knownIDs = Set(trace.calls.map(\.id))
            let additions = calls.filter { knownIDs.insert($0.id).inserted }
            guard !additions.isEmpty else { return }
            trace.calls.append(contentsOf: additions)
            try writeTraceOnQueue(trace)
        }
    }

    private func writeTraceOnQueue(_ trace: DictationTrace) throws {
        let payload = String(decoding: try JSONEncoder().encode(trace), as: UTF8.self)
        try runOnQueue(
            """
            INSERT INTO dictation_traces (id, dictation_id, created_at, payload) VALUES (?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET dictation_id = excluded.dictation_id,
                created_at = excluded.created_at, payload = excluded.payload;
            """
        ) { statement in
            bind(trace.id, at: 1, statement)
            bindOptional(trace.dictationID, at: 2, statement)
            sqlite3_bind_double(statement, 3, trace.createdAt.timeIntervalSince1970)
            bind(payload, at: 4, statement)
        }
    }

    private func decodeTrace(_ statement: OpaquePointer?) throws -> DictationTrace {
        do {
            return try JSONDecoder().decode(DictationTrace.self, from: Data(column(0, statement).utf8))
        } catch {
            // Ne pas intégrer le contenu d'un payload illisible au message d'erreur.
            throw StoreError.message("Trace technique illisible.")
        }
    }

    /// La consommation reste comptée même si l'historique des dictées est effacé.
    /// L'appel part aussi dans `sync_outbox` : les autres appareils le comptent dans leur consommation.
    public func insertUsage(_ event: UsageEvent) throws {
        try transaction {
            try runOnQueue(
                """
                INSERT INTO api_usage (
                    id, created_at, api, model, audio_seconds, input_tokens, cached_tokens,
                    output_tokens, cost_usd, latency_ms, succeeded,
                    fallback_from_api, fallback_stage, fallback_reason, failure_cause, retry_of
                ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
                """
            ) { statement in
                bind(event.id, at: 1, statement)
                sqlite3_bind_double(statement, 2, event.createdAt.timeIntervalSince1970)
                bind(event.api.rawValue, at: 3, statement)
                bind(event.model, at: 4, statement)
                sqlite3_bind_double(statement, 5, event.audioSeconds)
                sqlite3_bind_int64(statement, 6, Int64(event.tokens.input))
                sqlite3_bind_int64(statement, 7, Int64(event.tokens.cachedInput))
                sqlite3_bind_int64(statement, 8, Int64(event.tokens.output))
                if let cost = event.costUSD {
                    sqlite3_bind_double(statement, 9, cost)
                } else {
                    sqlite3_bind_null(statement, 9)
                }
                sqlite3_bind_int64(statement, 10, Int64(event.latencyMs))
                sqlite3_bind_int(statement, 11, event.succeeded ? 1 : 0)
                bindOptional(event.fallback?.fromAPI.rawValue, at: 12, statement)
                bindOptional(event.fallback?.stage.rawValue, at: 13, statement)
                bindOptional(event.fallback?.reason.rawValue, at: 14, statement)
                bindOptional(event.failureCause?.rawValue, at: 15, statement)
                bindOptional(event.retryOf, at: 16, statement)
            }
            try markOutboxOnQueue(entityType: "api_call", entityID: event.id)
        }
    }

    public func usageEvents() throws -> [UsageEvent] {
        let rows: [UsageEvent?] = try query(
            """
            SELECT id, created_at, api, model, audio_seconds, input_tokens, cached_tokens,
                output_tokens, cost_usd, latency_ms, succeeded,
                fallback_from_api, fallback_stage, fallback_reason, failure_cause, retry_of
            FROM api_usage ORDER BY created_at DESC;
            """
        ) { statement in
            guard let api = UsageAPI(rawValue: column(2, statement)) else { return nil }
            let fallback: APIFallback?
            if let from = UsageAPI(rawValue: column(11, statement)),
               let stage = FallbackStage(rawValue: column(12, statement)),
               let reason = FallbackReason(rawValue: column(13, statement)) {
                fallback = APIFallback(fromAPI: from, stage: stage, reason: reason)
            } else {
                fallback = nil
            }
            return UsageEvent(
                id: column(0, statement),
                createdAt: Date(timeIntervalSince1970: sqlite3_column_double(statement, 1)),
                api: api,
                model: column(3, statement),
                audioSeconds: sqlite3_column_double(statement, 4),
                tokens: TokenUsage(
                    input: Int(sqlite3_column_int64(statement, 5)),
                    cachedInput: Int(sqlite3_column_int64(statement, 6)),
                    output: Int(sqlite3_column_int64(statement, 7))
                ),
                costUSD: sqlite3_column_type(statement, 8) == SQLITE_NULL ? nil : sqlite3_column_double(statement, 8),
                latencyMs: Int(sqlite3_column_int64(statement, 9)),
                succeeded: sqlite3_column_int(statement, 10) != 0,
                fallback: fallback,
                failureCause: APIFailureCause(rawValue: column(14, statement)),
                retryOf: optionalColumn(15, statement)
            )
        }
        return rows.compactMap { $0 }
    }

    public func dictionary() throws -> [DictionaryEntry] {
        try query(
            """
            SELECT id, term, created_at, origin, judge_provider, judge_model, heard, source
            FROM dictionary ORDER BY term COLLATE NOCASE;
            """
        ) { statement in
            DictionaryEntry(
                id: column(0, statement),
                term: column(1, statement),
                createdAt: Date(timeIntervalSince1970: sqlite3_column_double(statement, 2)),
                origin: DictionaryOrigin(
                    stored: optionalColumn(3, statement),
                    provider: optionalColumn(4, statement),
                    model: optionalColumn(5, statement)
                ),
                heard: optionalColumn(6, statement).flatMap { $0.isEmpty ? nil : $0 },
                // Une source inconnue (écrite par une version plus récente) se lit comme absente.
                source: optionalColumn(7, statement).flatMap(DictionarySource.init(rawValue:))
            )
        }
    }

    /// Ajoute un mot avec son origine. Sans origine précisée, il est noté comme d'avant le suivi : jamais « ajouté
    /// par toi » ni un juge par défaut. Un mot déjà présent, à la casse près, garde son entrée et son origine.
    /// `heard` et `source` : ce que la reconnaissance avait écrit, et d'où vient le terme.
    public func addTerm(_ term: String, origin: DictionaryOrigin = .unknown, heard: String? = nil,
                        source: DictionarySource? = nil, createdAt: Date = Date()) throws {
        let cleaned = term.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return }
        let heard = heard?.trimmingCharacters(in: .whitespacesAndNewlines)
        let newID = UUID().uuidString
        try transaction {
            let existing = try queryOnQueue("SELECT id FROM dictionary WHERE term = ? COLLATE NOCASE LIMIT 1;", bind: { bind(cleaned, at: 1, $0) }) {
                column(0, $0)
            }.first
            guard existing == nil else { return }
            try runOnQueue(
                """
                INSERT OR IGNORE INTO dictionary (id, term, created_at, origin, judge_provider, judge_model, heard, source)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?);
                """
            ) { statement in
                bind(newID, at: 1, statement)
                bind(cleaned, at: 2, statement)
                sqlite3_bind_double(statement, 3, createdAt.timeIntervalSince1970)
                bindOptional(origin.storedValue, at: 4, statement)
                bindOptional(origin.judge?.provider, at: 5, statement)
                bindOptional(origin.judge?.model, at: 6, statement)
                bindOptional(heard?.isEmpty == false ? heard : nil, at: 7, statement)
                bindOptional(source?.rawValue, at: 8, statement)
            }
            try markOutboxOnQueue(entityType: "dictionary", entityID: newID)
        }
    }

    /// Change l'écriture d'une entrée (« codex » → « Codex ») sans toucher à son origine ni à sa date. Refusé (false)
    /// quand une autre entrée porte déjà ce terme, à la casse près.
    @discardableResult
    public func renameTerm(id: String, to term: String) throws -> Bool {
        let cleaned = term.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return false }
        return try transaction {
            let taken = try !queryOnQueue("SELECT id FROM dictionary WHERE term = ? AND id <> ? LIMIT 1;", bind: { statement in
                bind(cleaned, at: 1, statement)
                bind(id, at: 2, statement)
            }) { column(0, $0) }.isEmpty
            guard !taken else { return false }
            try runOnQueue("UPDATE dictionary SET term = ? WHERE id = ?;") { statement in
                bind(cleaned, at: 1, statement)
                bind(id, at: 2, statement)
            }
            try markOutboxOnQueue(entityType: "dictionary", entityID: id)
            return true
        }
    }

    public func deleteTerm(id: String) throws {
        let now = Date().timeIntervalSince1970
        try transaction(interactive: true) {
            try runOnQueue("DELETE FROM dictionary WHERE id = ?;") { statement in
                bind(id, at: 1, statement)
            }
            try recordTombstoneOnQueue(entityType: "dictionary", entityID: id, at: now)
            try markOutboxOnQueue(entityType: "dictionary", entityID: id)
        }
    }

    // MARK: - Notes de réunion (fonction retirée en 1.0)

    /// Notes laissées par une version précédente, pour les rendre en fichiers. Leur table n'est ni créée ni effacée :
    /// une version précédente réinstallée les retrouve.
    public func retiredMeetingNotes() throws -> [RetiredMeetingNote] {
        guard try hasTable("meetings") else { return [] }
        return try query("SELECT id, title, created_at, user_notes, enhanced_notes, raw_transcript FROM meetings ORDER BY created_at;") {
            RetiredMeetingNote(id: column(0, $0), title: column(1, $0), date: Date(timeIntervalSince1970: sqlite3_column_double($0, 2)),
                               notes: column(3, $0), summary: column(4, $0), transcript: column(5, $0))
        }
    }

    /// Mémorise un mot que l'utilisateur a refusé dans la bulle. La casse ne compte pas.
    public func rememberRefusal(_ term: String) throws {
        let cleaned = term.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return }
        try transaction {
            try runOnQueue("INSERT OR IGNORE INTO learning_refusals (term, created_at) VALUES (?, ?);") { statement in
                bind(cleaned, at: 1, statement)
                sqlite3_bind_double(statement, 2, Date().timeIntervalSince1970)
            }
            try markOutboxOnQueue(entityType: "refusal", entityID: cleaned)
        }
    }

    public func refusedTerms() throws -> [String] {
        try query("SELECT term FROM learning_refusals ORDER BY created_at, term COLLATE NOCASE;") { statement in
            column(0, statement)
        }
    }

    public func hasRefused(_ term: String) throws -> Bool {
        let cleaned = term.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return false }
        return try refusedTerms().contains { $0.caseInsensitiveCompare(cleaned) == .orderedSame }
    }

    // MARK: - Valeurs isolées (`app_metadata`)

    func metadata(_ key: String) throws -> String? {
        try queue.sync { try metadataOnQueue(key) }
    }

    func metadataOnQueue(_ key: String) throws -> String? {
        try queryOnQueue("SELECT value FROM app_metadata WHERE key = ?;", bind: { bind(key, at: 1, $0) }) { column(0, $0) }.first
    }

    func setMetadata(_ key: String, _ value: String?) throws {
        try queue.sync { try setMetadataOnQueue(key, value) }
    }

    /// nil efface la valeur.
    func setMetadataOnQueue(_ key: String, _ value: String?) throws {
        guard let value else { return try runOnQueue("DELETE FROM app_metadata WHERE key = ?;") { bind(key, at: 1, $0) } }
        try runOnQueue("INSERT INTO app_metadata (key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value;") {
            bind(key, at: 1, $0)
            bind(value, at: 2, $0)
        }
    }

    // MARK: - Accès SQLite

    func hasTable(_ name: String) throws -> Bool {
        try !query("SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = ?;", bind: { bind(name, at: 1, $0) }) { _ in true }.isEmpty
    }

    func execute(_ sql: String) throws {
        try queue.sync { try executeOnQueue(sql) }
    }

    func executeOnQueue(_ sql: String) throws {
        var error: UnsafeMutablePointer<CChar>?
        let code = sqlite3_exec(db, sql, nil, nil, &error)
        if code != SQLITE_OK {
            let message = error.map { String(cString: $0) } ?? "sqlite \(code)"
            sqlite3_free(error)
            throw failure(message)
        }
    }

    private func failure(_ message: String? = nil) -> StoreError {
        let message = message ?? String(cString: sqlite3_errmsg(db))
        // Page que le disque ne rend plus : SQLITE_IOERR_READ, que Swift n'importe pas.
        let isUnreadable = [SQLITE_CORRUPT, SQLITE_NOTADB].contains(sqlite3_errcode(db)) || sqlite3_extended_errcode(db) == SQLITE_IOERR | 1 << 8
        return isUnreadable ? .damaged(message) : .message(message)
    }

    private func withPreparedStatement<T>(
        _ sql: String,
        cache: Bool = true,
        body: (OpaquePointer?) throws -> T
    ) throws -> T {
        if cache, let cached = statementCache[sql] {
            sqlite3_reset(cached)
            sqlite3_clear_bindings(cached)
            defer {
                sqlite3_reset(cached)
                sqlite3_clear_bindings(cached)
            }
            return try body(cached)
        }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else {
            throw failure()
        }
        if cache, let prepared = statement {
            statementCache[sql] = prepared
            defer {
                sqlite3_reset(prepared)
                sqlite3_clear_bindings(prepared)
            }
            return try body(prepared)
        }
        defer { sqlite3_finalize(statement) }
        return try body(statement)
    }

    func run(_ sql: String, bind: (OpaquePointer?) -> Void) throws {
        try queue.sync { try runOnQueue(sql, bind: bind) }
    }

    func runOnQueue(_ sql: String, cache: Bool = true, bind: (OpaquePointer?) -> Void) throws {
        try withPreparedStatement(sql, cache: cache) { statement in
            bind(statement)
            let code = sqlite3_step(statement)
            guard code == SQLITE_DONE else {
                throw failure()
            }
        }
    }

    func query<T>(
        _ sql: String,
        bind: (OpaquePointer?) -> Void = { _ in },
        map: (OpaquePointer?) throws -> T
    ) throws -> [T] {
        try queue.sync { try queryOnQueue(sql, bind: bind, map: map) }
    }

    func queryOnQueue<T>(
        _ sql: String,
        cache: Bool = true,
        bind: (OpaquePointer?) -> Void = { _ in },
        map: (OpaquePointer?) throws -> T
    ) throws -> [T] {
        try withPreparedStatement(sql, cache: cache) { statement in
            bind(statement)
            var rows: [T] = []
            var code = sqlite3_step(statement)
            while code == SQLITE_ROW {
                rows.append(try map(statement))
                code = sqlite3_step(statement)
            }
            guard code == SQLITE_DONE else {
                throw failure()
            }
            return rows
        }
    }

    /// Lignes touchées par la dernière écriture.
    var changesOnQueue: Int { Int(sqlite3_changes(db)) }

    func transaction<T>(interactive: Bool = false, _ operation: () throws -> T) throws -> T {
        try queue.sync {
            // Les actions réessayables de l'interface doivent rendre la main même si un autre
            // processus tient le verrou. Les écritures de dictée conservent leur attente habituelle.
            if interactive { sqlite3_busy_timeout(db, 75) }
            defer { if interactive { sqlite3_busy_timeout(db, Self.busyTimeout) } }
            try executeOnQueue("BEGIN IMMEDIATE TRANSACTION;")
            do {
                let result = try operation()
                try executeOnQueue("COMMIT;")
                return result
            } catch {
                try? executeOnQueue("ROLLBACK;")
                throw error
            }
        }
    }

    /// Longueur en octets : un caractère nul dans le texte ne le coupe pas (SQLite s'arrêterait au premier).
    func bind(_ value: String, at index: Int32, _ statement: OpaquePointer?) {
        sqlite3_bind_text64(statement, index, value, UInt64(value.utf8.count), transient, UInt8(SQLITE_UTF8))
    }

    func bindOptional(_ value: String?, at index: Int32, _ statement: OpaquePointer?) {
        if let value {
            bind(value, at: index, statement)
        } else {
            sqlite3_bind_null(statement, index)
        }
    }

    func bindOptional(_ date: Date?, at index: Int32, _ statement: OpaquePointer?) {
        if let date {
            sqlite3_bind_double(statement, index, date.timeIntervalSince1970)
        } else {
            sqlite3_bind_null(statement, index)
        }
    }

    func optionalDate(_ index: Int32, _ statement: OpaquePointer?) -> Date? {
        sqlite3_column_type(statement, index) == SQLITE_NULL ? nil : Date(timeIntervalSince1970: sqlite3_column_double(statement, index))
    }

    /// Durée lue dans la base : une valeur abîmée (infinie, négative, démesurée) n'arrête jamais l'app plus loin.
    static func duration(_ stored: Double) -> Double {
        stored.isFinite ? min(max(0, stored), 86_400) : 0
    }

    func column(_ index: Int32, _ statement: OpaquePointer?) -> String {
        guard let pointer = sqlite3_column_text(statement, index) else { return "" }
        // Après sqlite3_column_text, comme le demande SQLite : la taille du texte en UTF-8, caractères nuls compris.
        let bytes = UnsafeBufferPointer(start: pointer, count: Int(sqlite3_column_bytes(statement, index)))
        return String(decoding: bytes, as: UTF8.self)
    }

    func optionalColumn(_ index: Int32, _ statement: OpaquePointer?) -> String? {
        if sqlite3_column_type(statement, index) == SQLITE_NULL { return nil }
        return column(index, statement)
    }
}
