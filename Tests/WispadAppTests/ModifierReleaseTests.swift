import AppKit
import Testing
@testable import WispadApp
@testable import WispadCore

/// Touches tenues au moment de coller, simulées : ni vrai clavier, ni ⌘V envoyé.
@MainActor
struct ModifierReleaseTests {
    private let optionSpace = 49

    /// fn reprise pour la dictée suivante : le texte précédent part tout de suite. Avec un autre raccourci, fn tenue
    /// n'annonce aucune dictée et s'attend comme les autres.
    @Test func functionIsNeverAwaitedWhenItIsTheShortcut() async {
        for (keyCode, expected) in [(ChordMatcher.functionKeyCode, UInt64(0)), (optionSpace, ModifierMask.function)] {
            let held = await TextInserter.waitForModifierRelease(
                limit: 0.02, flags: { .maskSecondaryFn }, shortcut: { DictationShortcut(keyCode: keyCode) })
            #expect(held == expected)
        }
    }

    /// ⌥ Espace tenue par la dictée suivante, bien plus longtemps que le délai : le texte attend son tour, sans échec.
    @Test func theNextDictationHoldingItsShortcutHasNoDeadline() async {
        let started = Date()
        let next = { Date().timeIntervalSince(started) < 0.5 }
        let held = await TextInserter.waitForModifierRelease(
            limit: 0.1, flags: { next() ? .maskAlternate : [] },
            shortcut: { DictationShortcut(keyCode: optionSpace, isHeld: next()) })
        #expect(held == 0)
        #expect(!next())
    }

    /// La même touche tenue sans le raccourci garde son délai : l'utilisateur doit savoir pourquoi rien n'arrive.
    @Test func aKeyHeldForAnotherReasonIsReportedAfterTheLimit() async {
        let held = await TextInserter.waitForModifierRelease(
            limit: 0.02, flags: { [.maskAlternate, .maskShift] }, shortcut: { DictationShortcut(keyCode: optionSpace) })
        #expect(held == ModifierMask.option | ModifierMask.shift)
    }
}
