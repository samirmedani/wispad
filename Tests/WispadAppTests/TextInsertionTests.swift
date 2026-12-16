import AppKit
import Testing
@testable import WispadApp
@testable import WispadCore

@MainActor
private final class InsertionFixture {
    let board = NSPasteboard(name: .init("wispad-insertion-" + UUID().uuidString))
    let context = DictationContext()
    var field = InsertionField(element: AXUIElementCreateApplication(42_424), value: "Avant ", before: "Avant ",
                               role: "AXTextArea", hasTextCursor: true, selection: NSRange(location: 6, length: 0))
    var pid: pid_t? = 42_424
    var keys = 0
    var reads = 0
    var sent = 0
    var deliver = true
    var modifiers = true
    var hold = 0.0
    var events: [String] = []
    /// Écriture de secours (champ qui ignore ⌘V) : jamais la vraie accessibilité ni le vrai clavier.
    var editable = true
    var axWorks = false
    var typingWorks = false
    var axWrites: [String] = []
    var typed: [String] = []
    var keystrokeCount = 0
    var system: InsertionSystem {
        var s = InsertionSystem()
        s.trusted = { true }
        s.frontmostPID = { self.pid }
        s.bundleID = { _ in "com.google.Chrome" }
        s.appName = { _ in "Navigateur fictif" }
        s.secureInput = { false }
        s.modifiersStillHeld = { self.modifiers ? 0 : ModifierMask.shift }
        s.read = { _ in self.reads += 1; return self.field }
        s.postPaste = { _ in
            self.keys += 1
            self.events.append("paste")
            if self.deliver { self.field.value = "Avant " + (self.board.string(forType: .string) ?? "") }
            return true
        }
        s.locate = { _ in self.events.append("locate"); return CGRect(x: 100, y: 40, width: 600, height: 80) }
        s.deleteBackward = { _ in self.events.append("delete"); return true }
        s.editable = { _ in self.editable }
        s.replaceSelection = { _, text in
            self.axWrites.append(text)
            guard self.axWorks else { return true }
            self.field.value = (self.field.value ?? "") + text
            return true
        }
        s.typeText = { text in
            self.typed.append(text)
            if self.typingWorks { self.field.value = (self.field.value ?? "") + text }
            return true
        }
        s.keystrokes = { self.keystrokeCount }
        // Jamais la vraie fenêtre, la vraie souris ni la vraie mémoire des champs.
        s.findProbableInput = { _ in nil }
        s.focusProbableInput = { _, _, _ in false }
        s.click = { _ in nil }
        s.latestClick = { nil }
        s.pointer = { nil }
        s.remember = { _, _, _ in }
        s.pasteboard = board
        s.confirmationLimit = 0.09
        s.lateConfirmationLimit = 0.3
        s.clipboardHold = hold
        return s
    }
    init() {
        context.pid = pid
        board.setString("Copie conservée", forType: .string)
    }
    func insert(_ text: String = "Bonjour.", system custom: InsertionSystem? = nil) async -> InsertionStatus {
        await TextInserter.insert(text, context: context, didSendPaste: { self.sent += 1 }, system: custom ?? system)
    }
    func dispose() { board.releaseGlobally() }
}

@MainActor
@Suite(.serialized, .inputZoneExclusive)
struct TextInsertionTests {
    private func target(_ node: AXUIElement, native: Bool = false, empty: Bool = true) -> ProbableInput.Target {
        ProbableInput.Target(app: node, window: node, element: node, focus: nil, length: 0, caretMovable: true,
                             native: native, empty: empty, strict: false)
    }

    /// Curseur hors d'un champ : le champ probable reçoit le focus, comme après un clic, puis le collage habituel part et
    /// se vérifie dans ce champ.
    @Test func aProbableFieldGetsTheFocusThenTheUsualPaste() async throws {
        let f = InsertionFixture(); defer { f.dispose() }
        let window = AXUIElementCreateApplication(51_515)
        let composer = try #require(f.field.element)
        let textArea = f.field
        f.field = InsertionField(element: window, role: "AXWindow")
        f.context.probableInputKeys = KeyboardTap.typingKeys
        var requests: [ProbableInput.Request] = []
        var focused = 0
        var system = f.system
        system.findProbableInput = { request in
            requests.append(request)
            return self.target(composer)
        }
        system.focusProbableInput = { _, pid, _ in
            #expect(pid == 42_424)
            focused += 1
            f.field = textArea
            return true
        }
        #expect(await f.insert(system: system) == .inserted)
        #expect(focused == 1 && f.keys == 1 && f.sent == 1)
        #expect(f.field.value == "Avant Bonjour.")
        #expect(f.context.usedProbableInput)
        #expect(requests.count == 1 && requests.first?.strict == false)
        #expect(requests.first.map { $0.focus.map { CFEqual($0, window) } == true } == true)
        #expect(f.board.string(forType: .string) == "Copie conservée")
    }

    /// Focus illisible (Codex, apps Electron) : la recherche demande une preuve forte, et le collage part ensuite.
    @Test func anUnreadableFocusSearchesStrictly() async throws {
        let f = InsertionFixture(); defer { f.dispose() }
        let node = try #require(f.field.element)
        f.field = InsertionField()
        f.context.probableInputKeys = KeyboardTap.typingKeys
        var strict: Bool?
        var system = f.system
        system.bundleID = { _ in ContextProbe.codexBundleID }
        system.findProbableInput = { request in
            strict = request.strict
            #expect(request.focus == nil)
            return self.target(node)
        }
        system.focusProbableInput = { _, _, _ in true }
        #expect(await f.insert(system: system).delivered)
        #expect(strict == true && f.keys == 1)
        #expect(f.context.usedProbableInput)
    }

    /// Conversation d'une page web (T3 Code, 16 décembre 2026) : elle a le focus et annonce un curseur, sans être
    /// modifiable.
    private func conversation(value: String? = "") -> InsertionField {
        InsertionField(element: AXUIElementCreateApplication(61_616), value: value, role: "AXGroup", hasTextCursor: true,
                       web: true, selection: NSRange(location: 0, length: 0))
    }

    /// Conversation cliquée : la zone de message est cherchée, avec une preuve forte, et reçoit le texte.
    @Test func aConversationWithACursorSendsTheTextToTheMessageField() async throws {
        let f = InsertionFixture(); defer { f.dispose() }
        let composer = try #require(f.field.element)
        let textArea = f.field
        f.field = conversation()
        f.context.probableInputKeys = KeyboardTap.typingKeys
        var requests: [ProbableInput.Request] = []
        var system = f.system
        system.findProbableInput = { request in requests.append(request); return self.target(composer) }
        system.focusProbableInput = { _, _, _ in f.field = textArea; return true }
        #expect(await f.insert(system: system) == .inserted)
        #expect(requests.count == 1 && requests.first?.strict == true && requests.first?.outsideField == true)
        #expect(f.keys == 1 && f.field.value == "Avant Bonjour.")
        #expect(f.context.usedProbableInput && !f.context.pasteIgnored)
    }

