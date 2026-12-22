import Testing
@testable import WispadCore

/// Un texte dicté dans un terminal attend Entrée : rien ne s'exécute tout seul.
struct TerminalTextTests {
    @Test(arguments: [
        ("npm run build\n", "npm run build"),
        ("npm run build \r\n\n", "npm run build"),
        ("première ligne\nseconde ligne\n  ", "première ligne\nseconde ligne"),
        ("sans fin de ligne ", "sans fin de ligne "),
        ("une seule ligne", "une seule ligne"),
        ("\n", ""),
        ("", ""),
    ])
    func theLastLineEndGoesAway(text: String, pasted: String) {
        #expect(TerminalText.pasted(text) == pasted)
    }

    @Test func terminalsAreKnownByTheirAppOrTheirWebField() {
        #expect(TerminalText.isTerminal(bundleID: "com.apple.Terminal"))
        #expect(TerminalText.isTerminal(bundleID: "com.mitchellh.ghostty"))
        #expect(!TerminalText.isTerminal(bundleID: "com.google.Chrome"))
        #expect(!TerminalText.isTerminal(bundleID: nil))
        #expect(TerminalText.isTerminal(webClasses: ["xterm-helper-textarea"]))
        #expect(!TerminalText.isTerminal(webClasses: ["zone-fictive"]))
    }
}
