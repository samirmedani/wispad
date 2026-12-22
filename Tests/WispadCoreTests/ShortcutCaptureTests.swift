import Testing
@testable import WispadCore

/// « Modifier » dans Réglages › Raccourci : quel raccourci forment les touches tapées, et lesquels sont acceptés.
struct ShortcutCaptureTests {
    private let fn = ModifierMask.function, option = ModifierMask.option, command = ModifierMask.command
    private let control = ModifierMask.control, shift = ModifierMask.shift

    private func flags(_ keyCode: Int, _ flags: UInt64) -> KeyEvent { KeyEvent(phase: .flags, keyCode: keyCode, flags: flags, time: 0) }
    private func down(_ keyCode: Int, _ flags: UInt64 = 0, autorepeat: Bool = false) -> KeyEvent {
        KeyEvent(phase: .down, keyCode: keyCode, flags: flags, autorepeat: autorepeat, time: 0)
    }

    private func typed(_ events: [KeyEvent]) -> [ShortcutCapture.Typed] {
        var capture = ShortcutCapture()
        return events.compactMap { capture.handle($0) }
    }

    @Test func aKeyCountsWhenPressedWithItsModifiers() {
        #expect(typed([flags(58, option), down(49, option), down(49, option, autorepeat: true)]) == [.init(keyCode: 49, flags: option)])
        // Frappe de fn telle qu'un clavier l'enverrait comme une touche : ignorée.
        #expect(typed([down(ChordMatcher.functionKeyCode, fn)]).isEmpty)
    }

    @Test func aLoneModifierCountsWhenReleasedAlone() {
        for modifier in LoneModifier.all {
            #expect(typed([flags(modifier.keyCode, modifier.mask), flags(modifier.keyCode, 0)])
                == [.init(keyCode: modifier.keyCode, flags: modifier.mask)])
        }
        // Modificateurs de gauche et ⇧ : jamais un raccourci à eux seuls.
        for (keyCode, mask) in [(58, option), (55, command), (59, control), (56, shift), (60, shift)] {
            #expect(typed([flags(keyCode, mask), flags(keyCode, 0)]).isEmpty)
        }
    }

    /// fn + F5 sur un clavier de MacBook : F5, et le relâchement de fn n'en fait pas un autre raccourci.
    @Test func aModifierUsedInACombinationIsNotAlone() {
        #expect(typed([flags(63, fn), down(96, fn), flags(63, 0)]) == [.init(keyCode: 96, flags: fn)])
        #expect(typed([flags(61, option), flags(56, option | shift), flags(56, option), flags(61, 0)]).isEmpty)
        #expect(typed([flags(61, option), flags(56, option | shift), flags(61, shift), flags(56, 0)]).isEmpty)
        // Relâchement seul : l'appui n'a pas été vu.
        #expect(typed([flags(63, 0)]).isEmpty)
    }

    // MARK: - Règles du raccourci de dictée

    @Test func keysThatWriteNothingWorkAlone() {
        for modifier in LoneModifier.all {
            #expect(PasteShortcutRules.dictationProblem(keyCode: modifier.keyCode, flags: modifier.mask) == nil)
        }
        #expect(PasteShortcutRules.functionRow.count == 20)
        for keyCode in PasteShortcutRules.functionRow {
            #expect(PasteShortcutRules.dictationProblem(keyCode: keyCode, flags: fn) == nil)
        }
        #expect(PasteShortcutRules.dictationProblem(keyCode: 49, flags: fn) == nil)
        #expect(PasteShortcutRules.dictationProblem(keyCode: 49, flags: option) == nil)
    }

    @Test func keysThatWriteOrMoveAreRefusedAlone() {
        // A, Entrée, Espace, tabulation, retour arrière ; ← et Début, que macOS marque toujours de fn.
        for (keyCode, extra) in [(0, 0), (36, 0), (49, 0), (48, 0), (51, 0), (123, fn), (115, fn)] as [(Int, UInt64)] {
            #expect(PasteShortcutRules.dictationProblem(keyCode: keyCode, flags: extra) == .needsModifier)
            #expect(PasteShortcutRules.dictationProblem(keyCode: keyCode, flags: extra | shift) == .needsModifier)
        }
        #expect(PasteShortcutRules.dictationProblem(keyCode: 53, flags: control | option) == .escape)
        #expect(PasteShortcutRules.dictationProblem(keyCode: 58, flags: option) == .modifierOnly)
    }

    @Test func combinationsOfAppsAndMacOSAreRefused() {
        #expect(PasteShortcutRules.dictationProblem(keyCode: 8, flags: command) == .reserved(.copy))
        #expect(PasteShortcutRules.dictationProblem(keyCode: 40, flags: command) == .commandOnly)
        #expect(PasteShortcutRules.dictationProblem(keyCode: 49, flags: command) == .reserved(.spotlight))
        #expect(PasteShortcutRules.dictationProblem(keyCode: 9, flags: control | option, paste: .standard) == .sameAsPaste)
        // « Coller la dernière dictée » désactivé : sa combinaison est libre.
        let disabled = PasteShortcut(keyCode: 9, modifiers: control | option, enabled: false)
        #expect(PasteShortcutRules.dictationProblem(keyCode: 9, flags: control | option, paste: disabled) == nil)
        // F11 affiche le bureau tant que macOS le garde.
        let desktop = PasteShortcut(keyCode: 103, modifiers: 0)
        #expect(PasteShortcutRules.dictationProblem(keyCode: 103, flags: fn, system: [desktop]) == .system)
    }
}
