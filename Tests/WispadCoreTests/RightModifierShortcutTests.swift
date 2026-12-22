import Testing
@testable import WispadCore

/// ⌥, ⌘ ou ⌃ de droite, seule, pour dicter : la touche fn des claviers externes. Mêmes gestes que fn, et ses
/// combinaisons restent celles des apps (⌥ droite écrit « @ » ou « { », ⌘ droite copie).
struct RightModifierShortcutTests {
    private let shift = ModifierMask.shift
    private let shiftKey = 56, leftOptionKey = 58, letter = 0
    /// Bits du clavier, à droite puis à gauche, pour chaque touche.
    private let sides: [Int: (right: UInt64, left: UInt64)] = [61: (0x40, 0x20), 54: (0x10, 0x08), 62: (0x2000, 0x01)]
    private let keys = [LoneModifier.rightOption, .rightCommand, .rightControl]

    private func config(_ key: LoneModifier, capturing: Bool = false, paste: PasteShortcut? = nil) -> HotkeyConfig {
        HotkeyConfig(keyCode: key.keyCode, modifierFlags: key.mask, capturing: capturing, paste: paste)
    }

    private func down(_ key: LoneModifier, _ extra: UInt64 = 0, at time: Int) -> KeyEvent {
        KeyEvent(phase: .flags, keyCode: key.keyCode, flags: key.mask | (sides[key.keyCode]?.right ?? 0) | extra, time: time)
    }

    private func up(_ key: LoneModifier, _ extra: UInt64 = 0, at time: Int) -> KeyEvent {
        KeyEvent(phase: .flags, keyCode: key.keyCode, flags: extra, time: time)
    }

    private func press(_ keyCode: Int, _ key: LoneModifier, _ extra: UInt64 = 0, at time: Int) -> KeyEvent {
        KeyEvent(phase: .down, keyCode: keyCode, flags: key.mask | (sides[key.keyCode]?.right ?? 0) | extra, time: time)
    }

    @Test func holdingDictatesAndADoubleTapGoesHandsFree() {
        for key in keys {
            var keyboard = Keyboard(config(key))
            #expect(!keyboard.press(down(key, at: 1_000)).swallow, "l'app garde ses modificateurs")
            keyboard.advance(to: 1_200)
            #expect(!keyboard.release(up(key, at: 2_500)).swallow)
            #expect(keyboard.effects == [.startPushToTalk, .stopPushToTalk])
            keyboard.press(down(key, at: 4_000))
            keyboard.release(up(key, at: 4_060))
            keyboard.press(down(key, at: 4_200))
            keyboard.release(up(key, at: 4_260))
            #expect(keyboard.effects.suffix(1) == [.startToggle])
            keyboard.press(down(key, at: 6_000))
            keyboard.release(up(key, at: 6_080))
            #expect(keyboard.effects.suffix(2) == [.startToggle, .stopToggle])
            #expect(keyboard.logic.engine.isIdle)
        }
    }

    @Test func aSingleTapDoesNothing() {
        for key in keys {
            var keyboard = Keyboard(config(key))
            keyboard.press(down(key, at: 1_000))
            keyboard.release(up(key, at: 1_080))
            keyboard.advance(to: 5_000)
            #expect(keyboard.effects.isEmpty)
        }
    }

    @Test func aCombinationIsNeverADictation() {
        for key in keys {
            // Vite, deux fois de suite (« { » puis « } ») : ni maintien, ni double appui.
            var quick = Keyboard(config(key))
            for start in [1_000, 1_200] {
                quick.press(down(key, at: start))
                #expect(!quick.see(press(letter, key, at: start + 60)).swallow)
                quick.release(up(key, at: start + 130))
            }
            quick.advance(to: 5_000)
            #expect(quick.effects.isEmpty)
            // Lentement : le micro s'était ouvert, l'écoute est abandonnée.
            var slow = Keyboard(config(key))
            slow.press(down(key, at: 1_000))
            slow.advance(to: 1_500)
            slow.see(press(letter, key, at: 1_500))
            slow.release(up(key, at: 1_700))
            #expect(slow.effects == [.startPushToTalk, .abandon])
        }
    }

