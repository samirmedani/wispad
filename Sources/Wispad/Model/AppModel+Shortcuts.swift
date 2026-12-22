import AppKit
import Foundation
import WispadCore

/// Raccourcis : leur choix dans Réglages, et ce qu'ils déclenchent.
extension AppModel {
    /// Clic sur « Modifier » : la prochaine touche ou combinaison tapée dans la fenêtre devient le raccourci de dictée.
    /// Les raccourcis actuels sont suspendus pendant ce temps, pour pouvoir les retaper.
    func startRecordingShortcut() {
        guard !isRecordingShortcut else { return }
        stopRecordingShortcuts()
        isRecordingShortcut = true
    }

    /// Même chose pour « Coller la dernière dictée ».
    func startRecordingPasteShortcut() {
        guard !isRecordingPasteShortcut else { return }
        stopRecordingShortcuts()
        isRecordingPasteShortcut = true
    }

    func shortcutRecordingChanged() {
        hotkeys?.refreshConfig()
        guard isRecordingShortcut || isRecordingPasteShortcut else {
            shortcutRecorder.end()
            return
        }
        shortcutRecorder.start(typed: { [weak self] in self?.shortcutTyped($0) }, stop: { [weak self] in self?.stopRecordingShortcuts() })
    }

    /// Échap, Annuler, rangée disparue ou Wispad au second plan : plus aucune touche n'est lue.
    func stopRecordingShortcuts() {
        if isRecordingShortcut { isRecordingShortcut = false }
        if isRecordingPasteShortcut { isRecordingPasteShortcut = false }
        if shortcutProblem != nil { shortcutProblem = nil }
        if pasteShortcutProblem != nil { pasteShortcutProblem = nil }
    }

    /// Touche tapée pendant l'enregistrement, depuis la fenêtre ou, pour fn, depuis l'écoute du clavier qui l'avale.
    func shortcutTyped(_ typed: ShortcutCapture.Typed) {
        if isRecordingShortcut {
            recordShortcut(keyCode: typed.keyCode, flags: typed.flags)
        } else if isRecordingPasteShortcut {
            recordPasteShortcut(keyCode: typed.keyCode, flags: typed.flags)
        }
    }

    /// Échap seul annule ; une combinaison refusée laisse l'enregistrement ouvert avec la raison. Vrai si le raccourci
    /// de dictée a été enregistré.
    @discardableResult
    func recordShortcut(keyCode: Int, flags: UInt64) -> Bool {
        guard isRecordingShortcut, !cancelsRecording(keyCode: keyCode, flags: flags) else { return false }
        if let problem = PasteShortcutRules.dictationProblem(keyCode: keyCode, flags: flags, system: dependencies.systemShortcuts(),
                                                             paste: settings.pasteLastShortcut) {
            shortcutProblem = ShortcutText.message(for: problem, shortcut: KeyLabels.describe(keyCode: keyCode, modifiers: flags))
            return false
        }
        // En une fois : l'écoute du clavier ne voit jamais la nouvelle touche avec les anciens modificateurs.
        var updated = settings
        updated.keyCode = keyCode
        updated.modifierFlags = flags & ModifierMask.relevant
        settings = updated
        saveSettings()
        stopRecordingShortcuts()
        return true
    }

    /// Même règle pour « Coller la dernière dictée ».
    @discardableResult
    func recordPasteShortcut(keyCode: Int, flags: UInt64) -> Bool {
        guard isRecordingPasteShortcut, !cancelsRecording(keyCode: keyCode, flags: flags) else { return false }
        let candidate = PasteShortcut(keyCode: keyCode, modifiers: flags)
        let problem: PasteShortcutProblem?
        if flags & ModifierMask.function != 0, !PasteShortcutRules.carriesFunctionFlag(keyCode) {
            problem = .functionKey
        } else {
            problem = PasteShortcutRules.problem(
                candidate,
                system: dependencies.systemShortcuts(),
                dictation: (settings.keyCode, settings.modifierFlags)
            )
        }
        if let problem {
            pasteShortcutProblem = ShortcutText.message(for: problem, shortcut: KeyLabels.describe(candidate))
            return false
        }
        settings.pasteLastShortcut = candidate
        saveSettings()
        stopRecordingShortcuts()
        return true
    }

    private func cancelsRecording(keyCode: Int, flags: UInt64) -> Bool {
        guard keyCode == HotkeyLogic.escapeKeyCode, flags & PasteShortcut.modifierMask == 0 else { return false }
        stopRecordingShortcuts()
        return true
    }

    func resetPasteShortcut() {
        stopRecordingShortcuts()
        settings.pasteLastShortcut = .standard
        saveSettings()
    }

    func setPasteShortcutEnabled(_ enabled: Bool) {
        stopRecordingShortcuts()
        settings.pasteLastShortcut.enabled = enabled
        saveSettings()
    }

    /// Effets du raccourci, avant la dictée. Vrai : pris par l'accueil, aucune dictée ne démarre.
    func shortcutReceived(_ output: HotkeyOutput) -> Bool {
        onboarding?.takesShortcut(output) ?? false
    }

    /// Dictée mains libres lancée ou arrêtée sans le raccourci : menu de la barre des menus, bouton micro de la barre
    /// latérale. Arrêter avec Maj tenue envoie le message, comme le raccourci.
    func toggleHandsFreeDictation() {
        switch coordinator.phase {
        case .listening:
            hotkeys?.sessionEnded()
            let send = NSEvent.modifierFlags.contains(.shift)
            coordinator.enqueue { [coordinator] in coordinator.endCapture(sendAfterPaste: send) }
        case .starting:
            return
        case .idle, .finishing, .failure:
            hotkeys?.externalToggleStarted()
            coordinator.enqueue { [coordinator] in await coordinator.begin(.toggle) }
        }
    }
}
