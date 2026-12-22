import AppKit
import ApplicationServices
import WispadCore

/// Touches envoyées et attendues. Toutes sont marquées : l'écoute du clavier de Wispad les laisse passer sans les
/// prendre pour une frappe de l'utilisateur.
extension TextInserter {
    enum Key {
        static let `return`: CGKeyCode = 0x24
        static let delete: CGKeyCode = 0x33
        static let command: CGKeyCode = 0x37
    }

    private static func source() -> CGEventSource? {
        let source = CGEventSource(stateID: .combinedSessionState)
        source?.userData = KeyboardTap.syntheticMarker
        return source
    }

    /// Une touche appuyée puis relâchée, avec ces modificateurs seulement, quoi que l'utilisateur tienne au même moment.
    @MainActor static func postKey(_ key: CGKeyCode, flags: CGEventFlags = [], characters: [UniChar] = []) -> Bool {
        let source = source()
        guard let down = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: false) else { return false }
        for event in [down, up] {
            event.flags = flags
            if !characters.isEmpty { event.keyboardSetUnicodeString(stringLength: characters.count, unicodeString: characters) }
            event.post(tap: .cghidEventTap)
        }
        return true
    }

    /// ⌘V comme au clavier : ⌘ enfoncée, V, puis ⌘ relâchée, envoyés au système (l'app au premier plan, vérifiée
    /// juste avant). Chrome et les apps Electron ignorent parfois un ⌘V adressé à leur processus ou porté par la
    /// seule touche V (régression du 13 octobre 2026 : texte absent du champ).
    @MainActor static func postCommandV() -> Bool {
        guard let events = pasteEvents() else { return false }
        for event in events { event.post(tap: .cghidEventTap) }
        return true
    }

    @MainActor static func pasteEvents() -> [CGEvent]? {
        let source = source()
        let key = KeyboardLayout.keyCode(for: "v") ?? 9
        guard let commandDown = CGEvent(keyboardEventSource: source, virtualKey: Key.command, keyDown: true),
              let down = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: false),
              let commandUp = CGEvent(keyboardEventSource: source, virtualKey: Key.command, keyDown: false) else { return nil }
        commandDown.flags = .maskCommand
        down.flags = .maskCommand
        up.flags = .maskCommand
        commandUp.flags = []
        return [commandDown, down, up, commandUp]
    }

    /// Le texte tapé comme au clavier, par morceaux de quelques caractères. Un retour à la ligne part en ⇧↩, qui va à la
    /// ligne sans envoyer un message.
    @MainActor static func typeCharacters(_ text: String) async -> Bool {
        for chunk in typingChunks(text) {
            guard !Task.isCancelled else { return false }
            guard chunk == "\n" ? postKey(Key.return, flags: .maskShift) : postKey(0, characters: Array(chunk.utf16))
            else { return false }
            try? await Task.sleep(nanoseconds: 3_000_000)
        }
        return true
    }

    /// Morceaux de 16 unités UTF-16 au plus, sans couper un caractère ; chaque retour à la ligne est seul.
    nonisolated static func typingChunks(_ text: String) -> [String] {
        var chunks: [String] = []
        var current = ""
        for character in text {
            if character == "\n" || character == "\r\n" {
                if !current.isEmpty { chunks.append(current); current = "" }
                chunks.append("\n")
                continue
            }
            if current.utf16.count + String(character).utf16.count > 16 { chunks.append(current); current = "" }
            current.append(character)
        }
        if !current.isEmpty { chunks.append(current) }
        return chunks
    }

    /// Parties de dix morceaux, soit 160 caractères : la cible est revérifiée entre deux.
    nonisolated static func typingParts(_ text: String) -> [String] {
        let chunks = typingChunks(text)
        return stride(from: 0, to: chunks.count, by: 10).map { chunks[$0..<min($0 + 10, chunks.count)].joined() }
    }

    /// Attente des touches modificatrices tenues au moment de coller (raccourci de capture d'écran, touche gardée
    /// enfoncée). Le 17 octobre 2026, une touche tenue 2,4 s juste après une dictée faisait échouer le collage, qui
    /// n'attendait que 0,8 s : le texte part maintenant dès qu'elle est relâchée.
    static let modifierReleaseLimit = 5.0

    /// Un délai expiré est un échec récupérable, jamais une permission d'envoyer ⌃⌥⌘V. Rend les touches encore tenues
    /// (masques `ModifierMask`), 0 si toutes sont relâchées.
    ///
    /// La dictée suivante peut déjà tenir le raccourci. fn n'est alors pas attendue : le ⌘V envoyé porte ses propres
    /// modificateurs. Les autres le sont sans limite, pour coller les textes dans l'ordre : le délai ne court qu'une fois
    /// le raccourci relâché.
    static func waitForModifierRelease(
        limit: Double = modifierReleaseLimit,
        flags: @MainActor () -> CGEventFlags = { CGEventSource.flagsState(.hidSystemState) },
        shortcut: @MainActor () -> DictationShortcut = { KeyboardTap.dictationShortcut }
    ) async -> UInt64 {
        var deadline = Date().addingTimeInterval(limit)
        while true {
            let shortcut = shortcut()
            var held = flags().rawValue & ModifierMask.relevant
            if shortcut.keyCode == ChordMatcher.functionKeyCode { held &= ~ModifierMask.function }
            if shortcut.isHeld { deadline = Date().addingTimeInterval(limit) }
            let remaining = deadline.timeIntervalSinceNow
            guard held != 0, remaining > 0, !Task.isCancelled else { return held }
            await waitForFlagsChangedOrTimeout(seconds: min(remaining, 0.15))
        }
    }

    @MainActor
    private final class ModifierReleaseWaiter: Sendable {
        private var continuation: CheckedContinuation<Void, Never>?
        private var globalMonitor: Any?
        private var localMonitor: Any?
        private var timeoutWork: DispatchWorkItem?

        func start(_ continuation: CheckedContinuation<Void, Never>, timeout: Double) {
            self.continuation = continuation
            globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged) { [weak self] _ in
                Task { @MainActor in self?.finish() }
            }
            localMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
                self?.finish()
                return event
            }
            let work = DispatchWorkItem { [weak self] in
                self?.finish()
            }
            timeoutWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + timeout, execute: work)
        }

        func finish() {
            guard let continuation else { return }
            self.continuation = nil
            if let globalMonitor {
                NSEvent.removeMonitor(globalMonitor)
                self.globalMonitor = nil
            }
            if let localMonitor {
                NSEvent.removeMonitor(localMonitor)
                self.localMonitor = nil
            }
            timeoutWork?.cancel()
            timeoutWork = nil
            continuation.resume()
        }
    }

    private static func waitForFlagsChangedOrTimeout(seconds: Double) async {
        let waiter = ModifierReleaseWaiter()
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                waiter.start(continuation, timeout: seconds)
            }
        } onCancel: {
            Task { @MainActor in waiter.finish() }
        }
    }

    /// « ⇧ », « ⇧⌘ », « ⌥ fn » : les touches modificatrices dans l'ordre des menus de macOS.
    nonisolated static func modifierNames(_ flags: UInt64) -> String {
        let symbols = PasteShortcut.modifierSymbols(flags).joined()
        guard flags & ModifierMask.function != 0 else { return symbols }
        return symbols.isEmpty ? "fn" : symbols + " fn"
    }
}
