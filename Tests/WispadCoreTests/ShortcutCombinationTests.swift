import Testing
@testable import WispadCore

/// Raccourci combiné à d'autres touches : disposition de fenêtres (fn ⌃ ←), début et fin de ligne (fn ← puis fn →),
/// sélection (fn ⇧ ←), volume, et touche d'un raccourci personnel relâchée après son modificateur. Rien ne doit
/// démarrer tout seul, ni s'écrire dans l'app.
struct ShortcutCombinationTests {
    private let fnKey = ChordMatcher.functionKeyCode
    private let fn = ModifierMask.function
    private let control = ModifierMask.control
    private let option = ModifierMask.option
    private let shift = ModifierMask.shift
    private let controlKey = 59, shiftKey = 56, optionKey = 58, commandKey = 55
    private let left = 123, right = 124, space = 49

    private func flags(_ keyCode: Int, _ flags: UInt64, at time: Int) -> KeyEvent {
        KeyEvent(phase: .flags, keyCode: keyCode, flags: flags, time: time)
    }

    private func key(_ phase: KeyPhase, _ keyCode: Int, _ flags: UInt64 = 0, autorepeat: Bool = false, at time: Int) -> KeyEvent {
        KeyEvent(phase: phase, keyCode: keyCode, flags: flags, autorepeat: autorepeat, time: time)
    }

    // MARK: - fn

    /// fn ⌃ ← place la fenêtre à gauche : ⌃ relâchée avant fn n'est pas un appui sur fn.
    @Test func windowTilingNeverStartsADictation() {
        for (label, arrow, controlUp, fnUp) in [("rapide", 1_150, 1_300, 1_360), ("lente", 1_300, 1_700, 1_950)] {
            var keyboard = Keyboard()
            keyboard.press(flags(fnKey, fn, at: 1_000))
            keyboard.see(flags(controlKey, fn | control, at: 1_080))
            #expect(!keyboard.see(key(.down, left, fn | control, at: arrow)).swallow)
            keyboard.see(key(.up, left, fn | control, at: arrow + 80))
            keyboard.see(flags(controlKey, fn, at: controlUp))
            keyboard.release(flags(fnKey, 0, at: fnUp))
            keyboard.advance(to: 5_000)
            #expect(keyboard.effects.isEmpty, "\(label)")
            #expect(keyboard.logic.engine.isIdle, "\(label)")
        }
    }

    /// Début puis fin de ligne : deux combinaisons rapprochées ne font pas un double appui.
    @Test func twoQuickCombinationsAreNotADoubleTap() {
        var keyboard = Keyboard()
        for (start, arrow) in [(1_000, left), (1_280, right)] {
            keyboard.press(flags(fnKey, fn, at: start))
            keyboard.see(key(.down, arrow, fn, at: start + 60))
            keyboard.see(key(.up, arrow, fn, at: start + 120))
            keyboard.release(flags(fnKey, 0, at: start + 150))
        }
        keyboard.advance(to: 5_000)
        #expect(keyboard.effects.isEmpty)
        #expect(!keyboard.logic.engine.isToggleLatched)
    }

    /// Un vrai double appui après une combinaison compte toujours.
    @Test func aDoubleTapStillWorksRightAfterACombination() {
        var keyboard = Keyboard()
        keyboard.press(flags(fnKey, fn, at: 1_000))
        keyboard.see(key(.down, left, fn, at: 1_060))
        keyboard.see(key(.up, left, fn, at: 1_120))
        keyboard.release(flags(fnKey, 0, at: 1_150))
        keyboard.press(flags(fnKey, fn, at: 1_300))
        keyboard.release(flags(fnKey, 0, at: 1_360))
        #expect(keyboard.effects.isEmpty)
        keyboard.press(flags(fnKey, fn, at: 1_500))
        #expect(keyboard.effects == [.startToggle])
    }

    /// fn, puis ⇧ et une flèche : sélection jusqu'au début de la ligne, ⇧ relâchée avant fn.
    @Test func selectingWithShiftPressedAfterFnStartsNothing() {
        var keyboard = Keyboard()
        keyboard.press(flags(fnKey, fn, at: 1_000))
        keyboard.see(flags(shiftKey, fn | shift, at: 1_060))
        keyboard.see(key(.down, left, fn | shift, at: 1_130))
        keyboard.see(key(.up, left, fn | shift, at: 1_200))
        keyboard.see(flags(shiftKey, fn, at: 1_280))
        keyboard.release(flags(fnKey, 0, at: 1_330))
        keyboard.advance(to: 5_000)
        #expect(keyboard.effects.isEmpty)
        #expect(keyboard.logic.engine.isIdle)
    }

    /// « Maj pour envoyer », ⇧ relâchée avant fn : un arrêt, aucune dictée fantôme, et la dictée suivante répond.
    @Test func shiftToSendReleasedBeforeFnLeavesTheShortcutFree() {
        for fnUp in [3_200, 3_370] {
            var keyboard = Keyboard()
            keyboard.press(flags(fnKey, fn, at: 1_000))
            keyboard.advance(to: 1_200)
            #expect(keyboard.see(flags(shiftKey, fn | shift, at: 3_000)).sendAfterPaste)
            keyboard.see(flags(shiftKey, fn, at: 3_120))
            keyboard.release(flags(fnKey, 0, at: fnUp))
            #expect(keyboard.effects == [.startPushToTalk, .stopPushToTalk])
            keyboard.press(flags(fnKey, fn, at: fnUp + 200))
            keyboard.advance(to: fnUp + 600)
            #expect(keyboard.effects == [.startPushToTalk, .stopPushToTalk, .startPushToTalk])
        }
    }

