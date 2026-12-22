import AppKit
import ApplicationServices
import Testing
@testable import WispadApp

/// Réponse groupée d'un élément : ce que macOS met à la place d'un attribut absent ne doit jamais passer pour une valeur.
struct ElementFactsTests {
    private func value<Value>(_ type: AXValueType, _ value: Value) throws -> AnyObject {
        try withUnsafePointer(to: value) { try #require(AXValueCreate(type, $0)) }
    }

    @Test func aWebFieldGivesItsNatureAndItsCursor() throws {
        let facts = ElementFacts([
            "AXTextArea" as NSString, NSNull(), try value(.cfRange, CFRange(location: 4, length: 2)), 12 as NSNumber,
            ["zone-fictive"] as NSArray, NSNull(), NSNull(),
        ])
        #expect(facts.role == "AXTextArea" && facts.subrole == nil && !facts.isSecure)
        #expect(facts.selection == NSRange(location: 4, length: 2))
        #expect(facts.characterCount == 12)
        #expect(facts.web && !facts.hasEditableAncestor)
    }

    @Test func aMissingAttributeIsNotAnAnswer() throws {
        let missing = try value(.axError, AXError.attributeUnsupported)
        let facts = ElementFacts(["AXButton" as NSString] + Array(repeating: missing, count: 6))
        #expect(facts.role == "AXButton" && facts.subrole == nil)
        #expect(facts.selection == nil && facts.characterCount == nil)
        #expect(!facts.web && !facts.hasEditableAncestor)
    }

    /// Terminal intégré de VS Code et de ses dérivés : la page donne une classe au champ qui reçoit les touches.
    @Test func aWebTerminalIsRecognisedByItsClass() {
        let nothing = Array(repeating: NSNull() as AnyObject, count: 3)
        let terminal = ElementFacts(["AXTextArea" as NSString] + nothing + [["xterm-helper-textarea"] as NSArray, NSNull(), NSNull()])
        #expect(terminal.isWebTerminal)
        let field = ElementFacts(["AXTextArea" as NSString] + nothing + [["zone-fictive"] as NSArray, NSNull(), NSNull()])
        #expect(!field.isWebTerminal)
    }

    @Test func aPasswordFieldIsRecognised() {
        let facts = ElementFacts(["AXTextField" as NSString, "AXSecureTextField" as NSString] + Array(repeating: NSNull(), count: 5))
        #expect(facts.isSecure)
    }

    /// Sélection démesurée ou hors du texte, annoncée par une app en défaut : elle s'arrête au texte, et Wispad continue.
    @Test func anAbsurdSelectionStopsAtTheText() throws {
        let huge = try #require(InsertionField.surroundings(of: NSRange(location: 2, length: .max), in: "Bonjour"))
        #expect(huge == ("Bo", ""))
        let ordinary = try #require(InsertionField.surroundings(of: NSRange(location: 3, length: 1), in: "Bonjour"))
        #expect(ordinary == ("Bon", "our"))
        #expect(InsertionField.surroundings(of: NSRange(location: 9, length: 0), in: "Bonjour") == nil)
    }

    /// macOS redonne le numéro d'une app fermée à une autre : la nouvelle ouvre son accessibilité comme les autres.
    @Test func aClosedAppIsForgotten() {
        let center = NotificationCenter()
        let apps = OpenedApps(closings: center)
        let app = NSRunningApplication.current
        #expect(apps.isNew(app.processIdentifier))
        #expect(!apps.isNew(app.processIdentifier))
        center.post(name: NSWorkspace.didTerminateApplicationNotification, object: nil,
                    userInfo: [NSWorkspace.applicationUserInfoKey: app])
        #expect(apps.isNew(app.processIdentifier))
    }
}