    /// Une touche de gauche avec sa jumelle de droite, dans un ordre ou dans l'autre : une combinaison des apps.
    @Test func theLeftTwinIsNeverTheShortcut() {
        let option = ModifierMask.option
        var left = Keyboard(config(.rightOption))
        left.press(KeyEvent(phase: .flags, keyCode: leftOptionKey, flags: option | 0x20, time: 1_000))
        left.advance(to: 2_000)
        #expect(left.effects.isEmpty)
        // ⌥ gauche tenue, ⌥ droite ajoutée.
        left.see(KeyEvent(phase: .flags, keyCode: 61, flags: option | 0x60, time: 2_100))
        left.advance(to: 3_000)
        #expect(left.effects.isEmpty)
        // ⌥ droite d'abord, ⌥ gauche ensuite.
        var right = Keyboard(config(.rightOption))
        right.press(down(.rightOption, at: 1_000))
        right.see(KeyEvent(phase: .flags, keyCode: leftOptionKey, flags: option | 0x60, time: 1_080))
        right.advance(to: 3_000)
        #expect(right.effects.isEmpty)
    }

    /// Frappes sans les bits du clavier (clavier virtuel, bureau à distance) : le code de la touche et le drapeau suffisent.
    @Test func aKeyboardWithoutSideBitsStillWorks() {
        var keyboard = Keyboard(HotkeyConfig(keyCode: 61, modifierFlags: 0))
        keyboard.press(KeyEvent(phase: .flags, keyCode: 61, flags: ModifierMask.option, time: 1_000))
        keyboard.advance(to: 1_200)
        keyboard.release(KeyEvent(phase: .flags, keyCode: 61, flags: 0, time: 2_000))
        #expect(keyboard.effects == [.startPushToTalk, .stopPushToTalk])
    }

    /// Mains libres : écrire « @ » avec ⌥ droite n'arrête pas la dictée ; un appui seul l'arrête, à son relâchement.
    @Test func handsFreeSurvivesCombinationsAndStopsOnACleanPress() {
        var keyboard = Keyboard(config(.rightOption))
        keyboard.press(down(.rightOption, at: 1_000))
        keyboard.release(up(.rightOption, at: 1_060))
        keyboard.press(down(.rightOption, at: 1_200))
        keyboard.release(up(.rightOption, at: 1_260))
        keyboard.config.capturing = true
        keyboard.press(down(.rightOption, at: 5_000))
        keyboard.see(press(letter, .rightOption, at: 5_100))
        keyboard.release(up(.rightOption, at: 5_200))
        // Avec ⇧ aussi (« [ » sur un clavier français).
        keyboard.press(down(.rightOption, at: 6_000))
        keyboard.see(KeyEvent(phase: .flags, keyCode: shiftKey, flags: ModifierMask.option | 0x40 | shift, time: 6_050))
        keyboard.see(press(letter, .rightOption, shift, at: 6_100))
        keyboard.see(KeyEvent(phase: .flags, keyCode: shiftKey, flags: ModifierMask.option | 0x40, time: 6_150))
        keyboard.release(up(.rightOption, at: 6_200))
        #expect(keyboard.effects == [.startToggle])
        keyboard.press(down(.rightOption, at: 8_000))
        #expect(keyboard.effects == [.startToggle])
        keyboard.release(up(.rightOption, at: 8_070))
        #expect(keyboard.effects == [.startToggle, .stopToggle])
    }

    @Test func shiftToSendWorksAsWithFn() {
        // Maintien : ⇧ arrête et envoie.
        var hold = Keyboard(config(.rightCommand, capturing: true))
        hold.press(down(.rightCommand, at: 1_000))
        hold.advance(to: 1_200)
        let stop = hold.see(KeyEvent(phase: .flags, keyCode: shiftKey, flags: ModifierMask.command | 0x10 | shift, time: 3_000))
        #expect(stop.effects == [.stopPushToTalk] && stop.sendAfterPaste)
        // Mains libres : ⇧ + touche, ⇧ levée la première ou la dernière.
        for shiftFirst in [true, false] {
            var keyboard = Keyboard(config(.rightCommand))
            keyboard.press(down(.rightCommand, at: 1_000))
            keyboard.release(up(.rightCommand, at: 1_060))
            keyboard.press(down(.rightCommand, at: 1_200))
            keyboard.release(up(.rightCommand, at: 1_260))
            keyboard.config.capturing = true
            keyboard.see(KeyEvent(phase: .flags, keyCode: shiftKey, flags: shift, time: 4_000))
            keyboard.press(down(.rightCommand, shift, at: 4_100))
            if shiftFirst {
                keyboard.see(KeyEvent(phase: .flags, keyCode: shiftKey, flags: ModifierMask.command | 0x10, time: 4_200))
            }
            let end = keyboard.release(up(.rightCommand, shiftFirst ? 0 : shift, at: 4_300))
            #expect(end.effects == [.stopToggle] && end.sendAfterPaste, "⇧ levée d'abord : \(shiftFirst)")
        }
        // Au repos, ⇧ + touche ne démarre rien.
        var rest = Keyboard(config(.rightCommand))
        rest.press(down(.rightCommand, shift, at: 1_000))
        rest.advance(to: 2_000)
        rest.release(up(.rightCommand, shift, at: 2_100))
        #expect(rest.effects.isEmpty)
    }