    /// Aucun champ sûr, ou recherche coupée : ⌘V part comme avant, la page peut le rediriger vers sa zone de message.
    /// Même si la dictée avait commencé dans cette zone.
    @Test(arguments: [true, false])
    func aConversationWithoutASureFieldStillGetsThePaste(searches: Bool) async {
        let f = InsertionFixture(); defer { f.dispose() }
        f.context.element = f.field.element
        f.context.startedInTextField = true
        f.field = conversation()
        f.context.probableInputKeys = searches ? KeyboardTap.typingKeys : nil
        var system = f.system
        var pasted: String?
        system.postPaste = { _ in f.keys += 1; pasted = f.board.string(forType: .string); return true }
        #expect(await f.insert(system: system) != .noTarget)
        #expect(f.keys == 1 && pasted == "Bonjour.")
        // L'app a lu le texte : jamais de second essai ni de carte qui le recollerait.
        #expect(!f.context.leftTextField && !f.context.pasteIgnored)
    }

    /// ⌘V jamais lu : l'élément actif n'était pas un champ. Le texte va une seule fois dans le champ probable, avec le
    /// même niveau de preuve qu'un curseur hors de tout champ.
    @Test(arguments: [true, false])
    func anIgnoredPasteGoesOnceToTheProbableField(web: Bool) async throws {
        let f = InsertionFixture(); defer { f.dispose() }
        let composer = try #require(f.field.element)
        let textArea = f.field
        f.field = conversation()
        f.field.web = web
        f.editable = false
        f.context.probableInputKeys = KeyboardTap.typingKeys
        var strict: [Bool] = []
        var system = f.system
        system.findProbableInput = { request in
            strict.append(request.strict)
            return request.strict ? nil : self.target(composer)
        }
        system.focusProbableInput = { _, _, _ in f.field = textArea; return true }
        system.postPaste = { _ in
            f.keys += 1
            if f.field.role == "AXTextArea" { f.field.value = "Avant " + (f.board.string(forType: .string) ?? "") }
            return true
        }
        #expect(await f.insert(system: system) == .inserted)
        // Élément web : cherché avant ⌘V avec une preuve forte, puis après. Élément natif : seulement après.
        #expect(strict == (web ? [true, false] : [false]))
        #expect(f.keys == 2 && f.sent == 1 && f.field.value == "Avant Bonjour.")
        #expect(f.axWrites.isEmpty && f.typed.isEmpty && !f.context.pasteIgnored)
        #expect(f.board.string(forType: .string) == "Copie conservée")
    }

    /// Rien de sûr non plus au second essai : un seul ⌘V, et la carte sait que rien n'a pu s'écrire.
    @Test(arguments: ["", nil] as [String?])
    func anIgnoredPasteWithoutAnyFieldIsNotSentAgain(value: String?) async {
        let f = InsertionFixture(); defer { f.dispose() }
        f.field = conversation(value: value)
        f.deliver = false
        f.context.probableInputKeys = KeyboardTap.typingKeys
        var searches = 0
        var system = f.system
        system.findProbableInput = { _ in searches += 1; return nil }
        #expect(await f.insert(system: system) == .failed)
        #expect(f.keys == 1 && f.sent == 1 && searches == 2)
        #expect(f.context.pasteIgnored && !f.context.usedProbableInput)
    }

    /// Une touche, un clic ou un changement d'app depuis ⌘V : l'utilisateur a repris la main, aucun second essai.
    @Test(arguments: ["touche", "app", "recherche coupée"])
    func noSecondTryOnceTheUserMovedOn(change: String) async throws {
        let f = InsertionFixture(); defer { f.dispose() }
        let composer = try #require(f.field.element)
        f.field = conversation()
        f.context.probableInputKeys = change == "recherche coupée" ? nil : KeyboardTap.typingKeys
        var searches = 0
        var system = f.system
        system.findProbableInput = { _ in searches += 1; return searches == 1 ? nil : self.target(composer) }
        system.focusProbableInput = { _, _, _ in Issue.record("Focus déplacé sous l'utilisateur"); return false }
        system.postPaste = { _ in
            f.keys += 1
            if change == "touche" { f.keystrokeCount += 1 }
            if change == "app" { f.pid = 51_515 }
            return true
        }
        #expect(await f.insert(system: system) == (change == "app" ? .pasteSent : .failed))
        #expect(f.keys == 1)
    }

    /// Carte « Texte prêt » qui attend : cliquer dans la conversation ne suffit pas, il faut un champ.
    @Test func aConversationDoesNotEndTheWaitForAField() async {
        let f = InsertionFixture(); defer { f.dispose() }
        f.field = conversation()
        #expect(await !TextInserter.frontmostFocusTakesText(system: f.system))
        f.field.editable = true
        #expect(await TextInserter.frontmostFocusTakesText(system: f.system))
    }

    /// Champ natif vide qui refuse le focus : sa valeur s'écrit directement, sans touche ni presse-papiers.
    @Test func aNativeFieldThatRefusesTheFocusGetsItsValueDirectly() async throws {
        let f = InsertionFixture(); defer { f.dispose() }
        let node = try #require(f.field.element)
        f.field = InsertionField(element: node, role: "AXWindow")
        f.context.probableInputKeys = KeyboardTap.typingKeys
        var system = f.system
        system.findProbableInput = { _ in self.target(node, native: true) }
        system.focusProbableInput = { _, _, _ in false }
        system.fillProbableInput = { _, text, _, _ in
            #expect(text == "Bonjour.")
            return .inserted
        }
        #expect(await f.insert(system: system) == .inserted)
        #expect(f.context.usedProbableInput)
        #expect(f.keys == 0 && f.sent == 1)
        #expect(f.board.string(forType: .string) == "Copie conservée")
    }

    /// Réglage coupé, champ déjà actif, frappe depuis l'arrêt ou sélection réécrite : aucune recherche.
    @Test func noSearchWhenDisabledFocusedTypingOrRewriting() async throws {
        let f = InsertionFixture(); defer { f.dispose() }
        var system = f.system
        system.findProbableInput = { _ in
            Issue.record("Recherche inattendue d'un champ")
            return nil
        }
        f.context.probableInputKeys = KeyboardTap.typingKeys
        #expect(await f.insert(system: system) == .inserted)
        f.field = InsertionField(element: f.field.element, role: "AXWindow")
        f.context.probableInputKeys = nil
        #expect(await f.insert(system: system) == .noTarget)
        f.context.probableInputKeys = KeyboardTap.typingKeys &- 1
        #expect(await f.insert(system: system) == .noTarget)
        f.context.probableInputKeys = KeyboardTap.typingKeys
        f.context.rewritesSelection = true
        #expect(await f.insert(system: system) == .noTarget)
        #expect(f.keys == 1)
    }

    @Test func noFieldIsFocusedIfTheAppChangesDuringTheSearch() async throws {
        let f = InsertionFixture(); defer { f.dispose() }
        let node = try #require(f.field.element)
        f.field = InsertionField(element: node, role: "AXWindow")
        f.context.probableInputKeys = KeyboardTap.typingKeys
        var system = f.system
        system.findProbableInput = { _ in
            f.pid = 51_515
            return self.target(node)
        }
        system.focusProbableInput = { _, _, _ in
            Issue.record("Focus placé dans une app qui n'est plus au premier plan")
            return false
        }
        #expect(await f.insert(system: system) == .noTarget)
        #expect(f.keys == 0 && f.sent == 0)
    }

