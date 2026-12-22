import Foundation
import Network
import os

/// Connexion à internet, suivie en continu par le système. Rien n'est envoyé : macOS dit seulement si une route existe.
final class NetworkStatus: @unchecked Sendable {
    static let shared = NetworkStatus()
    private let monitor = NWPathMonitor()
    private struct State {
        /// Supposée présente tant que le système n'a rien dit : on ne bascule jamais sur le Mac à tort au lancement.
        var online = true
        /// Partage de connexion, forfait ou mode données réduites.
        var metered = false
        var onReturn: [@Sendable () -> Void] = []
    }
    private let state = OSAllocatedUnfairLock(initialState: State())

    private init() {
        monitor.pathUpdateHandler = { [state] path in
            let online = path.status == .satisfied, metered = path.isExpensive || path.isConstrained
            let handlers = state.withLock { state -> [@Sendable () -> Void] in
                defer { (state.online, state.metered) = (online, metered) }
                return online && (!state.online || state.metered && !metered) ? state.onReturn : []
            }
            for handler in handlers { handler() }
        }
        monitor.start(queue: DispatchQueue(label: "com.yatofix.wispad.network", qos: .utility))
    }

    var isOnline: Bool { state.withLock { $0.online } }

    /// Appelé hors du fil principal quand la connexion revient après une coupure, ou n'est plus limitée.
    func whenBack(_ handler: @escaping @Sendable () -> Void) {
        state.withLock { $0.onReturn.append(handler) }
    }
}
