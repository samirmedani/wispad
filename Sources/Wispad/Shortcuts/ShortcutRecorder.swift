import AppKit
import WispadCore

/// « Modifier » dans Réglages › Raccourci, pour la dictée comme pour « Coller la dernière dictée ». Seules comptent les
/// touches tapées dans une fenêtre de Wispad : ce qu'on tape dans une autre app ne peut pas devenir un raccourci.
/// L'enregistrement s'arrête dès que la fenêtre ou Wispad n'a plus le clavier.
@MainActor
final class ShortcutRecorder {
    private var capture = ShortcutCapture()
    private var monitor: Any?
    private var observers: [any NSObjectProtocol] = []

    func start(typed: @escaping @MainActor (ShortcutCapture.Typed) -> Void, stop: @escaping @MainActor () -> Void) {
        end()
        capture = ShortcutCapture()
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { [weak self] event in
            let down = event.type == .keyDown
            let key = KeyEvent(phase: down ? .down : .flags, keyCode: Int(event.keyCode), flags: UInt64(event.modifierFlags.rawValue),
                               autorepeat: down && event.isARepeat, time: 0)
            MainActor.assumeIsolated {
                if let shortcut = self?.capture.handle(key) { typed(shortcut) }
            }
            // Avalée : la combinaison essayée ne déclenche rien dans la fenêtre. Les modificateurs lui restent.
            return down ? nil : event
        }
        observers = [NSApplication.didResignActiveNotification, NSWindow.didResignKeyNotification].map { name in
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { stop() }
            }
        }
    }

    func end() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
    }
}
