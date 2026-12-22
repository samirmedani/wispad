import AppKit
import CoreGraphics
import Testing
@testable import WispadApp
@testable import WispadCore

/// Écoute du clavier appelée directement, sans fil ni vraie écoute : les événements sont fabriqués, datés, et jamais
/// envoyés à macOS.
struct KeyboardTapTests {
    private final class Outputs: @unchecked Sendable {
        @Guarded var delivered: [HotkeyOutput] = []
        var effects: [GestureEffect] { delivered.flatMap(\.effects) }
    }

    private func makeTap(_ outputs: Outputs) -> KeyboardTap {
        var system = KeyboardTapSystem()
        system.permissions = { .all }
        system.trusted = { true }
        system.create = { _ in nil }
        system.keyIsDown = { _ in false }
        return KeyboardTap(deliver: { outputs.delivered.append($0) }, system: system)
    }

    /// Une frappe datée `time` ms après une origine récente : l'intervalle entre deux appuis ne dépend pas de la charge.
    private func dated(_ event: CGEvent, _ time: Int, from origin: Int) -> CGEvent {
        event.timestamp = UInt64(origin + time) * 1_000_000
        return event
    }

    private func fn(down: Bool) throws -> CGEvent {
        let event = try #require(CGEvent(source: nil))
        event.type = .flagsChanged
        event.flags = down ? .maskSecondaryFn : []
        event.setIntegerValueField(.keyboardEventKeycode, value: Int64(ChordMatcher.functionKeyCode))
        return event
    }

    /// Événement système : `subtype` 8 et `state` 0x0A pour une touche de volume enfoncée, `subtype` 7 pour un clic.
    private func systemEvent(subtype: Int16, state: Int) throws -> CGEvent {
        let event = NSEvent.otherEvent(with: .systemDefined, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
                                       context: nil, subtype: subtype, data1: state << 8, data2: -1)
        return try #require(event?.cgEvent)
    }

    /// fn + volume avec les « touches F standard » : macOS n'envoie qu'un événement système, jamais une frappe.
    @Test func aVolumeKeyPressedWithFnIsACombination() throws {
        for (subtype, state, taps) in [(Int16(8), 0x0A, false), (8, 0x0B, true), (7, 0x0A, true)] {
            let outputs = Outputs()
            let tap = makeTap(outputs)
            let origin = KeyboardTap.now() - 2_000
            _ = tap.heard(.flagsChanged, dated(try fn(down: true), 0, from: origin))
            let passed = tap.heard(KeyboardTap.systemDefined, dated(try systemEvent(subtype: subtype, state: state), 60, from: origin))
            #expect(passed != nil)
            _ = tap.heard(.flagsChanged, dated(try fn(down: false), 120, from: origin))
            _ = tap.heard(.flagsChanged, dated(try fn(down: true), 240, from: origin))
            // Une touche de volume : ce n'était pas la moitié d'un double appui. Un clic ou un relâchement ne change rien.
            #expect(outputs.effects == (taps ? [.startToggle] : []), "subtype \(subtype), état \(state)")
        }
    }

    /// Le collage suit l'état du raccourci : enfoncé, relâché, remplacé, ou perdu avec l'écoute.
    @Test func theHeldShortcutIsKnownToThePaste() throws {
        final class Shortcuts: @unchecked Sendable {
            @Guarded var seen: [DictationShortcut] = []
        }
        let shortcuts = Shortcuts()
        var system = KeyboardTapSystem()
        system.permissions = { .all }
        system.create = { _ in nil }
        system.keyIsDown = { _ in true }
        system.shortcutChanged = { shortcuts.seen.append($0) }
        let tap = KeyboardTap(deliver: { _ in }, system: system)
        let origin = KeyboardTap.now() - 2_000
        _ = tap.heard(.flagsChanged, dated(try fn(down: true), 0, from: origin))
        _ = tap.heard(.flagsChanged, dated(try fn(down: false), 300, from: origin))
        tap.update { $0.keyCode = 49; $0.modifierFlags = ModifierMask.option }
        tap.update { $0.capturing = true }
        #expect(shortcuts.seen == [DictationShortcut(isHeld: true), DictationShortcut(), DictationShortcut(keyCode: 49)])
    }

    /// Un champ de mot de passe ou un gestionnaire de mots de passe garde le clavier : l'app sait lequel, une seule fois
    /// par changement, et l'apprend aussi quand il le rend.
    @Test func secureInputIsReportedWithItsHolder() {
        final class Reports: @unchecked Sendable {
            @Guarded var enabled = false
            @Guarded var holder: pid_t? = 4_242
            @Guarded var states: [SecureInputState?] = []
        }
        let reports = Reports()
        var system = KeyboardTapSystem()
        system.permissions = { .all }
        system.create = { _ in nil }
        system.secureInput = { reports.enabled }
        system.secureInputHolder = { reports.holder }
        let tap = KeyboardTap(deliver: { _ in }, secureInputChanged: { reports.states.append($0) }, system: system)
        tap.checkTap()
        #expect(reports.states.isEmpty)
        reports.enabled = true
        tap.checkTap()
        tap.checkTap()
        #expect(reports.states == [SecureInputState(pid: 4_242)])
        reports.holder = nil
        tap.checkTap()
        reports.enabled = false
        tap.checkTap()
        #expect(reports.states == [SecureInputState(pid: 4_242), SecureInputState(), nil])
    }
}
