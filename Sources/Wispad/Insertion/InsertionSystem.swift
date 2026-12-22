import AppKit
import ApplicationServices
import Carbon
import WispadCore

/// Frontières macOS remplaçables dans les tests, sans envoyer de touches aux apps de l'utilisateur.
@MainActor
struct InsertionSystem {
    var trusted: () -> Bool = { PermissionCenter.controlTrusted() }
    var frontmostPID: () -> pid_t? = { NSWorkspace.shared.frontmostApplication?.processIdentifier }
    /// App qui a vraiment le clavier, `nil` si l'accessibilité ne répond pas aussitôt.
    var keyboardPID: () async -> pid_t? = {
        let task = Task.detached(priority: .userInitiated) {
            await BlockingQueue.run(label: "wispad.insertion") { ContextProbe.systemFrontmostPID() }
        }
        return await DictationCoordinator.value(of: task, within: 0.1) ?? nil
    }
    var bundleID: (pid_t) -> String? = { NSRunningApplication(processIdentifier: $0)?.bundleIdentifier }
    var appName: (pid_t) -> String? = { NSRunningApplication(processIdentifier: $0)?.localizedName }
    var secureInput: () -> Bool = { IsSecureEventInputEnabled() }
    /// App qui tient la saisie sécurisée de macOS (champ de mot de passe, gestionnaire de mots de passe…), nil si
    /// macOS ne le dit pas. Demandée par un outil en ligne de commande, elle est attribuée à l'app au premier plan
    /// (mesuré le 17 octobre 2026).
    var secureInputHolder: () -> pid_t? = { TextInserter.secureInputHolder() }
    /// Attend que les touches modificatrices soient relâchées, tant de secondes ; rend celles encore tenues au bout de
    /// l'attente (masques `ModifierMask`), 0 si toutes le sont.
    var modifiersStillHeld: (Double) async -> UInt64 = { await TextInserter.waitForModifierRelease(limit: $0) }
    private(set) var hasCustomRead = false
    var read: (pid_t) async -> InsertionField = { pid in
        await InsertionField.read(pid: pid, within: TextInserter.fieldReadLimit)
    } {
        didSet { hasCustomRead = true }
    }
    /// Sonde légère (nombre de caractères + sélection) utilisée pendant l'attente de confirmation avant de relire `kAXValueAttribute`.
    var probeConfirmation: ((pid_t, InsertionField) async -> InsertionConfirmationProbe)?
    /// Champ le plus probable de la fenêtre active, lu en lecture seule (`ProbableInput`).
    var findProbableInput: (ProbableInput.Request) async -> ProbableInput.Target? = { await ProbableInput.find($0) }
    /// Place le focus dans le champ choisi, comme un clic ; faux si rien n'a pu être vérifié.
    var focusProbableInput: (ProbableInput.Target, pid_t, Int) async -> Bool = {
        await ProbableInput.focus($0, pid: $1, typingKeys: $2)
    }
    var fillProbableInput: (ProbableInput.Target, String, pid_t, Int) async -> InsertionStatus = {
        await ProbableInput.fill($0, text: $1, pid: $2, typingKeys: $3)
    }
    /// Dernier clic depuis cet instant (horloge de KeyboardTap.now()), et pointeur de la souris.
    var click: (Int) -> CGPoint? = { ClickTracker.click(since: $0) }
    var latestClick: () -> ClickTracker.Click? = { ClickTracker.latest }
    var pointer: () -> CGPoint? = { ClickTracker.pointer() }
    /// Champ où la dictée vient d'arriver : il compte pour les prochaines dictées sans curseur dans un champ.
    var remember: (pid_t, String?, AXUIElement?) -> Void = { pid, bundle, element in
        ProbableInput.remember(pid: pid, bundleID: bundle, element: element)
    }
    /// Ce que l'utilisateur avait copié, gardé pendant le collage puis rendu.
    var clipboard: ClipboardKeeper = .general
    /// Sur le fil principal : la touche V se cherche dans la disposition du clavier, que macOS n'autorise que là.
    var postPaste: @MainActor (pid_t) async -> Bool = { _ in TextInserter.postCommandV() }
    /// Une touche Effacer, avant le collage qui prolonge la dictée précédente : retire son point final.
    var deleteBackward: @MainActor (pid_t) async -> Bool = { _ in TextInserter.postKey(TextInserter.Key.delete) }
    /// Zone de saisie lue après l'envoi, pour que les messages de la bulle ne la couvrent pas.
    var locate: (pid_t) async -> CGRect? = { pid in
        await ContextProbe.inputZone(pid: pid, within: TextInserter.fieldReadLimit)
    }
    /// Écriture de secours, quand le champ a ignoré ⌘V : le champ se déclare-t-il modifiable ?
    var editable: @MainActor (AXUIElement) async -> Bool = { element in
        await TextInserter.axCall(UncheckedSendable(element)) { ContextProbe.isEditable($0) } ?? false
    }
    /// Remplace la sélection (ou insère au curseur) par l'accessibilité. Faux si le champ ne l'accepte pas.
    var replaceSelection: @MainActor (AXUIElement, String) async -> Bool = { element, text in
        await TextInserter.axCall(UncheckedSendable(element)) { TextInserter.replaceSelectedText($0, with: text) } ?? false
    }
    /// Entrée seule, après le collage (Maj pour envoyer).
    var postReturn: @MainActor () -> Bool = { TextInserter.postKey(TextInserter.Key.return) }
    /// Tape le texte comme au clavier, dans l'app au premier plan.
    var typeText: @MainActor (String) async -> Bool = { await TextInserter.typeCharacters($0) }
    /// Compteur de frappes et clics réels : une frappe ou un Entrée après lecture du presse-papiers change le champ.
    var keystrokes: () -> Int = { KeyboardTap.keystrokes }
    /// Touches de frappe seulement : l'utilisateur écrit-il quelque part ?
    var typingKeys: () -> Int = { KeyboardTap.typingKeys }
    var confirmationLimit: Double = TextInserter.confirmationLimit
    var lateConfirmationLimit: Double = TextInserter.lateConfirmationLimit
    var clipboardHold = ClipboardHold()