    /// Commencée dans un champ, curseur parti sur la page : le champ du début est proposé à la recherche, et le texte
    /// y revient au lieu de rester « prêt à copier ».
    @Test func leavingTheFieldOffersTheStartFieldToTheSearch() async throws {
        let f = InsertionFixture(); defer { f.dispose() }
        let start = try #require(f.field.element)
        let textArea = f.field
        f.context.element = start
        f.context.startedInTextField = true
        f.context.probableInputKeys = KeyboardTap.typingKeys
        f.field = InsertionField(element: AXUIElementCreateApplication(61_616), role: "AXWebArea")
        var system = f.system
        system.findProbableInput = { request in
            #expect(request.start.map { CFEqual($0, start) } == true)
            return self.target(start)
        }
        system.focusProbableInput = { _, _, _ in f.field = textArea; return true }
        #expect(await f.insert(system: system) == .inserted)
        #expect(!f.context.leftTextField && f.keys == 1)
    }

    /// Un champ où la dictée est confirmée compte pour les prochaines fois, seulement si la recherche est active.
    @Test func aConfirmedFieldIsRememberedOnlyWhenTheSearchIsOn() async throws {
        let f = InsertionFixture(); defer { f.dispose() }
        var remembered: [pid_t] = []
        var system = f.system
        system.remember = { pid, bundle, element in
            #expect(bundle == "com.google.Chrome" && element != nil)
            remembered.append(pid)
        }
        #expect(await f.insert(system: system) == .inserted)
        #expect(remembered.isEmpty)
        f.field.value = "Avant "
        f.context.probableInputKeys = KeyboardTap.typingKeys
        #expect(await f.insert(system: system) == .inserted)
        #expect(remembered == [42_424])
    }

    /// Carte « Texte prêt » qui attend : un clic récent sur un champ qui n'annonce pas son focus y place le curseur.
    @Test func aClickOnAFieldThatHidesItsFocusPlacesTheCursorThere() async throws {
        let f = InsertionFixture(); defer { f.dispose() }
        let node = try #require(f.field.element)
        let textArea = f.field
        f.field = InsertionField(element: node, role: "AXGroup")
        var system = f.system
        var requests: [ProbableInput.Request] = []
        system.findProbableInput = { request in requests.append(request); return self.target(node) }
        system.focusProbableInput = { _, _, _ in true }
        #expect(await !TextInserter.focusInputAtLatestClick(system: system))
        #expect(requests.isEmpty)
        let point = CGPoint(x: 300, y: 500)
        // Un clic trop ancien ne compte pas.
        system.latestClick = { .init(point: point, at: KeyboardTap.now() - 5_000, serial: 1) }
        #expect(await !TextInserter.focusInputAtLatestClick(system: system))
        system.latestClick = { .init(point: point, at: KeyboardTap.now(), serial: 2) }
        #expect(await TextInserter.focusInputAtLatestClick(system: system))
        #expect(requests.count == 1 && requests.first?.clickOnly == true && requests.first?.click == point)
        // Champ déjà actif : rien à chercher.
        f.field = textArea
        #expect(await TextInserter.focusInputAtLatestClick(system: system))
        #expect(requests.count == 1)
    }

    /// Arrêt au milieu d'une phrase, puis reprise : la correction prolonge la dictée précédente, son point s'efface.
    @Test func aDictationThatGoesOnFromThePreviousPasteErasesItsPeriodFirst() async {
        let f = InsertionFixture(); defer { f.dispose() }
        #expect(await f.insert("Je voulais te dire que.") == .inserted)
        f.field.before = "Avant Je voulais te dire que."
        f.events.removeAll()
        #expect(await f.insert("demain on se voit.") == .inserted)
        #expect(f.events.first == "delete")
        #expect(f.field.value == "Avant  demain on se voit.")
    }

    /// Au milieu d'une phrase, un premier mot courant passe en minuscule ; aucune touche Effacer n'est envoyée.
    @Test func aDictationInsideASentenceStartsLowercase() async {
        let f = InsertionFixture(); defer { f.dispose() }
        f.field.before = "Avant je pense que"
        #expect(await f.insert("Demain c'est mieux.") == .inserted)
        #expect(f.field.value == "Avant  demain c'est mieux.")
        #expect(!f.events.contains("delete"))
    }

    @Test func aConfirmedPasteRestoresTheClipboardAtOnce() async {
        let f = InsertionFixture(); defer { f.dispose() }
        #expect(await f.insert() == .inserted)
        #expect(f.field.value == "Avant Bonjour.")
        #expect(f.keys == 1 && f.sent == 1)
        #expect(f.board.string(forType: .string) == "Copie conservée")
    }

    /// Dictée démarrée sur le bureau, puis curseur placé dans une autre app : c'est là qu'elle doit arriver.
    @Test func startingWithoutAFieldFollowsTheNewDestination() async {
        let f = InsertionFixture(); defer { f.dispose() }
        f.context.appName = "Bureau fictif"
        f.context.bundleID = "com.example.fictif.bureau"
        f.pid = 42_425
        var readPIDs: [pid_t] = []
        var system = f.system
        system.read = { pid in readPIDs.append(pid); return f.field }
        #expect(await f.insert(system: system) == .inserted)
        #expect(f.keys == 1 && f.sent == 1)
        #expect(readPIDs == [42_425, 42_425])
        #expect(f.context.pid == 42_425)
        #expect(f.context.bundleID == "com.google.Chrome")
        #expect(f.context.appName == "Navigateur fictif")
        #expect(f.board.string(forType: .string) == "Copie conservée")
    }

    @Test func startingOnAPageThenChoosingAFieldInTheSameAppPastes() async {
        let f = InsertionFixture(); defer { f.dispose() }
        f.context.apply(FieldSnapshot(element: AXUIElementCreateApplication(51_515)))
        #expect(await f.insert() == .inserted)
        #expect(f.keys == 1 && f.reads == 2)
        #expect(!f.context.leftTextField)
    }

    @Test func anUnreadableEditorCanAlsoBeChosenAfterTheStart() async {
        let f = InsertionFixture(); defer { f.dispose() }
        f.pid = 42_425
        f.field = InsertionField(); f.deliver = false
        #expect(await f.insert() == .pasteSent)
        #expect(f.keys == 1 && f.sent == 1)
        #expect(f.context.pid == 42_425)
    }

    @Test func cancellingWhileReadingTheNewDestinationNeverPastes() async {
        let f = InsertionFixture(); defer { f.dispose() }
        f.pid = 42_425
        var allowed = true
        var system = f.system
        system.read = { _ in allowed = false; return f.field }
        #expect(await TextInserter.insert("Bonjour.", context: f.context, shouldProceed: { allowed }, system: system) == .cancelled)
        #expect(f.keys == 0)
        #expect(f.board.string(forType: .string) == "Copie conservée")
    }

