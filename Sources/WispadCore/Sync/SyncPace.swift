import Foundation

/// Quand passer tant que tout va bien ; `SyncRetry` prend le relais en panne. Type pur : l'heure lui est donnée.
public struct SyncPace: Equatable, Sendable {
    /// Attente après chaque passage, de plus en plus longue tant que rien ne bouge. Un passage par minute, jour et nuit,
    /// a déjà occupé un serveur au point de le faire arrêter.
    public static let idle: [TimeInterval] = [5 * 60, 10 * 60, 15 * 60]
    /// Un changement attend ceux qui le suivent de près : une rafale de dictées fait un seul envoi, parti dans les 30 s.
    public static let grouping: TimeInterval = 25

    public private(set) var next: Date?
    private var lastPass: Date?
    private var quietPasses = 0

    public init() {}

    /// Un passage commence : ce qui change à partir de maintenant n'en fera peut-être pas partie.
    public mutating func began() { next = nil }

    /// - Parameter moved: quelque chose a été reçu ou envoyé.
    public mutating func passed(moved: Bool, now: Date) {
        lastPass = now
        quietPasses = moved ? 0 : quietPasses + 1
        let rest = now.addingTimeInterval(Self.idle[min(max(quietPasses, 1), Self.idle.count) - 1])
        next = min(next ?? rest, rest)
    }

    /// Le premier changement ouvre l'attente, les suivants ne la prolongent pas.
    public mutating func changed(now: Date) {
        let due = now.addingTimeInterval(Self.grouping)
        next = min(next ?? due, due)
    }

    /// Réveil du Mac ou retour du réseau : un réseau qui va et vient ne doit pas multiplier les passages.
    public func wakes(now: Date) -> Bool {
        lastPass.map { now.timeIntervalSince($0) >= Self.idle[0] || now < $0 } ?? true
    }
}
