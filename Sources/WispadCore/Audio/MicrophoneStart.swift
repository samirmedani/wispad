import Foundation

/// Démarrage du micro surveillé : une dictée ne reste jamais en écoute muette.
///
/// Un micro peut s'ouvrir sans rien livrer (casque Bluetooth qui change de profil, appareil réservé), ou tarder à
/// s'ouvrir. Cette règle dit quoi faire quand le premier paquet se fait attendre : patienter, rouvrir le micro une
/// fois, puis abandonner la dictée. L'écoute elle-même a déjà essayé les autres micros du Mac (`MicrophoneLine`).
public struct MicrophoneStartWatch: Equatable, Sendable {
    public enum Step: Equatable, Sendable {
        /// Le premier paquet est arrivé : plus rien à surveiller.
        case done
        /// Rouvrir le micro, puis attendre de nouveau `firstPacketLimit`.
        case restart
        /// Abandonner la dictée : la bulle le dit et Wispad revient prêt.
        case fail
    }

    /// Un micro doit s'ouvrir avant ce délai (secondes), sinon la dictée est abandonnée. Il laisse le temps d'essayer
    /// deux micros bloqués et d'en ouvrir un troisième ; une ouverture normale prend 0,1 à 0,2 s.
    public static let startLimit = 5.0
    /// Délai (secondes) entre l'ouverture du micro et son premier paquet. Un paquet arrive toutes les 20 ms.
    public static let firstPacketLimit = 1.5
    /// Redémarrages tentés avant d'abandonner.
    public static let maxRestarts = 1

    public private(set) var restarts = 0
    public private(set) var finished = false

    public init() {}

    /// Délai écoulé depuis le dernier démarrage, avec ou sans premier paquet reçu.
    public mutating func deadlinePassed(packetReceived: Bool) -> Step {
        guard !finished else { return .done }
        if packetReceived {
            finished = true
            return .done
        }
        if restarts < Self.maxRestarts {
            restarts += 1
            return .restart
        }
        finished = true
        return .fail
    }

    /// Le redémarrage lui-même a échoué : inutile d'attendre un paquet.
    public mutating func restartFailed() -> Step {
        finished = true
        return .fail
    }
}