    /// La nouvelle destination subit les mêmes contrôles ; aucune touche vers un mot de passe ou une liste.
    @Test(arguments: [true, false])
    func aNewDestinationStillRequiresASafeField(secure: Bool) async {
        let f = InsertionFixture(); defer { f.dispose() }
        f.pid = 42_425
        f.field = secure
            ? InsertionField(element: AXUIElementCreateApplication(61_616), isSecure: true)
            : InsertionField(element: AXUIElementCreateApplication(61_616), role: "AXList")
        #expect(await f.insert() == (secure ? .refusedSecure : .noTarget))
        #expect(f.keys == 0 && f.sent == 0)
        #expect(f.board.string(forType: .string) == "Copie conservée")
    }

    @Test func aRewrittenSelectionKeepsItsOriginalAppEvenWithoutAReadableTextRole() async {
        let f = InsertionFixture(); defer { f.dispose() }
        f.context.selectedText = "Une phrase fictive à reformuler."
        f.context.rewritesSelection = true
        f.pid = 42_425
        #expect(await f.insert() == .noTarget)
        #expect(f.keys == 0 && f.reads == 0)
    }

    /// Une simple sélection au départ (texte surligné sur une page) ne lie plus la dictée à son app.
    @Test func aPlainSelectionStillFollowsTheUser() async {
        let f = InsertionFixture(); defer { f.dispose() }
        f.context.selectedText = "Un passage fictif surligné."
        f.pid = 42_425
        #expect(await f.insert() == .inserted)
        #expect(f.context.pid == 42_425 && f.keys == 1)
    }

    /// Choisir la destination ne permet pas de la suivre indéfiniment pendant une lecture AX lente.
    @Test func changingAppsDuringTheDestinationReadNeverPastes() async {
        let f = InsertionFixture(); defer { f.dispose() }
        f.pid = 42_425
        var system = f.system
        system.read = { _ in f.reads += 1; f.pid = 42_426; return f.field }
        #expect(await f.insert(system: system) == .noTarget)
        #expect(f.reads == 1 && f.keys == 0)
        #expect(f.board.string(forType: .string) == "Copie conservée")
    }

    /// Régression du 13 octobre 2026 : texte absent d'un champ lisible. C'est un échec à signaler, sans second envoi.
    @Test func aReadableFieldLeftUnchangedIsARealFailure() async {
        let f = InsertionFixture(); defer { f.dispose() }
        f.deliver = false
        #expect(await f.insert() == .failed)
        #expect(f.keys == 1)
        // Les deux écritures de secours ont été tentées, une fois chacune, sans effet : rien ne repart tout seul.
        #expect(f.axWrites == ["Bonjour."] && f.typed == ["Bonjour."])
        #expect(!f.context.pasteIgnored)
    }

    /// Champ de Chrome qui ignore ⌘V (5 novembre 2026, page NodeBot) : le texte s'écrit par l'accessibilité, une seule
    /// fois, sans second ⌘V ni frappe.
    @Test func aFieldThatIgnoresThePasteGetsTheTextThroughAccessibility() async {
        let f = InsertionFixture(); defer { f.dispose() }
        f.deliver = false
        f.axWorks = true
        #expect(await f.insert() == .inserted)
        #expect(f.keys == 1 && f.axWrites == ["Bonjour."] && f.typed.isEmpty)
        #expect(f.field.value == "Avant Bonjour.")
    }

    /// L'accessibilité ne change rien : le texte est tapé, une fois.
    @Test func aFieldThatRefusesAccessibilityGetsTheTextTyped() async {
        let f = InsertionFixture(); defer { f.dispose() }
        f.deliver = false
        f.typingWorks = true
        #expect(await f.insert() == .inserted)
        #expect(f.keys == 1 && f.axWrites.count == 1 && f.typed == ["Bonjour."])
        #expect(f.field.value == "Avant Bonjour.")
    }

    /// Antigravity, 22 novembre 2026 : l'app lit la dictée, mais son champ ne la montre à l'accessibilité qu'après la
    /// seconde de confirmation. Le texte est confirmé sans carte ni seconde écriture.
    @Test func aPasteReadButShownLateIsConfirmedWithoutABackupWrite() async {
        let f = InsertionFixture(); defer { f.dispose() }
        f.axWorks = true
        f.typingWorks = true
        var system = f.system
        system.lateConfirmationLimit = 0.8
        var sentAt: Date?
        system.postPaste = { _ in
            f.keys += 1
            _ = f.board.string(forType: .string)
            sentAt = Date()
            return true
        }
        system.read = { _ in
            if let sentAt, Date().timeIntervalSince(sentAt) > 0.25 { f.field.value = "Avant Bonjour." }
            return f.field
        }
        #expect(await f.insert(system: system) == .inserted)
        #expect(f.keys == 1 && f.axWrites.isEmpty && f.typed.isEmpty)
        #expect(f.field.value == "Avant Bonjour.")
    }

    /// Le collage arrive juste avant l'écriture de secours : rien n'est écrit en double, et aucune carte.
    @Test func aPasteArrivingJustBeforeTheBackupWriteIsNotWrittenTwice() async {
        let f = InsertionFixture(); defer { f.dispose() }
        f.deliver = false
        f.axWorks = true
        f.typingWorks = true
        var system = f.system
        system.editable = { _ in
            f.field.value = "Avant Bonjour."
            return true
        }
        #expect(await f.insert(system: system) == .inserted)
        #expect(f.axWrites.isEmpty && f.typed.isEmpty)
        #expect(f.field.value == "Avant Bonjour.")
    }

    /// Le champ bouge sans que la dictée s'y reconnaisse : collage envoyé si l'app a lu le presse-papiers, échec sinon.
    /// Rien n'est écrit en plus dans les deux cas.
    @Test func aFieldChangedOtherwiseIsNotAFailureOnceThePasteWasRead() async {
        let f = InsertionFixture(); defer { f.dispose() }
        f.deliver = false
        f.axWorks = true
        f.typingWorks = true
        var system = f.system
        system.editable = { _ in
            f.field.value = "Avant B"
            return true
        }
        #expect(await f.insert(system: system) == .failed)
        #expect(f.axWrites.isEmpty && f.typed.isEmpty)

        f.field.value = "Avant "
        system.postPaste = { _ in
            f.keys += 1
            _ = f.board.string(forType: .string)
            return true
        }
        #expect(await f.insert(system: system) == .pasteSent)
        #expect(f.axWrites.isEmpty && f.typed.isEmpty)
    }

    /// Champ qui ne se déclare pas modifiable, ou focus parti dans une autre app : aucune écriture de secours.
    @Test func noBackupWriteWithoutAnEditableFieldStillInFront() async {
        let f = InsertionFixture(); defer { f.dispose() }
        f.deliver = false
        f.axWorks = true
        f.typingWorks = true
        f.editable = false
        #expect(await f.insert() == .failed)
        #expect(f.axWrites.isEmpty && f.typed.isEmpty)
        #expect(f.context.pasteIgnored)

        f.editable = true
        var system = f.system
        var reads = 0
        // Après ⌘V, l'utilisateur passe dans une autre app : rien n'est écrit nulle part, ni signalé en échec.
        system.frontmostPID = { reads > 1 ? 7_777 : 42_424 }
        system.read = { _ in reads += 1; return f.field }
        #expect(await f.insert(system: system) == .pasteSent)
        #expect(f.axWrites.isEmpty && f.typed.isEmpty)
    }

