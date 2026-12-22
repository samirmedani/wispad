import Foundation
import WispadCore

/// Contrôles des services mis de côté, de plus en plus espacés (`ServiceHealth.probeDelay`). Rien ne tourne tant que
/// tous répondent : au repos, l'app ne se réveille pas pour eux.
@MainActor
final class ServiceWatch {
    private let wait: @MainActor (TimeInterval) async throws -> Void
    private let check: @MainActor () async -> Bool
    private var down: Set<String> = []
    private var task: Task<Void, Never>?

    /// `check` contrôle les services en panne et dit s'il en reste.
    init(wait: @escaping @MainActor (TimeInterval) async throws -> Void, check: @escaping @MainActor () async -> Bool) {
        self.wait = wait
        self.check = check
    }

    deinit { task?.cancel() }

    /// Services mis de côté maintenant : un nouveau remet le rythme au début, le dernier repris arrête tout.
    func follow(_ services: [String]) {
        let known = down
        down = Set(services)
        if down.isEmpty {
            task?.cancel()
            task = nil
        } else if task == nil || !down.isSubset(of: known) {
            task?.cancel()
            task = Task { [weak self, wait] in
                var attempts = 0
                while (try? await wait(ServiceHealth.probeDelay(after: attempts))) != nil, !Task.isCancelled {
                    guard await self?.check() == true, !Task.isCancelled else { break }
                    attempts += 1
                }
                // La mise de côté a pu expirer d'elle-même ; remplacé entre-temps, ce rythme ne touche à rien.
                if !Task.isCancelled { self?.task = nil }
            }
        }
    }
}
