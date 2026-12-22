import ApplicationServices
import WispadCore

/// Ce qu'un élément dit de lui-même, demandé en une seule fois. Posées une à une, ces questions attendaient chacune que le
/// fil principal de l'app soit libre : une dizaine par lecture, dont deux en double.
struct ElementFacts {
    var role: String?
    var subrole: String?
    /// Curseur ou sélection ; nil si l'élément n'en annonce pas.
    var selection: NSRange?
    var characterCount: Int?
    /// Élément d'une page web (Chrome, Safari, apps Electron) : seuls ceux-là exposent leurs classes ou leur identifiant.
    var web = false
    /// Saisie d'un terminal dessiné par une page, comme celui de VS Code.
    var isWebTerminal = false
    /// Élément placé dans un éditeur.
    var hasEditableAncestor = false

    var isSecure: Bool { subrole == "AXSecureTextField" }

    private static let attributes = [
        kAXRoleAttribute, kAXSubroleAttribute, kAXSelectedTextRangeAttribute, kAXNumberOfCharactersAttribute,
        "AXDOMClassList", "AXDOMIdentifier", "AXEditableAncestor",
    ]

    init() {}

    /// Nil si l'app ne répond pas.
    init?(_ element: AXUIElement) {
        var values: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(element, Self.attributes as CFArray,
                                                     AXCopyMultipleAttributeOptions(rawValue: 0), &values) == .success,
              let answers = values as? [AnyObject], answers.count == Self.attributes.count else { return nil }
        self.init(answers)
    }

    /// Dans l'ordre d'`attributes`. À la place d'un attribut absent, macOS met une erreur ou rien.
    init(_ answers: [AnyObject]) {
        role = answers[0] as? String
        subrole = answers[1] as? String
        selection = ContextProbe.range(answers[2])
        characterCount = (answers[3] as? NSNumber)?.intValue
        web = Self.isPresent(answers[4]) || Self.isPresent(answers[5])
        isWebTerminal = TerminalText.isTerminal(webClasses: answers[4] as? [String] ?? [])
        hasEditableAncestor = Self.isPresent(answers[6])
    }

    private static func isPresent(_ answer: AnyObject) -> Bool {
        if answer is NSNull { return false }
        guard CFGetTypeID(answer) == AXValueGetTypeID() else { return true }
        return AXValueGetType(answer as! AXValue) != .axError
    }
}