    /// L'app a lu le presse-papiers puis l'utilisateur appuie sur Entrée (champ vidé aussitôt) : pas de faux échec.
    @Test func aKeystrokeAfterTheAppReadThePasteDoesNotReportAFailure() async {
        let f = InsertionFixture(); defer { f.dispose() }
        f.field.value = ""
        f.field.before = ""
        f.field.selection = NSRange(location: 0, length: 0)
        f.deliver = false
        f.axWorks = true
        f.typingWorks = true
        var system = f.system
        system.postPaste = { _ in
            f.keys += 1
            _ = f.board.string(forType: .string)
            f.keystrokeCount += 1
            return true
        }
        #expect(await f.insert(system: system) == .pasteSent)
        #expect(f.axWrites.isEmpty && f.typed.isEmpty)
    }

    /// Éditeur riche dont `AXValue` reste vide : confirmation via le texte avant le curseur, ou sans faux échec si
    /// le presse-papiers a été lu et que le curseur a avancé.
    @Test func aRichEditorWithStaleValueConfirmsThroughBeforeCursorOrMovedSelection() async {
        let f = InsertionFixture(); defer { f.dispose() }
        f.field.value = ""
        f.field.before = ""
        f.field.selection = NSRange(location: 0, length: 0)
        f.deliver = false
        f.axWorks = true
        f.typingWorks = true
        var system = f.system
        system.postPaste = { _ in
            f.keys += 1
            let pasted = f.board.string(forType: .string) ?? ""
            f.field.before = pasted
            f.field.selection = NSRange(location: pasted.count, length: 0)
            return true
        }
        #expect(await f.insert(system: system) == .inserted)
        #expect(f.axWrites.isEmpty && f.typed.isEmpty)

        // Même `AXValue` vide et `before` indisponible, mais presse-papiers lu et curseur déplacé : pas d'échec ni doublon.
        f.field.value = ""
        f.field.before = nil
        f.field.selection = NSRange(location: 0, length: 0)
        system.postPaste = { _ in
            f.keys += 1
            let pasted = f.board.string(forType: .string) ?? ""
            f.field.selection = NSRange(location: pasted.count, length: 0)
            return true
        }
        #expect(await f.insert(system: system) == .pasteSent)
        #expect(f.axWrites.isEmpty && f.typed.isEmpty)
    }

    @Test func typedTextKeepsCharactersWholeAndNewlinesApart() {
        #expect(TextInserter.typingChunks("Bonjour") == ["Bonjour"])
        #expect(TextInserter.typingChunks("Ligne une\nLigne deux") == ["Ligne une", "\n", "Ligne deux"])
        let long = String(repeating: "é", count: 20) + "👍🏽"
        let chunks = TextInserter.typingChunks(long)
        #expect(chunks.joined() == long)
        #expect(chunks.allSatisfy { $0.utf16.count <= 16 })
    }

    /// Codex et les apps Electron n'exposent pas leur champ : le collage est envoyé, sans alerte à chaque dictée.
    @Test func anUnreadableFieldIsSentWithoutAlert() async {
        let f = InsertionFixture(); defer { f.dispose() }
        f.field = InsertionField(); f.deliver = false
        #expect(await f.insert() == .pasteSent)
        #expect(f.keys == 1)
    }

    /// Curseur sorti du champ pendant la dictée, dans une app native : elle avait commencé dans un champ de texte, le
    /// focus est maintenant sur un groupe lisible, sans texte. Aucun ⌘V dans le vide : le texte reste prêt, et la bulle
    /// dit pourquoi.
    @Test func leavingTheFieldDuringTheDictationKeepsTheTextReady() async {
        let f = InsertionFixture(); defer { f.dispose() }
        f.context.element = AXUIElementCreateApplication(51_515)
        f.context.startedInTextField = true
        f.field = InsertionField(element: AXUIElementCreateApplication(61_616), role: "AXGroup")
        #expect(await f.insert() == .noTarget)
        #expect(f.keys == 0 && f.sent == 0)
        #expect(f.context.leftTextField)
        #expect(f.board.string(forType: .string) == "Copie conservée")
        #expect(DictationCoordinator.readyReason(for: .noTarget, leftTextField: f.context.leftTextField) == "Le curseur a quitté le champ")
        InputZoneTracker.reset()
    }

    /// Sans preuve que le curseur a quitté un vrai champ, le collage part comme avant : focus illisible (Electron),
    /// dictée commencée hors d'un champ de texte, ou même élément qu'au début.
    @Test func noProofOfLeavingTheFieldStillPastes() async {
        let f = InsertionFixture(); defer { f.dispose() }
        f.deliver = false
        f.context.startedInTextField = true
        f.field = InsertionField()
        #expect(await f.insert() == .pasteSent)

        f.context.startedInTextField = false
        f.field = InsertionField(element: AXUIElementCreateApplication(61_616), role: "AXGroup")
        #expect(await f.insert() == .pasteSent)

        let page = AXUIElementCreateApplication(61_616)
        f.context.startedInTextField = true
        f.context.element = page
        f.field = InsertionField(element: page, role: "AXGroup")
        #expect(await f.insert() == .pasteSent)
        #expect(f.keys == 3)
        #expect(!f.context.leftTextField)
    }

    /// Page Chrome hors de tout champ (16 décembre 2026, T3 Code et Chrome) : elle annonce un curseur sans être
    /// modifiable. ⌘V y part quand même, la page peut l'envoyer vers sa zone de message. Jamais lu : rien ne s'est écrit,
    /// la carte attend un clic dans un champ. Une page qui se déclare modifiable reçoit le texte comme un champ.
    @Test func aWebPageWithOnlyACursorStillGetsThePaste() async {
        let f = InsertionFixture(); defer { f.dispose() }
        f.field = InsertionField(element: AXUIElementCreateApplication(61_616), role: "AXWebArea", hasTextCursor: true,
                                 selection: NSRange(location: 0, length: 0))
        f.deliver = false
        #expect(await f.insert() == .failed)
        #expect(f.keys == 1 && f.sent == 1)
        #expect(f.context.pasteIgnored && !f.context.leftTextField)
        #expect(f.axWrites.isEmpty && f.typed.isEmpty)
        #expect(f.board.string(forType: .string) == "Copie conservée")
        #expect(DictationCoordinator.readyReason(for: .failed, waitsForField: true) == "Clique dans un champ : le texte s'y écrira")

        f.field.editable = true
        #expect(await f.insert() == .pasteSent)
        #expect(f.keys == 2)
    }

    /// La page lit le presse-papiers : elle a pris le collage (zone de message de l'app), aucune carte ni second essai.
    @Test(arguments: ["AXWebArea", "AXLink", "AXButton"])
    func aWebPageThatReadsThePasteKeepsIt(role: String) async {
        let f = InsertionFixture(); defer { f.dispose() }
        f.field = InsertionField(element: AXUIElementCreateApplication(61_616), role: role, hasTextCursor: role != "AXButton",
                                 web: role != "AXWebArea", selection: role == "AXButton" ? nil : NSRange(location: 0, length: 0))
        var pasted: String?
        var system = f.system
        system.postPaste = { _ in f.keys += 1; pasted = f.board.string(forType: .string); return true }
        #expect(await f.insert(system: system) == .pasteSent)
        #expect(f.keys == 1 && pasted == "Bonjour.")
        #expect(!f.context.pasteIgnored)
    }

