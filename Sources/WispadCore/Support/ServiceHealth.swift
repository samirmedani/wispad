import Foundation

/// Santé des services distants, voix et relecture : après deux échecs de suite, ou une clé refusée, un service est mis de
/// côté et les dictées passent directement par le suivant. Un contrôle en arrière-plan (`HealthProbe`, de plus en plus
/// espacé) le rétablit dès qu'il répond ; la mise de côté expire quand même 30 minutes après le dernier échec.
public struct ServiceHealth: Equatable, Sendable {
    public static let failuresBeforePause = 2
    public static let pauseSeconds: TimeInterval = 1_800
    /// Un service saturé dit quand revenir : on le croit, dans la limite d'un jour (quota quotidien des offres gratuites).
    static let longestWait: TimeInterval = 86_400

    /// Attente avant le contrôle suivant : une panne brève est vue tout de suite, une longue ne coûte plus une requête
    /// par minute. Toujours moins que `pauseSeconds` : une dictée ne sert jamais de contrôle à la place de l'app.
    public static func probeDelay(after attempts: Int) -> TimeInterval {
        let delays: [TimeInterval] = [60, 120, 300, 900]
        return delays[min(max(attempts, 0), delays.count - 1)]
    }

    public static func voice(_ provider: ProviderID) -> String { "voice." + provider.rawValue }
    public static func correction(_ api: UsageAPI) -> String { api.rawValue }

    private struct State: Equatable {
        var failures = 0
        var lastFailure = Date.distantPast
        /// Le redemander avant ne servirait à rien : clé refusée, ou attente dite par le service.
        var until: Date?
    }

    private var states: [String: State] = [:]

    public init() {}

    public mutating func record(_ service: String, succeeded: Bool, cause: APIFailureCause? = nil, retryAfter: TimeInterval? = nil,
                                at date: Date = Date()) {
        guard !succeeded else { return clear(service) }
        var state = states[service] ?? State()
        state.failures += 1
        state.lastFailure = date
        let wait = cause == .keyRejected ? Self.pauseSeconds : retryAfter.map { min($0, Self.longestWait) }
        state.until = wait.map(date.addingTimeInterval)
        states[service] = state
    }

    /// Clé changée ou rallumée : l'ancien refus ne dit plus rien.
    public mutating func clear(_ service: String) { states[service] = nil }

    /// Services actuellement mis de côté.
    public func downServices(now: Date = Date()) -> [String] {
        states.keys.filter { isDown($0, now: now) }.sorted()
    }

    /// Ceux qu'un contrôle peut rétablir avant la fin de leur mise de côté.
    public func probeable(now: Date = Date()) -> [String] {
        downServices(now: now).filter { states[$0]?.until == nil }
    }

    public func isDown(_ service: String, now: Date = Date()) -> Bool {
        guard let state = states[service] else { return false }
        if let until = state.until { return now < until }
        return state.failures >= Self.failuresBeforePause && now.timeIntervalSince(state.lastFailure) < Self.pauseSeconds
    }
}
