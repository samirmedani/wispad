import Foundation
import WispadCore

/// Synchro en pause, telle que l'interface la montre : la cause, ce qui attend, le prochain essai, le début.
struct SyncPause: Equatable {
    var failure: SyncFailure
    /// Éléments de ce Mac qui attendent l'envoi.
    var pending = 0
    /// nil : aucun essai sans l'utilisateur.
    var nextAttempt: Date?
    var since: Date

    var cause: String { Self.cause(failure) }

    /// Ce qui attend, et quand ça repart ; nil : rien à en dire.
    var outlook: String? {
        let parts = [waiting, next].compactMap(\.self)
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }

    static func cause(_ failure: SyncFailure) -> String {
        switch failure {
        case .offline: String(localized: "Ce Mac est hors ligne.")
        case .timedOut, .unreachable: String(localized: "Ton serveur ne répond pas.")
        case .server(let code): String(localized: "Ton serveur ne répond pas (erreur \(String(code))).")
        case .refused: String(localized: "Ton serveur refuse l'identifiant ou le mot de passe.")
        case .folderMissing: String(localized: "Dossier introuvable. Un disque ou un partage est peut-être déconnecté.")
        case .folderUnusable: String(localized: "Wispad ne peut pas écrire dans ce dossier.")
        case .notDownloaded: String(localized: "Ton dossier en ligne n'est pas encore arrivé sur ce Mac.")
        case .otherVault:
            String(localized: "Il y a déjà un autre coffre ici. Pour le rejoindre, copie son lien depuis ton autre appareil.")
        case .newerVault: String(localized: "Ce coffre demande une version plus récente de Wispad.")
        case .unreadableManifest: String(localized: "Ton coffre est illisible : son fichier manifest.json est abîmé.")
        case .noVault:
            String(localized: "Pas encore de coffre ici. Si un autre appareil y synchronise déjà, vérifie l'adresse ou laisse au dossier le temps d'arriver. Sinon, crée-le.")
        case .missingManifest:
            String(localized: "Le fichier manifest.json de ton coffre a disparu. Vérifie l'adresse ou le dossier. S'ils sont bons, répare-le.")
        case .incompleteConfiguration: String(localized: "Réglages de synchro incomplets : vérifie les champs.")
        case .localStore: String(localized: "Les données de ce Mac sont occupées.")
        case .other: String(localized: "Une erreur inattendue.")
        }
    }

    private var waiting: String? {
        switch pending {
        case ..<1: nil
        case 1: String(localized: "1 élément attend sur ce Mac, rien n'est perdu.")
        default: String(localized: "\(pending.formatted(.number.locale(appLocale))) éléments attendent sur ce Mac, rien n'est perdu.")
        }
    }

    private var next: String? {
        guard let nextAttempt else { return nil }
        if failure == .offline { return String(localized: "Reprise dès le retour du réseau.") }
        return String(localized: "Prochain essai à \(nextAttempt.formatted(.dateTime.hour().minute().locale(appLocale))).")
    }

    /// Menu de la barre : une panne d'une heure au moins. Une coupure brève n'a pas à être signalée.
    func shortLine(now: Date = Date()) -> String? {
        let hours = Int(now.timeIntervalSince(since) / 3_600), days = hours / 24
        switch (days, hours) {
        case (2..., _): return String(localized: "Synchro en pause depuis \(days) jours")
        case (1, _): return String(localized: "Synchro en pause depuis hier")
        case (_, 2...): return String(localized: "Synchro en pause depuis \(hours) heures")
        case (_, 1): return String(localized: "Synchro en pause depuis 1 heure")
        default: return nil
        }
    }

    /// La bulle le dit une fois par panne, passé ce délai.
    static let reminderDelay: TimeInterval = 24 * 3_600

    func reminder(now: Date = Date()) -> String? {
        let elapsed = now.timeIntervalSince(since)
        guard elapsed >= Self.reminderDelay else { return nil }
        let days = Int(elapsed / 86_400)
        return days > 1 ? String(localized: "Tes dictées ne se synchronisent plus depuis \(days) jours.")
            : String(localized: "Tes dictées ne se synchronisent plus depuis hier.")
    }
}