    /// Commencée dans la zone de message, finie avec le focus sur la page : ⌘V part vers la page au lieu de rester
    /// « Le curseur a quitté le champ ». Un lien ou une liste d'une app native ne reçoit toujours rien.
    @Test func leavingTheFieldForTheWebPageStillPastes() async {
        let f = InsertionFixture(); defer { f.dispose() }
        f.context.element = AXUIElementCreateApplication(51_515)
        f.context.startedInTextField = true
        f.field = InsertionField(element: AXUIElementCreateApplication(61_616), role: "AXWebArea")
        f.deliver = false
        #expect(await f.insert() == .failed)
        #expect(f.keys == 1 && !f.context.leftTextField && f.context.pasteIgnored)

        f.field = InsertionField(element: AXUIElementCreateApplication(61_616), role: "AXLink", hasTextCursor: true,
                                 selection: NSRange(location: 0, length: 0))
        #expect(await f.insert() == .noTarget)
        #expect(f.keys == 1)
    }

    /// Le champ probable reste cherché d'abord depuis la page ; sans lui, ⌘V part, puis un second essai a lieu s'il est
    /// ignoré. Une recherche sautée est journalisée avec sa raison.
    @Test func aWebPageSearchesFirstThenPastes() async throws {
        let f = InsertionFixture(); defer { f.dispose() }
        // Une app à part : le collage confirmé ici ne doit pas servir de dictée précédente aux autres tests.
        f.pid = 42_431
        f.context.pid = 42_431
        let composer = try #require(f.field.element)
        let textArea = f.field
        f.field = InsertionField(element: AXUIElementCreateApplication(61_616), role: "AXWebArea", hasTextCursor: true,
                                 selection: NSRange(location: 0, length: 0))
        f.context.probableInputKeys = KeyboardTap.typingKeys
        var searches = 0
        var system = f.system
        system.findProbableInput = { _ in searches += 1; return searches == 1 ? nil : self.target(composer) }
        system.focusProbableInput = { _, _, _ in f.field = textArea; return true }
        system.postPaste = { _ in
            f.keys += 1
            if f.field.role == "AXTextArea" { f.field.value = "Avant " + (f.board.string(forType: .string) ?? "") }
            return true
        }
        #expect(await f.insert(system: system) == .inserted)
        #expect(searches == 2 && f.keys == 2 && f.field.value == "Avant Bonjour.")
        #expect(f.context.usedProbableInput && !f.context.pasteIgnored)
        #expect(TextInserter.searchSkipReason(context: f.context, pid: 42_431, system: system) == nil)
        f.context.probableInputKeys = KeyboardTap.typingKeys &- 1
        #expect(TextInserter.searchSkipReason(context: f.context, pid: 42_431, system: system) == "frappe depuis l'arrêt")
        f.context.probableInputKeys = nil
        #expect(TextInserter.searchSkipReason(context: f.context, pid: 42_431, system: system) == "recherche coupée")
    }

    /// Carte « Texte prêt » qui attend un champ : la page seule ne déclenche rien, un vrai champ si.
    @Test func onlyARealFieldEndsTheWaitForAField() async {
        var field = InsertionField(element: AXUIElementCreateApplication(61_616), role: "AXWebArea", hasTextCursor: true,
                                   selection: NSRange(location: 0, length: 0))
        var system = InsertionSystem()
        system.trusted = { true }
        system.frontmostPID = { 61_616 }
        system.bundleID = { _ in "com.google.Chrome" }
        system.read = { _ in field }
        #expect(await !TextInserter.frontmostFocusTakesText(system: system))
        field = InsertionField(element: AXUIElementCreateApplication(61_616), role: "AXTextArea", hasTextCursor: true,
                               selection: NSRange(location: 0, length: 0))
        #expect(await TextInserter.frontmostFocusTakesText(system: system))
    }

    /// Une app occupée lit le presse-papiers tard : sans confirmation, la dictée y reste le temps prévu.
    @Test func aSlowAppStillFindsTheDictationOnTheClipboard() async throws {
        let f = InsertionFixture(); defer { f.dispose() }
        f.field = InsertionField(); f.deliver = false; f.hold = 0.25
        #expect(await f.insert() == .pasteSent)
        #expect(f.board.string(forType: .string) == "Bonjour.")
        try await Task.sleep(nanoseconds: 350_000_000)
        #expect(f.board.string(forType: .string) == "Copie conservée")
    }

    /// L'app a lu la dictée : le presse-papiers revient aussitôt, sans attendre le délai prévu pour une app lente.
    /// Un ⌘V fait juste après colle à nouveau ce que l'utilisateur avait copié (lien recollé en dictée le 31 octobre).
    @Test func theClipboardComesBackAsSoonAsTheAppReadTheDictation() async throws {
        let f = InsertionFixture(); defer { f.dispose() }
        f.field = InsertionField(); f.deliver = false; f.hold = 5
        var pasted: String?
        var system = f.system
        system.postPaste = { _ in pasted = f.board.string(forType: .string); return true }
        let started = Date()
        #expect(await f.insert(system: system) == .pasteSent)
        #expect(pasted == "Bonjour.")
        try await Task.sleep(nanoseconds: 400_000_000)
        #expect(f.board.string(forType: .string) == "Copie conservée")
        #expect(Date().timeIntervalSince(started) < 2)
    }

    /// Lecture d'avance (service système, presse-papiers universel) : ce n'est pas le collage, le délai prévu reste.
    @Test func aReadBeforeThePasteDoesNotGiveTheClipboardBackEarly() async throws {
        let board = NSPasteboard(name: .init("wispad-insertion-" + UUID().uuidString))
        defer { board.releaseGlobally() }
        board.setString("https://exemple.fr/lien", forType: .string)
        let transaction = try #require(PasteboardTransaction(text: "Dictée.", pasteboard: board))
        // Marquée temporaire : les gestionnaires de presse-papiers ne la gardent pas dans leur historique.
        #expect(board.types?.contains(PasteboardTransaction.transientType) == true)
        #expect(board.string(forType: .string) == "Dictée.")
        transaction.expectPaste()
        #expect(await transaction.waitForPasteRead(within: 0.05) == false)
        #expect(!transaction.wasDefinitelyUnread)
        transaction.restoreIfUnchanged()
        #expect(board.string(forType: .string) == "https://exemple.fr/lien")
        // Sans lecture d'avance, la lecture qui suit ⌘V est bien celle du collage.
        let next = try #require(PasteboardTransaction(text: "Dictée.", pasteboard: board))
        next.expectPaste()
        #expect(board.string(forType: .string) == "Dictée.")
        #expect(await next.waitForPasteRead(within: 1))
        next.restoreIfUnchanged()
        #expect(board.string(forType: .string) == "https://exemple.fr/lien")
    }

