import Carbon
import Testing
@testable import WispadApp
import WispadCore

/// Les combinaisons enregistrées auprès de macOS, qui répondent sans autorisation. Rien n'est enregistré pour de vrai.
@MainActor
struct PlainShortcutsTests {
    private final class Registry {
        var live: [PlainShortcuts.Action: Int] = [:]
        var refused = false
        var calls = 0
        var pressed: [String] = []
        private var actions: [EventHotKeyRef: PlainShortcuts.Action] = [:]

        @MainActor func shortcuts() -> PlainShortcuts {
            var system = PlainShortcuts.System()
            system.register = { [self] _, action in
                calls += 1
                guard !refused, let key = EventHotKeyRef(bitPattern: calls) else { return nil }
                live[action, default: 0] += 1
                actions[key] = action
                return key
            }
            system.unregister = { [self] key in actions.removeValue(forKey: key).map { live[$0, default: 0] -= 1 } }
            return PlainShortcuts(system: system) { [self] action, down in pressed.append("\(action) \(down ? "bas" : "haut")") }
        }
    }

    private let other = PasteShortcut(keyCode: 2, modifiers: ModifierMask.control | ModifierMask.shift)

    @Test func theSameCombinationIsRegisteredOnce() {
        let registry = Registry(), shortcuts = registry.shortcuts()
        #expect(shortcuts.set(PlainShortcut.standard, for: .dictate) != nil)
        #expect(shortcuts.set(PlainShortcut.standard, for: .dictate) != nil)
        #expect(registry.calls == 1)
        shortcuts.set(other, for: .dictate)
        #expect(registry.live[.dictate] == 1, "l'ancienne est rendue à macOS")
        shortcuts.clear()
        #expect(registry.live[.dictate] == 0)
    }

    @Test func aRefusedCombinationIsNotPromised() {
        let registry = Registry(), shortcuts = registry.shortcuts()
        registry.refused = true
        #expect(shortcuts.set(PlainShortcut.standard, for: .dictate) == nil)
        shortcuts.receive(PlainShortcuts.Action.dictate.rawValue, down: true)
        #expect(registry.pressed.isEmpty)
    }

    /// Sans ce relâchement, une dictée « maintenir » ne s'arrêterait jamais.
    @Test func removingAHeldCombinationReleasesIt() {
        let registry = Registry(), shortcuts = registry.shortcuts()
        shortcuts.set(PlainShortcut.standard, for: .dictate)
        shortcuts.receive(PlainShortcuts.Action.dictate.rawValue, down: true)
        shortcuts.set(nil, for: .dictate)
        #expect(registry.pressed == ["dictate bas", "dictate haut"])
    }
}
