import Testing
@testable import WispadCore

/// Le raccourci de dictée quand macOS ne transmet pas les frappes des autres apps.
struct PlainShortcutTests {
    private func choice(_ keyCode: Int, _ flags: UInt64, voiceOver: Bool = false, system: [PasteShortcut] = []) -> PasteShortcut {
        PlainShortcut.choice(keyCode: keyCode, flags: flags, voiceOver: voiceOver, system: system)
    }

    @Test func aKeyMacOSCannotSignalIsReplaced() {
        // fn seule, un modificateur de droite seul, ou une combinaison avec fn : macOS ne les signale à personne.
        #expect(choice(ChordMatcher.functionKeyCode, ModifierMask.function) == .init(keyCode: 2, modifiers: ModifierMask.control | ModifierMask.option))
        #expect(choice(61, ModifierMask.option) == PlainShortcut.standard)
        #expect(choice(49, ModifierMask.function) == PlainShortcut.standard)
    }

    @Test func anOrdinaryShortcutStaysTheSame() {
        let own = choice(49, ModifierMask.command | ModifierMask.shift)
        #expect(own.keyCode == 49 && own.modifiers == ModifierMask.command | ModifierMask.shift)
        // F6 porte fn dans chaque frappe : ce n'est pas une touche de plus.
        #expect(choice(97, ModifierMask.function).keyCode == 97)
    }

    @Test func voiceOverAndMacOSKeepTheirOwnKeys() {
        #expect(choice(ChordMatcher.functionKeyCode, 0, voiceOver: true) == PlainShortcut.withVoiceOver)
        #expect(choice(ChordMatcher.functionKeyCode, 0, system: [PlainShortcut.standard]) == PlainShortcut.withVoiceOver)
        // Les deux prises : la première, que macOS refusera peut-être, plutôt que rien.
        #expect(choice(ChordMatcher.functionKeyCode, 0, system: [PlainShortcut.standard, PlainShortcut.withVoiceOver]) == PlainShortcut.standard)
    }

    @Test func modifiersCrossToCarbonAndBack() {
        for modifiers in [ModifierMask.command, ModifierMask.control | ModifierMask.option, ModifierMask.shift | ModifierMask.command, 0] {
            let shortcut = PasteShortcut(keyCode: 9, modifiers: modifiers)
            #expect(PasteShortcut.modifiers(carbon: shortcut.carbonModifiers) == modifiers)
        }
    }

    /// La doublure se comporte comme la touche choisie : tenue, elle dicte ; deux appuis, mains libres.
    @Test func theStandInMakesTheSameGestures() {
        var logic = HotkeyLogic()
        let config = HotkeyConfig()
        var effects = logic.standIn(pressed: true, at: 1_000, config: config).effects
        effects += logic.tick(at: 1_400, keyStillDown: true).effects
        #expect(effects.contains(.startPushToTalk))
        effects = logic.standIn(pressed: false, at: 3_000, config: config).effects
        #expect(effects.contains(.stopPushToTalk))

        var double = HotkeyLogic()
        var taps: [GestureEffect] = []
        for (pressed, time) in [(true, 1_000), (false, 1_080), (true, 1_200), (false, 1_280)] {
            taps += double.standIn(pressed: pressed, at: time, config: config).effects
        }
        #expect(taps.contains(.startToggle))
    }
}
