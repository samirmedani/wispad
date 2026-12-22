import AppKit
import ApplicationServices
import WispadCore

enum InsertionConfirmationProbe: Equatable, Sendable {
    case unchanged
    case changed
    case secure
}

/// État éphémère du champ. Son contenu ne quitte jamais la mémoire de l'insertion.
struct InsertionField: @unchecked Sendable {
    var element: AXUIElement?
    /// macOS refuse à Wispad cette app, et pas les autres.
    var refused = false
    var isSecure = false
    var value: String?
    var before: String?
    /// Début du texte juste après le curseur (ou la sélection) : la phrase continue-t-elle ?
    var after: String?
    var role: String?
    var subrole: String?
    var hasTextCursor = false
    /// Page web (ou lien, bouton, liste avec un curseur) qui se déclare modifiable : son curseur est celui d'un champ.
    var editable = false
    /// Élément d'une page web (Chrome, apps Electron), lu pour tout rôle hors texte : son curseur ne prouve rien, chaque
    /// élément de la page en annonce un.
    var web = false
    /// Saisie d'un terminal dessiné par une page.
    var isWebTerminal = false
    var selection: NSRange?
    var characterCount: Int?

    static func read(pid: pid_t) -> InsertionField {
        guard let element = ContextProbe.focusedElement(pid: pid) else {
            return InsertionField(refused: ContextProbe.refusesAccessibility(pid: pid))
        }
        let facts = ElementFacts(element) ?? ElementFacts()
        guard !facts.isSecure else { return InsertionField(element: element, isSecure: true) }
        var field = InsertionField(element, facts: facts)
        field.value = ContextProbe.valueForCheck(element, count: facts.characterCount)
        if field.characterCount == nil { field.characterCount = field.value.map { ($0 as NSString).length } }
        guard let selection = facts.selection else { return field }
        if let value = field.value, let around = surroundings(of: selection, in: value) {
            (field.before, field.after) = around
        } else {
            field.before = ContextProbe.textBeforeCursor(element, at: selection.location, length: 32, fieldValue: field.value)
        }
        return field
    }

    /// Quelques caractères de part et d'autre de la sélection ; nil si elle commence hors du texte. Une longueur démesurée,
    /// annoncée par une app en défaut, s'arrête à la fin du texte.
    static func surroundings(of selection: NSRange, in value: String) -> (before: String, after: String)? {
        let text = value as NSString
        guard selection.location <= text.length else { return nil }
        let start = max(0, selection.location - 32)
        let end = selection.location + min(max(0, selection.length), text.length - selection.location)
        return (text.substring(with: NSRange(location: start, length: selection.location - start)),
                text.substring(with: NSRange(location: end, length: min(16, text.length - end))))
    }

    static func probeConfirmation(
        pid: pid_t,
        previousElement: AXUIElement,
        previousCharacterCount: Int,
        previousSelection: NSRange?
    ) -> InsertionConfirmationProbe {
        guard let element = ContextProbe.focusedElement(pid: pid), let facts = ElementFacts(element) else { return .changed }
        guard !facts.isSecure else { return .secure }
        guard CFEqual(element, previousElement), facts.selection == previousSelection,
              facts.characterCount == previousCharacterCount else { return .changed }
        return .unchanged
    }

    @MainActor static func probeConfirmation(
        pid: pid_t,
        previousElement: AXUIElement,
        previousCharacterCount: Int,
        previousSelection: NSRange?,
        within seconds: Double,
        prober: @escaping @Sendable (pid_t, AXUIElement, Int, NSRange?) -> InsertionConfirmationProbe = {
            InsertionField.probeConfirmation(pid: $0, previousElement: $1, previousCharacterCount: $2, previousSelection: $3)
        }
    ) async -> InsertionConfirmationProbe {
        let box = UncheckedSendable(previousElement)
        let task = Task.detached(priority: .userInitiated) {
            await BlockingQueue.run(label: "wispad.insertion") {
                prober(pid, box.value, previousCharacterCount, previousSelection)
            }
        }
        return await DictationCoordinator.value(of: task, within: seconds) ?? .changed
    }

    func kind(bundleID: String?) -> FocusedFieldKind {
        if isSecure { return .text }
        return FocusedField.kind(role: role, subrole: subrole, hasTextCursor: hasTextCursor, editable: editable,
                                 web: web, bundleID: bundleID)
    }

    /// Conversation, message ou panneau d'une page web : lisible, mais pas un champ.
    var isWebContainer: Bool {
        !isSecure && FocusedField.isWebContainer(role: role, subrole: subrole, hasTextCursor: hasTextCursor,
                                                 editable: editable, web: web)
    }

    /// Page web hors de tout champ (la page, un lien, une conversation…) : ⌘V peut encore y être pris par la page.
    var isWebPageFocus: Bool {
        !isSecure && FocusedField.isWebPageFocus(role: role, subrole: subrole, editable: editable, web: web)
    }

    /// Un nouveau nœud AX n'est accepté que s'il contient l'édition attendue, typographie normalisée.
    /// Un autre champ déjà rempli avec une ancienne dictée ne suffit pas à confirmer.
    func confirmsReplacement(in after: InsertionField, inserted: String) -> Bool {
        guard InsertionCheck.matchesReplacement(before: value, selection: selection, after: after.value, inserted: inserted) else { return false }
        if value != after.value { return true }
        // Remplacer une sélection par le même texte est un succès si le curseur s'est bien déplacé à sa fin.
        guard let selection, selection.length > 0 else { return false }
        return after.selection == NSRange(location: selection.location + (inserted as NSString).length, length: 0)
    }

    func sameElement(as other: InsertionField) -> Bool {
        guard let element, let other = other.element else { return false }
        return CFEqual(element, other)
    }

    /// Le même élément, ou aucun des deux fois.
    func sameFocus(as other: InsertionField) -> Bool {
        sameElement(as: other) || (element == nil && other.element == nil)
    }

    /// Champ actif de l'app, `seconds` au plus ; un champ vide sans réponse à temps. Chaque lecture a sa file, jamais un
    /// fil de Swift concurrency : relancée pendant qu'une précédente attend encore une app lente, elle ne l'attend pas.
    /// `reader` : la lecture, remplacée dans les tests.
    @MainActor static func read(pid: pid_t, within seconds: Double,
                                reader: @escaping @Sendable (pid_t) -> InsertionField = { InsertionField.read(pid: $0) })
        async -> InsertionField {
        let task = Task.detached(priority: .userInitiated) {
            await BlockingQueue.run(label: "wispad.insertion") { reader(pid) }
        }
        return await DictationCoordinator.value(of: task, within: seconds) ?? InsertionField()
    }
}

extension InsertionField {
    /// Nature de l'élément, sans son texte. Le curseur d'un élément qui n'a pas un rôle de texte demande une preuve de plus.
    init(_ element: AXUIElement, facts: ElementFacts) {
        let checks = FocusedField.needsEditableCheck(role: facts.role, hasTextCursor: facts.selection != nil)
        self.init(
            element: element, role: facts.role, subrole: facts.subrole, hasTextCursor: facts.selection != nil,
            editable: checks && (facts.hasEditableAncestor || ContextProbe.hasSettableValue(element)),
            web: facts.web && FocusedField.needsWebCheck(role: facts.role), isWebTerminal: facts.isWebTerminal,
            selection: facts.selection, characterCount: facts.characterCount
        )
    }
}