    /// Échap annule même quand la touche qui dicte est tenue ; ⌘⌥Échap et les autres restent aux apps.
    @Test func escapeCancelsWhileTheKeyIsHeld() {
        var keyboard = Keyboard(config(.rightOption, capturing: true))
        keyboard.press(down(.rightOption, at: 1_000))
        keyboard.advance(to: 1_200)
        #expect(!keyboard.see(press(HotkeyLogic.escapeKeyCode, .rightOption, ModifierMask.command, at: 1_900)).cancel)
        var held = Keyboard(config(.rightOption, capturing: true))
        held.press(down(.rightOption, at: 1_000))
        held.advance(to: 1_200)
        let escape = held.see(press(HotkeyLogic.escapeKeyCode, .rightOption, at: 2_000))
        #expect(escape.cancel && escape.swallow)
        #expect(held.effects == [.startPushToTalk])
        // Même règle pour ⌥ Espace tenue ; ⌥ Échap sans rien tenir reste à l'app.
        var custom = Keyboard(HotkeyConfig(keyCode: 49, modifierFlags: ModifierMask.option, capturing: true))
        #expect(!custom.see(KeyEvent(phase: .down, keyCode: HotkeyLogic.escapeKeyCode, flags: ModifierMask.option, time: 900)).cancel)
        custom.press(KeyEvent(phase: .down, keyCode: 49, flags: ModifierMask.option, time: 1_000))
        custom.advance(to: 1_200)
        #expect(custom.see(KeyEvent(phase: .down, keyCode: HotkeyLogic.escapeKeyCode, flags: ModifierMask.option, time: 2_000)).cancel)
    }

    /// ⌥V colle la dernière dictée : tapée avec ⌥ droite, elle ne démarre pas de maintien.
    @Test func thePasteShortcutTypedWithTheSameModifierIsACombination() {
        let paste = PasteShortcut(keyCode: PasteShortcut.vKeyCode, modifiers: ModifierMask.option)
        var keyboard = Keyboard(config(.rightOption, paste: paste))
        keyboard.press(down(.rightOption, at: 1_000))
        #expect(keyboard.see(press(PasteShortcut.vKeyCode, .rightOption, at: 1_080)).swallow)
        keyboard.advance(to: 2_000)
        keyboard.see(KeyEvent(phase: .up, keyCode: PasteShortcut.vKeyCode, flags: ModifierMask.option | 0x40, time: 2_010))
        keyboard.release(up(.rightOption, at: 2_100))
        keyboard.advance(to: 5_000)
        #expect(keyboard.pastes == 1)
        #expect(keyboard.effects.isEmpty)
    }

    /// ⌘ droite + clic ouvre un onglet ; un clic au milieu d'une dictée installée choisit seulement un champ.
    @Test func aClickSoonAfterThePressIsACombination() {
        var quick = Keyboard(config(.rightCommand))
        quick.press(down(.rightCommand, at: 1_000))
        quick.click(at: 1_100)
        quick.advance(to: 2_000)
        #expect(quick.effects.isEmpty)
        var slow = Keyboard(config(.rightCommand))
        slow.press(down(.rightCommand, at: 1_000))
        slow.advance(to: 1_600)
        slow.click(at: 1_600)
        #expect(slow.effects == [.startPushToTalk, .abandon])
        var dictating = Keyboard(config(.rightCommand))
        dictating.press(down(.rightCommand, at: 1_000))
        dictating.advance(to: 4_000)
        dictating.click(at: 4_000)
        dictating.release(up(.rightCommand, at: 5_000))
        #expect(dictating.effects == [.startPushToTalk, .stopPushToTalk])
        // fn n'est jamais concernée : cliquer dans un champ en commençant à dicter reste permis.
        var fn = Keyboard()
        fn.press(KeyEvent(phase: .flags, keyCode: ChordMatcher.functionKeyCode, flags: ModifierMask.function, time: 1_000))
        fn.click(at: 1_100)
        fn.advance(to: 1_300)
        #expect(fn.effects == [.startPushToTalk])
    }
}
