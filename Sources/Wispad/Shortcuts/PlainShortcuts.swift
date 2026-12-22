import AppKit
import Carbon
import WispadCore

/// Combinaisons que macOS signale à Wispad sans aucune autorisation. Elles remplacent l'écoute du clavier tant qu'elle ne
/// reçoit pas les frappes des autres apps.
@MainActor
final class PlainShortcuts {
    enum Action: UInt32, CaseIterable {
        case dictate = 1, pasteLast, cancel
    }

    /// Enregistrement auprès de macOS, remplacé dans les tests.
    struct System {
        var register: @MainActor (PasteShortcut, Action) -> EventHotKeyRef? = { shortcut, action in
            var key: EventHotKeyRef?
            let id = EventHotKeyID(signature: PlainShortcuts.signature, id: action.rawValue)
            let status = RegisterEventHotKey(UInt32(shortcut.keyCode), UInt32(shortcut.carbonModifiers), id,
                                             GetEventDispatcherTarget(), 0, &key)
            return status == noErr ? key : nil
        }
        var unregister: @MainActor (EventHotKeyRef) -> Void = { UnregisterEventHotKey($0) }
        var enabledInSystem: @MainActor () -> [PasteShortcut] = { SystemShortcuts.enabled() }
        var voiceOver: @MainActor () -> Bool = { NSWorkspace.shared.isVoiceOverEnabled }
    }

    nonisolated static let signature = OSType(0x5753_5044) // « WSPD »

    /// Enfoncée (vrai) ou relâchée.
    private let pressed: (Action, Bool) -> Void
    let system: System
    private var handler: EventHandlerRef?
    private var keys: [Action: (shortcut: PasteShortcut, key: EventHotKeyRef)] = [:]
    private var held: Set<UInt32> = []

    init(system: System = System(), pressed: @escaping (Action, Bool) -> Void) {
        self.system = system
        self.pressed = pressed
    }

    /// Met `shortcut` à la place de l'ancienne combinaison ; nil : aucune. Rend ce qui répond vraiment.
    @discardableResult
    func set(_ shortcut: PasteShortcut?, for action: Action) -> PasteShortcut? {
        if let current = keys[action] {
            if let shortcut, current.shortcut.sameCombination(as: shortcut) { return shortcut }
            system.unregister(current.key)
            keys[action] = nil
            // Tenue au moment où elle disparaît : son relâchement n'arrivera plus.
            if held.remove(action.rawValue) != nil { pressed(action, false) }
        }
        guard let shortcut else { return nil }
        installHandler()
        guard let key = system.register(shortcut, action) else {
            hotkeyLog.notice("combinaison sans autorisation refusée par macOS")
            return nil
        }
        keys[action] = (shortcut, key)
        return shortcut
    }

    func clear() {
        Action.allCases.forEach { set(nil, for: $0) }
    }

    func receive(_ id: UInt32, down: Bool) {
        guard let action = Action(rawValue: id), keys[action] != nil else { return }
        if down { held.insert(id) } else { held.remove(id) }
        pressed(action, down)
    }

    private func installHandler() {
        guard handler == nil else { return }
        var events = [EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
                      EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased))]
        InstallEventHandler(GetEventDispatcherTarget(), plainShortcutHandler, events.count, &events,
                            Unmanaged.passUnretained(self).toOpaque(), &handler)
    }
}

private func plainShortcutHandler(_: EventHandlerCallRef?, event: EventRef?, info: UnsafeMutableRawPointer?) -> OSStatus {
    guard let event, let info else { return OSStatus(eventNotHandledErr) }
    var id = EventHotKeyID()
    guard GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                            MemoryLayout<EventHotKeyID>.size, nil, &id) == noErr,
          id.signature == PlainShortcuts.signature else { return OSStatus(eventNotHandledErr) }
    let down = GetEventKind(event) == UInt32(kEventHotKeyPressed)
    let number = id.id, shortcuts = UncheckedSendable(Unmanaged<PlainShortcuts>.fromOpaque(info).takeUnretainedValue())
    // Carbon appelle toujours sur le fil principal.
    MainActor.assumeIsolated { shortcuts.value.receive(number, down: down) }
    return noErr
}
