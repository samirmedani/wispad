import Foundation

/// Pourquoi la synchro est en pause. Nourrit le texte affiché et le journal : une catégorie et un code, jamais
/// l'adresse du stockage ni un identifiant.
public enum SyncFailure: Equatable, Sendable {
    case offline
    case timedOut
    /// Nom introuvable, connexion refusée, certificat invalide.
    case unreachable
    /// Réponse d'erreur du serveur, hors accès refusé.
    case server(Int)
    /// 401 ou 403.
    case refused(Int)
    /// Disque retiré ou partage démonté.
    case folderMissing
    /// Le dossier est là mais ne se laisse pas lire ou écrire (droits, disque plein).
    case folderUnusable
    /// Dossier cloud pas encore redescendu sur ce Mac.
    case notDownloaded
    case otherVault
    case newerVault
    case unreadableManifest
    /// Stockage vide : un coffre à créer, une mauvaise adresse, ou un dossier cloud pas encore descendu.
    case noVault
    /// Manifeste disparu d'un coffre en service.
    case missingManifest
    case incompleteConfiguration
    /// Base de ce Mac occupée ou pleine.
    case localStore
    case other

    public init(_ error: any Error) {
        switch error {
        case let error as SyncInterrupted: self = SyncFailure(error.underlying)
        case let error as SyncTransportError:
            switch error {
            case .invalidConfiguration: self = .incompleteConfiguration
            case .http(let code, _): self = code == 401 || code == 403 ? .refused(code) : .server(code)
            case .ioFailure: self = .unreachable
            case .folderUnavailable: self = .folderMissing
            case .notDownloaded: self = .notDownloaded
            }
        case let error as SyncEngineError:
            switch error {
            case .vaultMismatch: self = .otherVault
            case .incompatibleVersion: self = .newerVault
            case .unreadableManifest: self = .unreadableManifest
            case .noVault: self = .noVault
            case .missingManifest: self = .missingManifest
            }
        case is SyncCryptoError: self = .incompleteConfiguration
        case is StoreError: self = .localStore
        case let error as URLError:
            switch error.code {
            case .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed, .internationalRoamingOff: self = .offline
            case .timedOut: self = .timedOut
            default: self = .unreachable
            }
        case is CocoaError, is POSIXError: self = .folderUnusable
        default: self = .other
        }
    }

    /// Faux : rien ne changera sans toi (identifiants, clé, version). Insister ne ferait qu'user le serveur, ou bloquer
    /// le compte.
    public var retriesAlone: Bool {
        switch self {
        case .refused, .otherVault, .newerVault, .unreadableManifest, .incompleteConfiguration: false
        default: true
        }
    }

    /// Pour le journal.
    public var label: String {
        switch self {
        case .offline: "hors ligne"
        case .timedOut: "délai dépassé"
        case .unreachable: "serveur injoignable"
        case .server(let code), .refused(let code): "http \(code)"
        case .folderMissing: "dossier absent"
        case .folderUnusable: "dossier inutilisable"
        case .notDownloaded: "dossier cloud pas encore descendu"
        case .otherVault: "autre coffre"
        case .newerVault: "coffre plus récent"
        case .unreadableManifest: "manifeste illisible"
        case .noVault: "aucun coffre"
        case .missingManifest: "manifeste absent"
        case .incompleteConfiguration: "configuration incomplète"
        case .localStore: "base locale occupée"
        case .other: "erreur inattendue"
        }
    }
}

/// Quand réessayer après un échec. Type pur : l'heure et la part de hasard lui sont données.
public struct SyncRetry: Equatable, Sendable {
    /// Minutes d'attente après chaque échec de suite ; la dernière se répète.
    public static let steps: [Double] = [1, 2, 5, 15, 30, 60]
    /// Part de hasard : deux appareils tombés ensemble ne reviennent pas à la même seconde.
    public static let spread = 0.1
    /// Attente demandée par le serveur (`Retry-After`), bornée : ni rafale, ni synchro endormie pendant des jours.
    public static let requestedDelay: ClosedRange<TimeInterval> = 60...(6 * 3_600)

    /// Ce qui demande un passage.
    public enum Trigger: Sendable {
        /// Heure prévue.
        case timer
        /// Dictée, mot ou réglage à envoyer.
        case change
        /// Réseau revenu ou Mac réveillé.
        case wake
        /// « Réessayer », « Synchroniser maintenant ».
        case user
    }

    public struct Pause: Equatable, Sendable {
        public var failure: SyncFailure
        /// Premier échec de la panne.
        public var since: Date
        public var attempts: Int
        /// nil : aucun essai sans l'utilisateur.
        public var nextAttempt: Date?
        /// Le serveur a demandé cette attente : seul l'utilisateur peut l'écourter.
        var askedByServer = false
    }

    /// Changement d'état, le seul à journaliser : une panne de quatre jours tient en deux lignes.
    public enum Change: Equatable, Sendable {
        case paused(SyncFailure)
        case resumed(attempts: Int)
    }

    public private(set) var pause: Pause?
    /// Début d'une panne commencée avant ce lancement.
    private var earlierSince: Date?

    public init(pausedSince: Date? = nil) {
        earlierSince = pausedSince
    }

    /// - Parameter chance: entre -1 et 1.
    @discardableResult
    public mutating func failed(_ failure: SyncFailure, retryAfter: TimeInterval? = nil, now: Date = Date(),
                                chance: Double = .random(in: -1...1)) -> Change? {
        let attempts = (pause?.attempts ?? 0) + 1
        let previous = pause?.failure
        var next: Date?
        if failure.retriesAlone {
            let delay = retryAfter.map { min(max($0, Self.requestedDelay.lowerBound), Self.requestedDelay.upperBound) }
                ?? Self.steps[min(attempts, Self.steps.count) - 1] * 60 * (1 + Self.spread * chance)
            next = now.addingTimeInterval(delay)
        }
        pause = Pause(failure: failure, since: pause?.since ?? earlierSince ?? now, attempts: attempts, nextAttempt: next,
                      askedByServer: failure.retriesAlone && retryAfter != nil)
        return previous == failure ? nil : .paused(failure)
    }

    @discardableResult
    public mutating func succeeded() -> Change? {
        earlierSince = nil
        guard let pause else { return nil }
        self.pause = nil
        return .resumed(attempts: pause.attempts)
    }

    /// Une nouvelle dictée n'écourte jamais l'attente ; le retour du réseau et le réveil donnent un seul essai.
    public func allows(_ trigger: Trigger, now: Date = Date()) -> Bool {
        guard let pause else { return true }
        switch trigger {
        case .user: return true
        case .change: return false
        case .wake: return pause.nextAttempt != nil && !pause.askedByServer
        case .timer:
            guard let next = pause.nextAttempt else { return false }
            // Horloge du Mac reculée entre-temps : une heure trop lointaine ne bloque rien.
            return next <= now || next.timeIntervalSince(now) > Self.requestedDelay.upperBound
        }
    }
}