    /// fn encore tenue après une lettre : ni ⌘ ni ⌃ tapées ensuite ne relancent une dictée.
    @Test func anotherModifierWhileFnStaysDownStartsNothing() {
        var keyboard = Keyboard()
        keyboard.press(flags(fnKey, fn, at: 1_000))
        keyboard.advance(to: 1_200)
        keyboard.see(key(.down, 0, fn, at: 3_000))
        keyboard.see(key(.up, 0, fn, at: 3_080))
        keyboard.see(flags(commandKey, fn | ModifierMask.command, at: 3_200))
        keyboard.see(flags(commandKey, fn, at: 3_300))
        keyboard.advance(to: 4_000)
        keyboard.release(flags(fnKey, 0, at: 4_100))
        keyboard.advance(to: 6_000)
        // Lettre tapée après deux secondes d'écoute : c'était une vraie dictée, elle s'arrête et se transcrit.
        #expect(keyboard.effects == [.startPushToTalk, .stopPushToTalk])
    }

    /// Combinaison faite sans se presser : le micro s'est ouvert au seuil du maintien, la flèche l'abandonne.
    @Test func aSlowCombinationAbandonsTheDictationItOpened() {
        var keyboard = Keyboard()
        keyboard.press(flags(fnKey, fn, at: 1_000))
        keyboard.advance(to: 1_200)
        #expect(keyboard.effects == [.startPushToTalk])
        #expect(!keyboard.see(key(.down, left, fn, at: 1_600)).swallow)
        keyboard.see(key(.up, left, fn, at: 1_680))
        keyboard.release(flags(fnKey, 0, at: 1_800))
        keyboard.advance(to: 5_000)
        #expect(keyboard.effects == [.startPushToTalk, .abandon])
        #expect(keyboard.logic.engine.isIdle)
    }

    /// Maj n'abandonne jamais : une dictée d'un mot, arrêtée et envoyée aussitôt, est gardée.
    @Test func shiftNeverAbandonsAShortDictation() {
        var keyboard = Keyboard()
        keyboard.press(flags(fnKey, fn, at: 1_000))
        keyboard.advance(to: 1_200)
        #expect(keyboard.see(flags(shiftKey, fn | shift, at: 1_800)).sendAfterPaste)
        #expect(keyboard.effects == [.startPushToTalk, .stopPushToTalk])
    }

    /// Volume, avec les « touches F standard » : une touche combinée comme une autre.
    @Test func aMediaKeyIsACombination() {
        var keyboard = Keyboard()
        keyboard.press(flags(fnKey, fn, at: 1_000))
        keyboard.see(key(.down, HotkeyLogic.mediaKeyCode, fn, at: 1_090))
        keyboard.advance(to: 1_600)
        keyboard.release(flags(fnKey, 0, at: 1_600))
        keyboard.advance(to: 5_000)
        #expect(keyboard.effects.isEmpty)
    }

    // MARK: - Raccourci personnel

    /// ⌥ Espace, ⌥ relâchée la première : les répétitions d'Espace ne s'écrivent pas dans l'app.
    @Test func theKeyStaysSwallowedUntilItsOwnRelease() {
        var keyboard = Keyboard(HotkeyConfig(keyCode: space, modifierFlags: option))
        #expect(keyboard.press(key(.down, space, option, at: 1_000)).swallow)
        for time in stride(from: 1_250, through: 2_990, by: 33) {
            #expect(keyboard.see(key(.down, space, option, autorepeat: true, at: time)).swallow)
        }
        keyboard.see(flags(optionKey, 0, at: 3_000))
        #expect(keyboard.effects == [.startPushToTalk, .stopPushToTalk])
        for time in stride(from: 3_010, through: 3_090, by: 33) {
            #expect(keyboard.see(key(.down, space, autorepeat: true, at: time)).swallow)
        }
        #expect(keyboard.release(key(.up, space, at: 3_095)).swallow)
        // Une espace tapée ensuite est à l'app.
        #expect(!keyboard.see(key(.down, space, at: 4_000)).swallow)
        #expect(!keyboard.see(key(.down, space, autorepeat: true, at: 4_300)).swallow)
        #expect(!keyboard.see(key(.up, space, at: 4_350)).swallow)
        #expect(keyboard.effects == [.startPushToTalk, .stopPushToTalk])
    }

    /// Même raccourci, ⇧ enfoncée pour envoyer pendant qu'Espace est tenue.
    @Test func shiftToSendNeverLeaksTheKey() {
        var keyboard = Keyboard(HotkeyConfig(keyCode: space, modifierFlags: option, capturing: true))
        keyboard.press(key(.down, space, option, at: 1_000))
        keyboard.advance(to: 1_200)
        #expect(keyboard.see(flags(shiftKey, option | shift, at: 3_000)).sendAfterPaste)
        for time in stride(from: 3_010, through: 3_150, by: 33) {
            #expect(keyboard.see(key(.down, space, option | shift, autorepeat: true, at: time)).swallow)
        }
        #expect(keyboard.release(key(.up, space, option | shift, at: 3_160)).swallow)
        #expect(keyboard.effects == [.startPushToTalk, .stopPushToTalk])
    }

    /// Relâchement perdu : la frappe suivante de la même touche est à l'app, jamais avalée à tort.
    @Test func aLostReleaseNeverSwallowsTheNextPress() {
        var keyboard = Keyboard(HotkeyConfig(keyCode: space, modifierFlags: option))
        keyboard.press(key(.down, space, option, at: 1_000))
        keyboard.see(flags(optionKey, 0, at: 1_080))
        keyboard.held = false
        #expect(!keyboard.see(key(.down, space, at: 5_000)).swallow)
        #expect(!keyboard.see(key(.up, space, at: 5_060)).swallow)
    }
}