    /// App où va ce qui est tapé en ce moment, donc le texte.
    func target() async -> pid_t? {
        ContextProbe.keyboardOwner(await keyboardPID(), frontmost: frontmostPID())
    }
}

/// Dernière zone de saisie connue, par app : les messages de la bulle s'en écartent.
@MainActor
enum InputZoneTracker {
    private static var latest: (zone: CGRect, pid: pid_t, at: Date)?
    /// Au-delà, la fenêtre a pu bouger : la zone n'est plus fiable.
    static let lifetime: TimeInterval = 120

    static func note(_ zone: CGRect?, pid: pid_t) {
        latest = zone.map { ($0, pid, Date()) }
    }

    /// Zone de l'app au premier plan, si elle a été lue récemment.
    static func zone(frontmost pid: pid_t?) -> CGRect? {
        guard let latest, let pid, latest.pid == pid, Date().timeIntervalSince(latest.at) < lifetime else { return nil }
        return latest.zone
    }

    static func reset() { latest = nil }
}

/// Écriture par l'accessibilité.
extension TextInserter {
    /// Appel d'accessibilité sur sa file, borné comme les lectures du champ : une app figée ne bloque rien.
    static func axCall<Value: Sendable>(_ element: UncheckedSendable<AXUIElement>,
                                        _ body: @escaping @Sendable (AXUIElement) -> Value) async -> Value? {
        let task = Task.detached(priority: .userInitiated) {
            await BlockingQueue.run(label: "wispad.insertion") { body(element.value) }
        }
        return await DictationCoordinator.value(of: task, within: fieldReadLimit)
    }

    nonisolated static func replaceSelectedText(_ element: AXUIElement, with text: String) -> Bool {
        var settable: DarwinBoolean = false
        guard AXUIElementIsAttributeSettable(element, kAXSelectedTextAttribute as CFString, &settable) == .success,
              settable.boolValue else { return false }
        return AXUIElementSetAttributeValue(element, kAXSelectedTextAttribute as CFString, text as CFString) == .success
    }
}
