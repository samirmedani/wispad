import Foundation

/// Contexte tiré de l'historique déjà enregistré : rien de plus n'est stocké ni journalisé.
public enum RecentDictationContext {
    public static let maxCount = 3
    public static let maxAge: TimeInterval = 15 * 60
    public static let maxCharacters = 600

    /// Textes finaux livrés dans le même bundle, du plus récent au plus ancien.
    /// Une dictée annulée, en échec, en attente ou non collée ne compte pas.
    /// « Collage envoyé » compte : le texte est parti, même si l'accessibilité ne l'a pas confirmé.
    public static func texts(
        in records: [DictationRecord],
        bundleID: String?,
        now: Date = Date(),
        limit: Int = maxCount,
        maxAge: TimeInterval = maxAge,
        maxCharacters: Int = maxCharacters
    ) -> [String] {
        guard let bundleID, !bundleID.isEmpty, limit > 0, maxCharacters > 0 else { return [] }
        let delivered: Set<String> = [InsertionStatus.inserted.rawValue, InsertionStatus.pasteSent.rawValue]
        let recent = records
            .filter { record in
                record.targetBundle == bundleID
                    && delivered.contains(record.insertionStatus)
                    && now.timeIntervalSince(record.createdAt) >= 0
                    && now.timeIntervalSince(record.createdAt) < maxAge
            }
            .sorted { lhs, rhs in
                if lhs.createdAt != rhs.createdAt { return lhs.createdAt > rhs.createdAt }
                return lhs.id > rhs.id
            }
        var chosen: [String] = []
        var used = 0
        for record in recent {
            if chosen.count >= limit || used >= maxCharacters { break }
            let text = record.finalText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            let room = maxCharacters - used
            let piece = text.count <= room ? text : String(text.prefix(room)).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !piece.isEmpty else { break }
            chosen.append(piece)
            used += piece.count
            if piece.count < text.count { break }
        }
        return chosen
    }
}