    @Test func theNextInsertionWaitsForTheClipboardToBeGivenBack() async {
        let f = InsertionFixture(); defer { f.dispose() }
        f.field = InsertionField(); f.deliver = false; f.hold = 0.2
        var seen: [String?] = []
        var system = f.system
        system.postPaste = { _ in seen.append(f.board.string(forType: .string)); return true }
        #expect(await f.insert("Premier.", system: system) == .pasteSent)
        #expect(await f.insert("Second.", system: system) == .pasteSent)
        #expect(seen == ["Premier.", "Second."])
    }

    @Test func heldModifiersDoNotTurnTheRecoveryShortcutIntoAnotherCommand() async {
        let f = InsertionFixture(); defer { f.dispose() }
        f.modifiers = false
        #expect(await f.insert() == .failed)
        #expect(f.keys == 0 && f.sent == 0)
        // La bulle dira quelle touche était tenue, et sa carte évitera le champ, repéré même sans ⌘V.
        #expect(f.context.heldModifiers == ModifierMask.shift)
        #expect(f.events == ["locate"])
        #expect(InputZoneTracker.zone(frontmost: f.pid) == CGRect(x: 100, y: 40, width: 600, height: 80))
        #expect(f.board.string(forType: .string) == "Copie conservée")
        InputZoneTracker.reset()
    }

