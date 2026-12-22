import CoreGraphics
import Testing
@testable import WispadApp
@testable import WispadCore

/// Raccourcis dessinés : une touche par touche à enfoncer, symbole et nom comme sur un clavier Mac, et chaque touche
/// à sa place sur le schéma du clavier de MacBook. Sur le fil principal, comme les noms de touches qu'ils dessinent.
@MainActor
struct ShortcutKeysTests {
    /// Noms fixes : les tests ne dépendent pas de la disposition du Mac qui les lance.
    private let names: @MainActor (Int) -> String = { [9: "V", 126: "↑", 49: "espace"][$0] ?? "?" }

    @Test func functionAloneIsOneKey() {
        let keys = ShortcutKeys.dictation(keyCode: ChordMatcher.functionKeyCode, modifiers: ModifierMask.function,
                                          name: names)
        #expect(keys == [ShortcutKeys.function])
        #expect(keys[0].name == "fn")
        #expect(keys[0].systemImage == "globe")
    }

    /// Un modificateur de droite seul : une touche, dont le nom dit le côté. ⌃ droite n'existe que sur un clavier
    /// externe : elle n'a pas de place sur le schéma du MacBook.
    @Test func aRightModifierAloneIsOneKeyNamedWithItsSide() {
        let codes = Set(MacKeyboardLayout.american.map(\.code))
        for (key, symbol) in [(LoneModifier.rightOption, "⌥"), (.rightCommand, "⌘"), (.rightControl, "⌃")] {
            let keys = ShortcutKeys.dictation(keyCode: key.keyCode, modifiers: key.mask, name: names)
            #expect(keys.map(\.keyCode) == [key.keyCode])
            #expect(keys.map(\.symbol) == [symbol])
            #expect(keys[0].name.hasSuffix("droite"))
            #expect(KeyLabels.describe(keyCode: key.keyCode, modifiers: key.mask) == "\(symbol) droite")
            #expect(codes.contains(key.keyCode) == (key != .rightControl))
        }
    }

    @Test func pasteDefaultIsControlOptionV() {
        let keys = ShortcutKeys.paste(.standard, name: names)
        #expect(keys.map(\.name) == ["control", "option", "V"])
        #expect(keys.map(\.symbol) == ["⌃", "⌥", nil])
        #expect(keys.map(\.keyCode) == [59, 58, 9])
        #expect(keys.map(\.isGlyph) == [false, false, true])
        #expect(ShortcutKeys.spoken(keys) == "control option V")
    }

    /// Ordre de macOS, fn d'abord ; fn que macOS ajoute à une flèche n'est pas une touche de plus.
    @Test func modifiersFollowMacOrder() {
        let all = ModifierMask.command | ModifierMask.shift | ModifierMask.option | ModifierMask.control
        let keys = ShortcutKeys.dictation(keyCode: 49, modifiers: all | ModifierMask.function, name: names)
        #expect(keys.map(\.name) == ["fn", "control", "option", "shift", "command", "espace"])
        let arrow = ShortcutKeys.dictation(keyCode: 126, modifiers: ModifierMask.control | ModifierMask.function,
                                           name: names)
        #expect(arrow.map(\.name) == ["control", "↑"])
    }

    /// ↺ (revenir à ⌃⌥V) n'apparaît que pour une autre combinaison, activée ou non.
    @Test func resetShowsOnlyForAnotherCombination() {
        let custom = PasteShortcut(keyCode: 35, modifiers: ModifierMask.control | ModifierMask.shift)
        var disabledStandard = PasteShortcut.standard
        disabledStandard.enabled = false
        var disabledCustom = custom
        disabledCustom.enabled = false
        #expect(!PasteShortcut.standard.canReset && !disabledStandard.canReset)
        #expect(custom.canReset && disabledCustom.canReset)
    }

    /// Toute touche qu'un raccourci peut montrer a sa place, sur un clavier américain comme sur un européen.
    @Test(arguments: [MacKeyboardLayout.american, MacKeyboardLayout.european])
    func everyShortcutKeyIsOnTheKeyboard(keys: [MacKeyboardLayout.Key]) {
        let codes = Set(keys.map(\.code))
        let modifiers = [ShortcutKeys.function, ShortcutKeys.control, ShortcutKeys.option, ShortcutKeys.shift,
                         ShortcutKeys.command].map(\.keyCode)
        for code in modifiers { #expect(codes.contains(code), "\(code)") }
        for code in KeyboardLayout.characterKeyCodes.subtracting([10]) { #expect(codes.contains(code), "\(code)") }
        for code in [36, 48, 49, 51, 53, 123, 124, 125, 126] { #expect(codes.contains(code), "\(code)") }
        // La touche de gauche des chiffres n'a pas le même code en Europe ; l'autre est alors à côté de Maj.
        #expect(codes.contains(10) == (keys == MacKeyboardLayout.european))
    }

    /// Chaque rangée remplit la largeur du clavier, sans touche qui en chevauche une autre.
    @Test(arguments: [MacKeyboardLayout.american, MacKeyboardLayout.european])
    func keysTileTheKeyboard(keys: [MacKeyboardLayout.Key]) {
        let rects = keys.flatMap(\.areas)
        for rect in rects {
            #expect(rect.minX >= 0 && rect.maxX <= MacKeyboardLayout.width + 0.001)
            #expect(rect.minY >= 0 && rect.maxY <= MacKeyboardLayout.height + 0.001)
        }
        for (index, rect) in rects.enumerated() {
            for other in rects[(index + 1)...] {
                let overlap = rect.intersection(other)
                #expect(overlap.isNull || overlap.width < 0.001 || overlap.height < 0.001, "\(rect) \(other)")
            }
        }
        let area = rects.reduce(0) { $0 + $1.width * $1.height }
        #expect(abs(area - MacKeyboardLayout.width * MacKeyboardLayout.height) < 0.001)
        let pressable = keys.map(\.code).filter { $0 >= 0 }
        #expect(Set(pressable).count == pressable.count)
    }

    /// « é » au-dessus du 2, « ù » à côté du M, mais « Ü » et « Ñ » en capitales.
    @Test func keysAreEngravedLikeAMac() {
        #expect(MacKeyboardLayout.engraving("É", code: 19) == "é" && MacKeyboardLayout.engraving("Ù", code: 39) == "ù")
        #expect(MacKeyboardLayout.engraving("A", code: 12) == "A" && MacKeyboardLayout.engraving("Ü", code: 33) == "Ü")
    }
}
