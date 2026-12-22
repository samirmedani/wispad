import Foundation
import os
import WispadCore

/// Écrit les réglages hors du fil principal, en groupant une rafale (curseur, texte tapé). `AppSettings.save` relit le
/// bloc enregistré pour n'en rien perdre : plusieurs conversions JSON, que chaque frappe faisait attendre.
final class SettingsWriter: Sendable {
    private let queue = DispatchQueue(label: "com.yatofix.wispad.settings", qos: .utility)
    private let waiting = OSAllocatedUnfairLock<AppSettings?>(initialState: nil)
    private let delay: TimeInterval
    private let write: @Sendable (AppSettings) -> Void

    init(delay: TimeInterval = 0.3, write: @escaping @Sendable (AppSettings) -> Void = { $0.save() }) {
        self.delay = delay
        self.write = write
    }

    /// Rend la main tout de suite. Écrit au plus tard après `delay`, dans le dernier état demandé.
    func save(_ settings: AppSettings) {
        let first = waiting.withLock { waiting in
            defer { waiting = settings }
            return waiting == nil
        }
        if first { queue.asyncAfter(deadline: .now() + delay) { self.writeWaiting() } }
    }

    /// À la fermeture de l'app : ce qui attend est écrit avant de rendre la main.
    func flush() {
        queue.sync { writeWaiting() }
    }

    private func writeWaiting() {
        let settings = waiting.withLock { waiting in
            defer { waiting = nil }
            return waiting
        }
        if let settings { write(settings) }
    }
}
