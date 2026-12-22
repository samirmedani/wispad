import AppKit
import Carbon
import Testing
import os
@testable import WispadApp
@testable import WispadCore

@MainActor
private final class InsertionFixture {
    let board = NSPasteboard(name: .init("wispad-insertion-" + UUID().uuidString))
    let context = DictationContext()
    var field = InsertionField(element: AXUIElementCreateApplication(42_424), value: "Avant ", before: "Avant ",
                               role: "AXTextArea", hasTextCursor: true, selection: NSRange(location: 6, length: 0))
    var pid: pid_t? = 42_424
    /// Panneau flottant qui a le clavier au-dessus de l'app au premier plan.
    var panel: pid_t?
    var keys = 0
    var reads = 0
    var sent = 0
    var deliver = true
    var modifiers = true
    /// Le même d'une dictée à l'autre, comme dans l'app.
    lazy var clipboard = ClipboardKeeper(board)
    /// Attentes nulles, sauf celles qu'un test demande.
    var hold = {
        var hold = ClipboardHold()
        (hold.unread, hold.unreadable, hold.unchanged, hold.grace, hold.late) = (0, 0, 0.3, 0, 0)
        return hold
    }()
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
        s.keyboardPID = { self.panel }
        s.bundleID = { _ in "com.google.Chrome" }
        s.appName = { _ in "Navigateur fictif" }
        s.secureInput = { false }
        s.modifiersStillHeld = { _ in self.modifiers ? 0 : ModifierMask.shift }
        s.read = { _ in self.reads += 1; return self.field }
        s.postPaste = { _ in
            self.keys += 1
            self.events.append("paste")
            if self.deliver { self.field.value = "Avant " + (self.board.string(forType: .string) ?? "") }
            return true
        }
        s.locate = { _ in self.events.append("locate"); return CGRect(x: 100, y: 40, width: 600, height: 80) }
        s.deleteBackward = { _ in
            self.events.append("delete")
            _ = self.field.value?.popLast()
            _ = self.field.before?.popLast()
            return true
        }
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
        s.clipboard = clipboard
        s.confirmationLimit = 0.09
        s.lateConfirmationLimit = 0.3
        s.clipboardHold = hold
        return s
    }
    init() {
        // Le texte collé par un autre test n'est pas une dictée précédente de celui-ci.
        TextInserter.last = nil
        context.pid = pid
        board.setString("Copie conservée", forType: .string)
    }
    func insert(_ text: String = "Bonjour.", system custom: InsertionSystem? = nil) async -> InsertionStatus {
        await TextInserter.insert(text, context: context, didSendPaste: { self.sent += 1 }, system: custom ?? system)
    }
    func dispose() { board.releaseGlobally() }
    /// L'app prend ⌘V sans montrer le texte à l'accessibilité.
    func readsWithoutShowing() -> InsertionSystem {
        var s = system
        s.postPaste = { _ in self.keys += 1; _ = self.board.string(forType: .string); return true }
        return s
    }
}

