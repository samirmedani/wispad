import Foundation

/// Ce que la base garde sur le disque : les audios qu'elle porte, la place qu'elle prend.
extension HistoryStore {
    /// Fichiers audio que l'historique porte encore.
    public func audioPaths() throws -> Set<String> {
        Set(try query("SELECT audio_path FROM dictations WHERE audio_path IS NOT NULL;") { column(0, $0) })
    }

    /// Nouvelles échéances d'audios déjà gardés, toutes ou aucune.
    public func setAudioExpiries(_ expiries: [(id: String, at: Date?)]) throws {
        guard !expiries.isEmpty else { return }
        try transaction(interactive: true) {
            for expiry in expiries {
                try runOnQueue("UPDATE dictations SET audio_expires_at = ? WHERE id = ? AND audio_path IS NOT NULL;") {
                    bindOptional(expiry.at, at: 1, $0)
                    bind(expiry.id, at: 2, $0)
                }
            }
        }
    }

    /// Reverse le journal dans la base et le vide : un texte supprimé y reste lisible tant que rien ne le recouvre.
    public func emptyJournal() throws {
        try execute("PRAGMA wal_checkpoint(TRUNCATE);")
    }

    /// Place à rendre au disque une fois, après une mise à jour qui a allégé la base.
    public func compactIfNeeded() throws {
        guard try metadata("compact_pending") != nil else { return }
        try compact()
        try setMetadata("compact_pending", nil)
    }

    /// Rend au disque la place des données supprimées. Toute autre lecture attend la fin : jamais sur le fil principal.
    public func compact() throws {
        try queue.sync {
            try executeOnQueue("VACUUM;")
            try executeOnQueue("PRAGMA wal_checkpoint(TRUNCATE);")
        }
    }
}