    @Test func theReadyCardNamesTheHeldKeys() {
        #expect(DictationCoordinator.readyMessage(for: .failed, heldModifiers: ModifierMask.shift)
                == "Touche ⇧ maintenue : le texte est prêt")
        #expect(DictationCoordinator.readyMessage(for: .failed, heldModifiers: ModifierMask.command | ModifierMask.shift)
                == "Touches ⇧⌘ maintenues : le texte est prêt")
        #expect(DictationCoordinator.readyMessage(for: .failed, heldModifiers: ModifierMask.function)
                == "Touche fn maintenue : le texte est prêt")
        #expect(DictationCoordinator.readyMessage(for: .failed, heldModifiers: ModifierMask.option | ModifierMask.function)
                == "Touches ⌥ fn maintenues : le texte est prêt")
        #expect(DictationCoordinator.readyMessage(for: .failed) == "Le texte n'est pas arrivé dans le champ")
        // La carte a déjà le titre « Texte prêt à copier » : sa ligne ne le répète pas.
        #expect(DictationCoordinator.readyReason(for: .failed, heldModifiers: ModifierMask.shift) == "Touche ⇧ maintenue")
        #expect(DictationCoordinator.readyReason(for: .noTarget) == "Pas de champ où écrire")
        #expect(DictationCoordinator.readyReason(for: .pending, accessibilityRefused: true) == "Accessibilité non autorisée")
    }

    @Test func failureToSendIsStillAnActualFailure() async {
        let f = InsertionFixture(); defer { f.dispose() }
        var system = f.system
        system.postPaste = { _ in false }
        #expect(await f.insert(system: system) == .failed)
        #expect(f.sent == 0)
        #expect(f.board.string(forType: .string) == "Copie conservée")
    }

    /// Accessibilité retirée dans Réglages Système : ni ⌘V ni lecture du champ, le presse-papiers reste tel quel, et
    /// la cause est notée pour que la bulle la dise.
    @Test func withoutAccessibilityNothingIsSentAndTheCauseIsKept() async {
        let f = InsertionFixture(); defer { f.dispose() }
        var system = f.system
        system.trusted = { false }
        #expect(await f.insert(system: system) == .failed)
        #expect(f.keys == 0 && f.reads == 0 && f.sent == 0)
        #expect(f.context.accessibilityRefused)
        #expect(f.board.string(forType: .string) == "Copie conservée")
        // Rendue : le collage repart normalement.
        let context = DictationContext()
        context.pid = f.pid
        #expect(await TextInserter.insert("Bonjour.", context: context, system: f.system) == .inserted)
        #expect(!context.accessibilityRefused)
        #expect(f.keys == 1)
    }

    /// Commencée dans un champ, puis un clic dans un champ d'une autre app : le texte suit l'utilisateur, même s'il a
    /// tapé pendant l'écoute (banc du 6 novembre 2026 ; trois dictées restées « prêtes à copier » le 17 novembre 2026).
    @Test func aDictationStartedInAFieldFollowsTheUserToAnotherApp() async {
        let f = InsertionFixture(); defer { f.dispose() }
        f.context.startedInTextField = true
        f.pid = 42_425
        #expect(await f.insert() == .inserted)
        #expect(f.context.pid == 42_425)
        #expect(f.keys == 1)
    }

    /// La saisie sécurisée tenue par une autre app (Chrome et un champ de mot de passe) ne bloque pas le collage ici.
    @Test func secureInputHeldByAnotherAppDoesNotBlockThePaste() async {
        let f = InsertionFixture(); defer { f.dispose() }
        var system = f.system
        system.secureInput = { true }
        system.secureInputHolder = { 69_232 }
        #expect(await f.insert(system: system) == .inserted)
        #expect(f.keys == 1)
    }

    /// Tenue par l'app visée ou par une app que macOS ne nomme pas, la saisie sécurisée ne suffit pas à refuser : Codex,
    /// champ illisible, la tenait le 6 novembre 2026 (234 mots perdus). Seul un champ lu comme un mot de passe refuse.
    @Test(arguments: [nil, 42_424] as [pid_t?])
    func secureInputAloneNeverRefusesThePaste(holder: pid_t?) async {
        let f = InsertionFixture(); defer { f.dispose() }
        var system = f.system
        system.secureInput = { true }
        system.secureInputHolder = { holder }
        #expect(await f.insert(system: system) == .inserted)
        #expect(f.keys == 1)
    }

    @Test func secureInputHeldByTheTargetStillPastesInAnUnreadableField() async {
        let f = InsertionFixture(); defer { f.dispose() }
        var system = f.system
        system.secureInput = { true }
        system.secureInputHolder = { 42_424 }
        f.field = InsertionField(); f.deliver = false
        #expect(await f.insert(system: system) == .pasteSent)
        #expect(f.keys == 1)
    }

    /// Un mot de passe au début de la dictée, puis un champ illisible : dans le doute, rien n'est collé. Un champ lu, non
    /// sécurisé, prouve que le curseur a quitté le mot de passe : le texte y va.
    @Test func aPasswordAtTheStartOnlyRefusesWhenNothingSaysOtherwise() async {
        let f = InsertionFixture(); defer { f.dispose() }
        f.context.isSecure = true
        #expect(await f.insert() == .inserted)
        f.field = InsertionField()
        #expect(await f.insert() == .refusedSecure)
        #expect(f.keys == 1)
    }

    @Test func aFocusChangeWhileReadingDoesNotStealTheForeground() async {
        let f = InsertionFixture(); defer { f.dispose() }
        var system = f.system
        system.read = { _ in f.pid = 42_425; return f.field }
        #expect(await f.insert(system: system) == .noTarget)
        #expect(f.keys == 0)
    }

    @Test func aWebComponentRecreatedAfterInputIsReadAgain() async {
        let f = InsertionFixture(); defer { f.dispose() }
        var system = f.system
        system.postPaste = { _ in
            f.field.element = AXUIElementCreateApplication(42_426)
            f.field.value = "Avant " + (f.board.string(forType: .string) ?? "")
            return true
        }
        #expect(await f.insert(system: system) == .inserted)
    }

    @Test func movingToAnotherFieldContainingTheSamePhraseDoesNotConfirmThePaste() async {
        let f = InsertionFixture(); defer { f.dispose() }
        var system = f.system
        system.postPaste = { _ in
            f.field.element = AXUIElementCreateApplication(42_426)
            f.field.value = "Ancien brouillon Bonjour."
            return true
        }
        // Ni confirmé, ni échec prouvé : le champ observé n'est plus celui du collage.
        #expect(await f.insert(system: system) == .pasteSent)
    }

    @Test func replacingASelectionWithTheSameBeginningIsConfirmed() async {
        let f = InsertionFixture(); defer { f.dispose() }
        let prefix = "Une phrase suffisamment longue pour garder le même début et "
        f.field.value = prefix + "lundi."
        f.field.before = ""
        f.field.selection = NSRange(location: 0, length: (f.field.value! as NSString).length)
        var system = f.system
        system.postPaste = { _ in f.field.value = f.board.string(forType: .string); return true }
        #expect(await f.insert(prefix + "mardi.", system: system) == .inserted)
    }

    @Test func aRecreatedRichEditorMayNormalizePunctuationAndSpacing() async {
        let f = InsertionFixture(); defer { f.dispose() }
        var system = f.system
        system.postPaste = { _ in
            f.field.element = AXUIElementCreateApplication(42_426)
            f.field.value = "Avant J’ai\u{00A0}fini."
            return true
        }
        #expect(await f.insert("J'ai fini.", system: system) == .inserted)
    }

    @Test(arguments: [true, false])
    func replacingIdenticalSelectedTextNeedsTheSelectionToCollapse(delivered: Bool) async {
        let f = InsertionFixture(); defer { f.dispose() }
        f.field.value = "Bonjour."; f.field.before = ""
        f.field.selection = NSRange(location: 0, length: 8)
        var system = f.system
        system.postPaste = { _ in
            if delivered { f.field.selection = NSRange(location: 8, length: 0) }
            return true
        }
        #expect(await f.insert(system: system) == (delivered ? .inserted : .failed))
    }

    @Test func punctuationOnlyInsertionIsConfirmedAtTheCursor() async {
        let f = InsertionFixture(); defer { f.dispose() }
        #expect(await f.insert("!") == .inserted)
    }

    @Test func anUnreadableBaselineDoesNotTurnAReadbackIntoAFailure() async {
        let f = InsertionFixture(); defer { f.dispose() }
        f.field.value = nil
        var system = f.system
        system.postPaste = { _ in f.field.value = "Valeur partielle"; return true }
        #expect(await f.insert(system: system) == .pasteSent)
    }

    /// La place du champ est lue après l'envoi : le texte ne l'attend pas, la bulle s'en sert pour ses messages.
    @Test func theInputZoneIsReadAfterThePaste() async throws {
        InputZoneTracker.reset()
        let f = InsertionFixture(); defer { f.dispose() }
        #expect(await f.insert() == .inserted)
        try await Task.sleep(nanoseconds: 50_000_000)
        #expect(f.events.first == "paste")
        #expect(f.events.contains("locate"))
        #expect(InputZoneTracker.zone(frontmost: 42_424) == CGRect(x: 100, y: 40, width: 600, height: 80))
        #expect(InputZoneTracker.zone(frontmost: 42_425) == nil)
        InputZoneTracker.reset()
    }

    @Test func concurrentEntryPointsCannotOverwriteEachOthersClipboard() async throws {
        let f = InsertionFixture(); defer { f.dispose() }
        let entered = AsyncResult<Void>(), release = AsyncResult<Void>()
        var system = f.system
        system.postPaste = { _ in
            f.keys += 1
            let expected = f.board.string(forType: .string)
            entered.resolve(.success(()))
            if f.keys == 1 { try? await release.value() }
            #expect(f.board.string(forType: .string) == expected)
            f.field.value = "Avant " + (expected ?? "")
            return true
        }
        let first = Task { await TextInserter.insert("Premier.", context: f.context, system: system) }
        try await entered.value()
        let second = Task { await TextInserter.insert("Second.", context: f.context, system: system) }
        try await Task.sleep(nanoseconds: 30_000_000)
        #expect(f.keys == 1)
        release.resolve(.success(()))
        #expect(await first.value == .inserted)
        #expect(await second.value == .inserted)
        #expect(f.keys == 2)
        #expect(f.board.string(forType: .string) == "Copie conservée")
    }

    /// ⌘V comme au clavier : ⌘ enfoncée, V, puis ⌘ relâchée ; marqués pour l'écoute du clavier de Wispad.
    @Test func pasteEventsPressCommandAroundV() throws {
        let events = try #require(TextInserter.pasteEvents())
        let v = Int64(KeyboardLayout.keyCode(for: "v") ?? 9)
        // ⌘ part comme sur un vrai clavier : changement de modificateur, puis V avec ⌘, puis ⌘ relâchée.
        #expect(events.map(\.type) == [.flagsChanged, .keyDown, .keyUp, .flagsChanged])
        #expect(events.map { $0.getIntegerValueField(.keyboardEventKeycode) } == [0x37, v, v, 0x37])
        #expect(events.prefix(3).allSatisfy { $0.flags == .maskCommand })
        #expect(events.last?.flags.contains(.maskCommand) == false)
        for event in events {
            #expect(event.getIntegerValueField(.eventSourceUserData) == KeyboardTap.syntheticMarker)
        }
    }

    /// Wispad au premier plan : sa fenêtre n'est jamais lue par l'accessibilité, surtout pas hors du fil principal,
    /// où ces lectures se font dans son propre processus et font recalculer SwiftUI (plantage du 13 octobre 2026).
    @Test func ownWindowIsNeverReadByAccessibility() async {
        let own = ProcessInfo.processInfo.processIdentifier
        let nothingRead = await Task.detached {
            ContextProbe.focusedElement(pid: own) == nil
                && ContextProbe.inputLocation(pid: own).zone == nil
                && WindowTextProbe.read(pid: own).context == nil
        }.value
        #expect(nothingRead)
    }

    /// L'app visée ne donne pas son champ (inactive, lente) et Wispad est passé au premier plan entre-temps : fenêtre
    /// ouverte pendant la surveillance des corrections, la confirmation d'un collage ou la lecture de la zone de saisie.
    /// Le repli sur l'élément système ne lui pose jamais la question : elle lui serait servie dans son propre
    /// processus, hors du fil principal, comme lors du plantage du 13 octobre 2026.
    @Test func systemFallbackNeverAsksWispadItself() async {
        let own = ProcessInfo.processInfo.processIdentifier
        let frontmostApps: [pid_t?] = [own, own + 1, nil]
        let questions = await Task.detached { () -> [Bool] in
            frontmostApps.map { (frontmost: pid_t?) -> Bool in
                var asked = false
                _ = ContextProbe.systemFocusedElement(frontmost: { frontmost }, ask: { asked = true; return nil })
                return asked
            }
        }.value
        // Wispad au premier plan : rien n'est demandé. Une autre app, ou une app inconnue : la question part, comme avant.
        #expect(questions == [false, true, true])
    }
}