/// Attend une condition, sans dépendre de la vitesse de la machine.
@MainActor
private func until(_ condition: () -> Bool) async -> Bool {
    let deadline = Date().addingTimeInterval(15)
    while !condition() {
        guard Date() < deadline else { return false }
        try? await Task.sleep(nanoseconds: 10_000_000)
    }
    return true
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
        #expect(await f.insert(system: system) == .failed)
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

    /// L'utilisateur se met à écrire pendant la recherche : son curseur dit où va le texte, aucun champ n'est choisi à sa
    /// place. La dictée restait jusque-là dans la carte.
    @Test func typingDuringTheSearchSendsTheTextWhereTheUserWrites() async throws {
        let f = InsertionFixture(); defer { f.dispose() }
        let node = try #require(f.field.element)
        let textArea = f.field
        f.field = InsertionField(element: AXUIElementCreateApplication(51_515), role: "AXWindow")
        var typed = 4
        f.context.probableInputKeys = typed
        var system = f.system
        system.typingKeys = { typed }
        system.findProbableInput = { _ in
            typed += 1
            f.field = textArea
            return self.target(node)
        }
        system.focusProbableInput = { _, _, _ in Issue.record("Focus déplacé sous l'utilisateur"); return false }
        #expect(await f.insert(system: system) == .inserted)
        #expect(f.keys == 1 && f.field.value == "Avant Bonjour." && !f.context.usedProbableInput)
    }

    /// Champ lu pendant la correction. Rien n'a bougé : ⌘V part sans le relire. Une frappe, une autre app ou un curseur
    /// déplacé depuis : il est relu.
    @Test(arguments: [nil, "frappe", "app", "curseur"] as [String?])
    func theFieldIsReadDuringTheCorrection(change: String?) async {
        let f = InsertionFixture(); defer { f.dispose() }
        var readBeforePaste: Int?
        var system = f.system
        let paste = system.postPaste
        system.postPaste = { pid in readBeforePaste = f.reads; return await paste(pid) }
        system.probeConfirmation = { _, _ in f.keys == 0 && change != "curseur" ? .unchanged : .changed }
        let preparation = InsertionPreparation(system: system)
        preparation.start(f.context)
        f.context.preparation = preparation
        #expect(await until { f.reads == 1 })
        if change == "frappe" { f.keystrokeCount += 1 }
        if change == "app" { f.pid = 51_515 }
        #expect(await f.insert(system: system) == .inserted)
        #expect(readBeforePaste == (change == nil ? 1 : 2))
        #expect(f.field.value == "Avant Bonjour." && f.context.pid == f.pid)
    }

    /// Curseur hors d'un champ : le champ probable est cherché pendant la correction, et reçoit le texte sans nouvelle
    /// recherche. Curseur placé ailleurs depuis : ce choix ne vaut plus.
    @Test(arguments: [false, true])
    func theProbableFieldIsFoundDuringTheCorrection(moves: Bool) async throws {
        let f = InsertionFixture(); defer { f.dispose() }
        let composer = try #require(f.field.element)
        let textArea = f.field
        f.field = InsertionField(element: AXUIElementCreateApplication(51_515), role: "AXWindow")
        f.context.probableInputKeys = KeyboardTap.typingKeys
        var searches = 0
        var system = f.system
        system.findProbableInput = { _ in searches += 1; return self.target(composer) }
        system.focusProbableInput = { _, _, _ in f.field = textArea; return true }
        let preparation = InsertionPreparation(system: system)
        preparation.start(f.context)
        f.context.preparation = preparation
        #expect(await until { searches == 1 })
        if moves { f.field = InsertionField(element: AXUIElementCreateApplication(61_616), role: "AXWindow") }
        #expect(await f.insert(system: system) == .inserted)
        #expect(searches == (moves ? 2 : 1))
        #expect(f.keys == 1 && f.field.value == "Avant Bonjour." && f.context.usedProbableInput)
    }

    /// Ce que l'utilisateur avait copié se lit dès le début de la dictée.
    @Test func theClipboardIsReadWhileTheUserSpeaks() async throws {
        let f = InsertionFixture(); defer { f.dispose() }
        let readings = OSAllocatedUnfairLock(initialState: 0)
        f.clipboard = ClipboardKeeper(f.board) { name in
            readings.withLock { $0 += 1 }
            return ClipboardReading.system(name)
        }
        let preparation = InsertionPreparation(system: f.system)
        #expect(await until { readings.withLock { $0 } == 1 })
        preparation.start(f.context)
        f.context.preparation = preparation
        #expect(await f.insert() == .inserted)
        #expect(readings.withLock { $0 } == 1)
        #expect(f.board.string(forType: .string) == "Copie conservée")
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

    /// Point effacé, puis ⌘V perdu : le champ sans son point sert de référence, et l'écriture de secours y met le texte.
    /// Comparé au champ d'avant l'effacement, il passait pour arrivé, et la dictée se perdait sans rien dire.
    @Test func aLostPasteAfterTheErasedPeriodIsWrittenAnotherWay() async {
        let f = InsertionFixture(); defer { f.dispose() }
        #expect(await f.insert("Je voulais te dire que.") == .inserted)
        f.field.before = f.field.value
        f.deliver = false
        f.axWorks = true
        #expect(await f.insert("demain on se voit.") == .inserted)
        #expect(f.axWrites == [" demain on se voit."])
        #expect(f.field.value == "Avant je voulais te dire que demain on se voit.")
    }

    /// Dictées enchaînées dans une app illisible : une espace les sépare si l'app a lu la première et si rien n'a été tapé
    /// ni cliqué depuis. Rien ne prouve ce qui précède le curseur : la casse et le point restent, et Entrée ne part pas.
    @Test(arguments: [nil, "frappe", "jamais lue"] as [String?])
    func chainedDictationsInAnUnreadableAppAreSeparated(change: String?) async {
        let f = InsertionFixture(); defer { f.dispose() }
        f.field = InsertionField(element: f.field.element, role: "AXGroup")
        var pasted: [String] = []
        var system = f.system
        system.postPaste = { _ in
            f.keys += 1
            if change != "jamais lue" || f.keys > 1 { pasted.append(f.board.string(forType: .string) ?? "") }
            return true
        }
        system.postReturn = { Issue.record("Entrée envoyée sans texte constaté"); return true }
        #expect(await f.insert("Je voulais te dire que.", system: system) == (change == "jamais lue" ? .failed : .pasteSent))
        #expect(await !TextInserter.pressReturn(pid: 42_424, system: system))
        if change == "frappe" { f.keystrokeCount += 1 }
        #expect(await f.insert("demain on se voit.", system: system) == .pasteSent)
        #expect(pasted.last == (change == nil ? " demain on se voit." : "demain on se voit."))
        #expect(!f.events.contains("delete"))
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

    /// Panneau flottant (recherche du Mac, lanceur) ouvert au-dessus d'un document : il a le clavier sans passer au
    /// premier plan. Le texte y va une fois, et le document derrière n'est ni lu ni écrit.
    @Test func aFloatingPanelGetsTheTextAndTheDocumentBehindNothing() async {
        let f = InsertionFixture(); defer { f.dispose() }
        f.panel = 71_717
        var search = InsertionField(element: AXUIElementCreateApplication(71_717), value: "", before: "", role: "AXTextField",
                                    hasTextCursor: true, selection: NSRange(location: 0, length: 0))
        var readPIDs: Set<pid_t> = []
        var system = f.system
        system.bundleID = { $0 == 71_717 ? "test.lanceur" : "com.google.Chrome" }
        system.appName = { $0 == 71_717 ? "Lanceur fictif" : "Navigateur fictif" }
        system.read = { readPIDs.insert($0); return search }
        system.postPaste = { _ in f.keys += 1; search.value = f.board.string(forType: .string); return true }
        #expect(await f.insert(system: system) == .inserted)
        #expect(search.value == "Bonjour." && f.keys == 1)
        #expect(readPIDs == [71_717])
        #expect(f.context.pid == 71_717 && f.context.appName == "Lanceur fictif" && f.context.bundleID == "test.lanceur")
        #expect(f.axWrites.isEmpty && f.typed.isEmpty)
    }

    /// Panneau ouvert pendant que ⌘V partait, et qui l'a pris : le champ du document, resté identique, ne prouve aucun
    /// échec et ne reçoit pas le texte en double.
    @Test(arguments: [true, false]) func aPanelOpenedDuringThePasteCausesNoSecondWrite(readsTheClipboard: Bool) async {
        let f = InsertionFixture(); defer { f.dispose() }
        f.axWorks = true
        var system = f.system
        system.postPaste = { _ in
            f.keys += 1
            f.panel = 71_717
            if readsTheClipboard { _ = f.board.string(forType: .string) }
            return true
        }
        #expect(await f.insert(system: system) == (readsTheClipboard ? .pasteSent : .failed))
        #expect(f.axWrites.isEmpty && f.typed.isEmpty)
        #expect(f.field.value == "Avant ")
    }

    /// Contexte, ton et majuscule viennent du panneau qui a le clavier, même s'il n'expose aucun champ.
    @Test func thePanelWithTheKeyboardGivesTheContext() {
        #expect(ContextProbe.keyboardOwner(71_717, frontmost: 42_424) == 71_717)
        // Sans réponse de macOS, ou pour une bulle de Wispad : l'app au premier plan.
        #expect(ContextProbe.keyboardOwner(nil, frontmost: 42_424) == 42_424)
        #expect(ContextProbe.keyboardOwner(ContextProbe.ownPID, frontmost: 42_424) == 42_424)
        let context = DictationContext()
        context.pid = 42_424
        context.appName = "Navigateur fictif"
        context.apply(FieldSnapshot(panel: .init(pid: 71_717, name: "Lanceur fictif", bundleID: "test.lanceur")))
        #expect(context.pid == 71_717 && context.appName == "Lanceur fictif" && context.bundleID == "test.lanceur")
        #expect(context.fieldRead && context.element == nil)
    }

    /// Maj pour envoyer : Entrée suit le texte constaté dans le champ, sans autre attente, et jamais dans un panneau ouvert
    /// entre-temps.
    @Test func returnGoesOnlyWhereTheTextArrived() async {
        let f = InsertionFixture(); defer { f.dispose() }
        var returns = 0
        var system = f.system
        system.postReturn = { returns += 1; return true }
        #expect(await f.insert(system: system) == .inserted)
        f.panel = 71_717
        #expect(await !TextInserter.pressReturn(pid: 42_424, system: system))
        f.panel = nil
        #expect(await TextInserter.pressReturn(pid: 42_424, system: system))
        #expect(await !TextInserter.pressReturn(pid: 42_424, system: system))
        #expect(returns == 1)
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
        f.field = InsertionField()
        #expect(await f.insert(system: f.readsWithoutShowing()) == .pasteSent)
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

    /// Terminal, celui de VS Code compris : la fin de ligne qui lancerait la commande ne part pas, et plusieurs lignes ne
    /// se tapent jamais une à une quand ⌘V est ignoré. Une seule ligne, si : elle attend Entrée.
    @Test(arguments: [("com.apple.Terminal", false), ("com.microsoft.VSCode", true)])
    func aTerminalNeverRunsTheDictation(bundle: String, web: Bool) async {
        let f = InsertionFixture(); defer { f.dispose() }
        f.field.isWebTerminal = web
        f.typingWorks = true
        var system = f.system
        system.bundleID = { _ in bundle }
        #expect(await f.insert("première ligne\nseconde ligne\n", system: system) == .inserted)
        #expect(f.field.value == "Avant première ligne\nseconde ligne")
        f.field.value = "Avant "
        f.deliver = false
        #expect(await f.insert("première ligne\nseconde ligne", system: system) == .failed)
        #expect(f.axWrites.isEmpty && f.typed.isEmpty && f.field.value == "Avant ")
        #expect(await f.insert("une seule ligne\n", system: system) == .inserted)
        #expect(f.typed == ["une seule ligne"])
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
        // Après ⌘V, l'utilisateur passe dans une autre app : rien n'est écrit nulle part. Dictée lue : elle a pu arriver,
        // aucune alerte. Jamais lue : la carte la garde.
        system.frontmostPID = { reads > 1 ? 7_777 : 42_424 }
        system.read = { _ in reads += 1; return f.field }
        #expect(await f.insert(system: system) == .failed)
        reads = 0
        system.postPaste = f.readsWithoutShowing().postPaste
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

    /// Long texte tapé : entre deux parties, une autre app, un autre champ ou une frappe l'arrêtent, au lieu d'écrire la
    /// suite ailleurs. Une app trop occupée pour répondre n'arrête rien.
    @Test(arguments: [nil, "sans réponse", "app", "champ", "frappe"] as [String?])
    func aLongTypedTextStopsOnceTheUserMovedOn(change: String?) async {
        let f = InsertionFixture(); defer { f.dispose() }
        f.deliver = false
        let text = String(repeating: "Texte assez long pour plusieurs parties. ", count: 9) + "Fin."
        var system = f.system
        system.typeText = { part in
            f.typed.append(part)
            f.field.value = (f.field.value ?? "") + part
            guard f.typed.count == 1 else { return true }
            if change == "app" { f.pid = 51_515 }
            if change == "champ" { f.field.element = AXUIElementCreateApplication(51_515) }
            if change == "frappe" { f.keystrokeCount += 1 }
            return true
        }
        system.read = { _ in change == "sans réponse" && f.typed.count == 1 ? InsertionField() : f.field }
        let finished = change == nil || change == "sans réponse"
        #expect(await f.insert(text, system: system) == (finished ? .inserted : .failed))
        #expect(finished ? f.typed.joined() == text && f.typed.count > 1 : f.typed.count == 1)
    }

    /// App figée : l'écriture directe dans un champ natif est abandonnée à temps, et ne part plus ensuite. Déjà commencée,
    /// elle compte comme envoyée, sans second envoi.
    @Test(arguments: [false, true])
    func aFrozenAppDoesNotHoldTheDirectWrite(started: Bool) async throws {
        let frozen = DispatchSemaphore(value: 0)
        let allowedLate = AsyncResult<Bool>()
        let status = await ProbableInput.boundedWrite(within: started ? 2 : 0.05) { mayWrite in
            if started { #expect(mayWrite()) }
            frozen.wait()
            allowedLate.resolve(.success(mayWrite()))
            return .inserted
        }
        #expect(status == (started ? .pasteSent : .noTarget))
        frozen.signal()
        #expect(try await allowedLate.value() == started)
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
        f.field = InsertionField()
        #expect(await f.insert(system: f.readsWithoutShowing()) == .pasteSent)
        #expect(f.keys == 1 && !f.context.pasteIgnored)
    }

    /// Personne n'a jamais lu la dictée, dans n'importe quel champ : elle n'est nulle part. La carte la garde au lieu
    /// d'annoncer un collage « envoyé », et ce que l'utilisateur avait copié revient.
    @Test(arguments: [nil, "AXGroup", "AXTextArea"] as [String?])
    func aPasteNobodyReadIsNeverAnnouncedAsSent(role: String?) async {
        let f = InsertionFixture(); defer { f.dispose() }
        f.field = role.map { InsertionField(element: AXUIElementCreateApplication(61_616), role: $0) } ?? InsertionField()
        f.deliver = false
        #expect(await f.insert() == .failed)
        #expect(f.keys == 1 && f.context.pasteIgnored)
        #expect(f.axWrites.isEmpty && f.typed.isEmpty)
        #expect(f.board.string(forType: .string) == "Copie conservée")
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
        let system = f.readsWithoutShowing()
        f.context.startedInTextField = true
        f.field = InsertionField()
        #expect(await f.insert(system: system) == .pasteSent)

        f.context.startedInTextField = false
        f.field = InsertionField(element: AXUIElementCreateApplication(61_616), role: "AXGroup")
        #expect(await f.insert(system: system) == .pasteSent)

        let page = AXUIElementCreateApplication(61_616)
        f.context.startedInTextField = true
        f.context.element = page
        f.field = InsertionField(element: page, role: "AXGroup")
        #expect(await f.insert(system: system) == .pasteSent)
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
        #expect(await f.insert(system: f.readsWithoutShowing()) == .pasteSent)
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
        var panel: pid_t?
        var system = InsertionSystem()
        system.trusted = { true }
        system.frontmostPID = { 61_616 }
        system.keyboardPID = { panel }
        system.bundleID = { _ in "com.google.Chrome" }
        system.read = { _ in field }
        #expect(await !TextInserter.frontmostFocusTakesText(system: system))
        field = InsertionField(element: AXUIElementCreateApplication(61_616), role: "AXTextArea", hasTextCursor: true,
                               selection: NSRange(location: 0, length: 0))
        #expect(await TextInserter.frontmostFocusTakesText(system: system))
        // Recherche du Mac ouverte au-dessus : la dictée n'y part pas toute seule.
        panel = 71_717
        #expect(await !TextInserter.frontmostFocusTakesText(system: system))
    }

    /// Une app occupée lit le presse-papiers tard : sans lecture, la dictée y reste le temps prévu.
    @Test func aSlowAppStillFindsTheDictationOnTheClipboard() async {
        let f = InsertionFixture(); defer { f.dispose() }
        f.field = InsertionField()
        f.hold.unread = 15
        var pasted: String?
        var system = f.system
        system.postPaste = { _ in
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 200_000_000)
                pasted = f.board.string(forType: .string)
            }
            return true
        }
        #expect(await f.insert(system: system) == .pasteSent)
        #expect(pasted == "Bonjour.")
        #expect(await until { f.board.string(forType: .string) == "Copie conservée" })
    }

    /// Le texte se voit dans le champ : le presse-papiers revient aussitôt, sans attendre aucun délai. Un ⌘V fait juste
    /// après colle à nouveau ce que l'utilisateur avait copié (lien recollé en dictée le 31 octobre).
    @Test func theClipboardComesBackAsSoonAsTheFieldShowsTheDictation() async {
        let f = InsertionFixture(); defer { f.dispose() }
        (f.hold.unread, f.hold.unreadable, f.hold.unchanged, f.hold.grace) = (15, 15, 15, 15)
        #expect(await f.insert() == .inserted)
        #expect(f.board.string(forType: .string) == "Copie conservée")
    }

    /// Un presse-papiers partagé (machine virtuelle, bureau à distance) lit la dictée avant l'app visée. Cette lecture
    /// passait pour le collage : l'app, plus lente, trouvait l'ancien contenu et le collait à la place de la dictée.
    @Test(arguments: [true, false])
    func anotherProgramReadingFirstDoesNotGiveTheClipboardBackEarly(readable: Bool) async {
        let f = InsertionFixture(); defer { f.dispose() }
        if !readable { f.field = InsertionField() }
        (f.hold.unreadable, f.hold.unchanged) = (15, 15)
        var pasted: String?
        var system = f.system
        system.lateConfirmationLimit = 15
        system.postPaste = { _ in
            _ = f.board.string(forType: .string)
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 400_000_000)
                pasted = f.board.string(forType: .string)
                if readable { f.field.value = "Avant " + (pasted ?? "") }
            }
            return true
        }
        #expect(await f.insert(system: system) == (readable ? .inserted : .pasteSent))
        #expect(await until { pasted != nil })
        #expect(pasted == "Bonjour.")
        // Une copie de l'utilisateur met fin à l'attente, et reste la sienne.
        f.board.clearContents()
        f.board.setString("Nouvelle copie", forType: .string)
        _ = await f.insert()
        #expect(await until { f.board.string(forType: .string) == "Nouvelle copie" })
    }

    /// Page figée : ⌘V attend encore dans sa file quand le texte s'écrit autrement. Il ne trouve alors plus rien à
    /// coller, ni la dictée une seconde fois, ni ce que l'utilisateur avait copié, qui revient ensuite.
    @Test func aPasteStillQueuedFindsNothingOnceTheTextIsWrittenOtherwise() async {
        let f = InsertionFixture(); defer { f.dispose() }
        f.deliver = false
        (f.hold.unread, f.hold.late) = (15, 0.5)
        var system = f.system
        var late: [String?] = []
        system.replaceSelection = { _, text in
            late.append(f.board.string(forType: .string))
            f.field.value = "Avant " + text
            return true
        }
        #expect(await f.insert(system: system) == .inserted)
        #expect(late == [nil])
        #expect(f.field.value == "Avant Bonjour.")
        #expect(await until { f.board.string(forType: .string) == "Copie conservée" })
    }

    /// La dictée suivante n'attend pas ce retour tardif, et rend bien ce que l'utilisateur avait copié.
    @Test func aDictationRightAfterAnIgnoredPasteStillGivesTheUserCopyBack() async {
        let f = InsertionFixture(); defer { f.dispose() }
        f.deliver = false
        f.axWorks = true
        f.hold.late = 60
        #expect(await f.insert("Premier.") == .inserted)
        #expect(f.board.string(forType: .string) == nil)
        f.deliver = true
        #expect(await f.insert("Second.") == .inserted)
        #expect(f.board.string(forType: .string) == "Copie conservée")
    }

    @Test func theNextInsertionWaitsForTheClipboardToBeGivenBack() async {
        let f = InsertionFixture(); defer { f.dispose() }
        f.field = InsertionField(); f.deliver = false; f.hold.unreadable = 0.2
        var seen: [String?] = []
        var system = f.system
        system.postPaste = { _ in seen.append(f.board.string(forType: .string)); return true }
        #expect(await f.insert("Premier.", system: system) == .pasteSent)
        #expect(await f.insert("Second.", system: system) == .pasteSent)
        #expect(seen == ["Premier.", " Second."])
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
    }

    @Test func failureToSendIsStillAnActualFailure() async {
        let f = InsertionFixture(); defer { f.dispose() }
        var system = f.system
        system.postPaste = { _ in false }
        #expect(await f.insert(system: system) == .failed)
        #expect(f.sent == 0)
        #expect(f.board.string(forType: .string) == "Copie conservée")
    }

    /// Aucun accès aux autres apps : ni ⌘V ni lecture du champ, le texte attend dans le presse-papiers.
    @Test func withoutTheAccessTheTextIsLeftOnTheClipboard() async {
        let f = InsertionFixture(); defer { f.dispose() }
        var system = f.system
        system.trusted = { false }
        #expect(await f.insert(system: system) == .copied)
        #expect(f.keys == 0 && f.reads == 0 && f.sent == 0)
        #expect(f.board.string(forType: .string) == "Bonjour.")
        // Accès donné : le collage repart normalement.
        let context = DictationContext()
        context.pid = f.pid
        #expect(await TextInserter.insert("Bonjour.", context: context, system: f.system) == .inserted)
        #expect(f.keys == 1)
    }

    /// macOS 27.3, « Choisir des apps » : l'accès est donné, mais pas à cette app. ⌘V y serait ignoré en silence : rien ne
    /// part, et le texte attend dans le presse-papiers.
    @Test func anAppLeftOutOfTheAccessGetsTheTextOnTheClipboard() async {
        let f = InsertionFixture(); defer { f.dispose() }
        f.field = InsertionField(refused: true)
        #expect(await f.insert() == .copied)
        #expect(f.keys == 0 && f.sent == 0)
        #expect(f.board.string(forType: .string) == "Bonjour.")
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
        f.field = InsertionField()
        system.postPaste = f.readsWithoutShowing().postPaste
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
            _ = f.board.string(forType: .string)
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
        system.postPaste = { _ in
            _ = f.board.string(forType: .string)
            f.field.value = "Valeur partielle"
            return true
        }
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

    /// « Dvorak – QWERTY ⌘ » revient à QWERTY tant que ⌘ est tenue : la touche V de Dvorak y envoyait ⌘. au lieu de coller.
    @Test(arguments: [("com.apple.keylayout.DVORAK-QWERTYCMD", 9), ("com.apple.keylayout.Dvorak", 47), ("com.apple.keylayout.French", 9)])
    func theVKeyIsTheOneThatPastes(layout: String, key: Int) throws {
        let wanted = [kTISPropertyInputSourceID: layout] as CFDictionary
        let sources = TISCreateInputSourceList(wanted, true)?.takeRetainedValue() as? [TISInputSource]
        let source = try #require(sources?.first)
        #expect(KeyboardLayout.keyCode(for: "v", in: source).map(Int.init) == key)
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
