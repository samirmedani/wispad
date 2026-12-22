import AppKit
import ApplicationServices
import WispadCore
import os

@MainActor
enum TextInserter {
    private static let log = Logger.wispad("insertion")
    /// Dernier texte collé.
    struct Memory {
        var pid: pid_t
        var element: AXUIElement?
        var text: String
        var keystrokes: Int
        var at: Date
        /// Vu dans son champ. Sinon, une app illisible l'a seulement lu au presse-papiers : de quoi mettre une espace avant
        /// la dictée suivante, rien d'autre.
        var confirmed = true
    }
    static var last: Memory?
    /// Le temps d'une longue dictée. Une frappe ou un clic l'effacent bien avant.
    private static let memoryLimit = 300.0
    /// Toutes les entrées (dictée, historique, bouton et raccourci) partagent le même presse-papiers.
    private static var tail: AsyncResult<Void>?
    static let fieldReadLimit = 0.3
    /// Relecture du champ après ⌘V. Elle suit l'envoi : le spectre de traitement a déjà disparu.
    static let confirmationLimit = 1.0
    /// L'app a lu la dictée mais son champ paraît encore identique : une app Electron chargée (Antigravity,
    /// 22 novembre 2026) montre le texte collé à l'accessibilité plus d'une seconde après. Relecture jusqu'à ce délai.
    static let lateConfirmationLimit = 2.5

    /// Le curseur de l'app au premier plan est dans un champ de texte reconnu (rôle de texte ou curseur de texte), ni
    /// sécurisé ni dans Wispad. Un conteneur illisible ne compte pas : rien ne prouve qu'on y écrit. Un panneau ouvert
    /// au-dessus (Spotlight) non plus : on y cherche une app, pas où écrire la dictée.
    @MainActor static func frontmostFocusTakesText(system: InsertionSystem = InsertionSystem()) async -> Bool {
        guard system.trusted(), let pid = await system.target(), pid == system.frontmostPID(), !ContextProbe.isOwnProcess(pid)
        else { return false }
        let field = await system.read(pid)
        guard !field.isSecure, system.frontmostPID() == pid else { return false }
        return field.kind(bundleID: system.bundleID(pid)) == .text
    }

    static func insert(
        _ text: String, context: DictationContext,
        shouldProceed: @escaping @MainActor () -> Bool = { true },
        didSendPaste: @escaping @MainActor () -> Void = {},
        system: InsertionSystem = InsertionSystem()
    ) async -> InsertionStatus {
        let previous = tail
        let done = AsyncResult<Void>()
        tail = done
        try? await previous?.value()
        let turn = Turn()
        defer {
            if let restoring = turn.restoring {
                // Le statut part tout de suite ; le tour suivant attend la restauration du presse-papiers.
                Task { @MainActor in
                    _ = await restoring.value
                    finishTurn(done)
                }
            } else {
                finishTurn(done)
            }
        }
        let status = await InsertionAttempt(text: text, context: context, turn: turn, shouldProceed: shouldProceed,
                                            didSendPaste: didSendPaste, system: system).run()
        // ⌘V jamais lu, sur un élément qui n'est pas modifiable : rien n'a pu s'écrire, et le curseur n'est dans aucun
        // champ. Le texte va une seule fois dans le champ probable, si l'utilisateur n'a touché à rien depuis.
        guard context.pasteIgnored, !turn.choseField, let typing = context.probableInputKeys, typing == system.typingKeys(),
              turn.keystrokes == system.keystrokes(), system.frontmostPID() == context.pid,
              shouldProceed(), !Task.isCancelled else { return status }
        turn.retrying = true
        let second = await InsertionAttempt(text: text, context: context, turn: turn, shouldProceed: shouldProceed,
                                            didSendPaste: {}, system: system).run()
        guard turn.choseField || second == .cancelled else {
            context.pasteIgnored = true
            return status
        }
        log.notice("collage ignoré, second essai dans le champ probable : \(second.rawValue, privacy: .public)")
        return second
    }

    /// Un tour d'insertion : au plus deux essais, le second seulement dans un autre champ.
    @MainActor final class Turn {
        /// La dictée est encore au presse-papiers ; vrai une fois retirée sans que personne l'ait lue.
        var restoring: Task<Bool, Never>?
        /// Frappes et clics comptés à l'envoi de ⌘V.
        var keystrokes: Int?
        /// Second essai : le champ probable, ou rien.
        var retrying = false
        /// Le texte est parti vers un champ probable.
        var choseField = false
    }

    private static func finishTurn(_ done: AsyncResult<Void>) {
        done.resolve(.success(()))
        if tail === done { tail = nil }
    }

    /// Le texte suit l'utilisateur jusqu'à l'app où il est à la fin de la dictée. Seule une sélection réécrite sur
    /// consigne reste liée à son app : jamais de réécriture ailleurs. Le 17 novembre 2026, trois dictées (Discord,
    /// Chrome) finissaient en « Texte prêt » parce qu'une touche tapée pendant l'écoute liait le texte à l'app du début.
    static func followsFocus(_ context: DictationContext) -> Bool {
        !context.rewritesSelection
    }

    /// Pourquoi le champ probable n'est pas cherché, nil s'il peut l'être. Journalisé : jamais le texte ni les touches.
    static func searchSkipReason(context: DictationContext, pid: pid_t, system: InsertionSystem) -> String? {
        guard let typing = context.probableInputKeys else { return "recherche coupée" }
        if typing != system.typingKeys() { return "frappe depuis l'arrêt" }
        if ContextProbe.isOwnProcess(pid) { return "Wispad au premier plan" }
        if context.isSecure { return "mot de passe au début" }
        if context.rewritesSelection { return "sélection réécrite" }
        if Self.secureInputHeld(by: pid, system: system) { return "saisie sécurisée" }
        return nil
    }

    /// Saisie sécurisée tenue par l'app visée, ou par une app que macOS ne nomme pas : aucun champ n'est cherché.
    static func secureInputHeld(by pid: pid_t, system: InsertionSystem) -> Bool {
        guard system.secureInput() else { return false }
        return system.secureInputHolder().map { $0 == pid } ?? true
    }

    /// Carte « Texte prêt » qui attend un champ : après un clic, le champ sous le clic (ou son éditeur parent) reçoit le
    /// focus s'il ne l'a pas pris lui-même (éditeur qui n'annonce pas son focus). Vrai quand le curseur est dans un champ.
    @MainActor static func focusInputAtLatestClick(system: InsertionSystem = InsertionSystem()) async -> Bool {
        guard system.trusted(), let click = system.latestClick(), KeyboardTap.now() - click.at < 3_000,
              let pid = await system.target(), pid == system.frontmostPID(), !ContextProbe.isOwnProcess(pid)
        else { return false }
        let field = await system.read(pid)
        guard !field.isSecure, system.frontmostPID() == pid else { return false }
        if field.kind(bundleID: system.bundleID(pid)) == .text { return true }
        guard !secureInputHeld(by: pid, system: system) else { return false }
        let typing = system.typingKeys()
        let request = ProbableInput.Request(pid: pid, bundleID: system.bundleID(pid), focus: field.element,
                                            click: click.point, clickOnly: true)
        guard let target = await system.findProbableInput(request), system.frontmostPID() == pid else { return false }
        return await system.focusProbableInput(target, pid, typing)
    }

    /// Le curseur a quitté le champ pendant la dictée : elle a commencé dans un champ de texte de cette app, et le focus
    /// est maintenant sur un autre élément lisible qui n'en est pas un (la page, la conversation, un groupe), sans champ
    /// probable trouvé. Cette app expose ses champs (celui du début a été lu) : ce n'est pas un éditeur caché, et un ⌘V
    /// partirait dans le vide. Un focus illisible ne prouve rien : le collage reste envoyé.
    static func leftTextField(context: DictationContext, field: InsertionField, kind: FocusedFieldKind, pid: pid_t) -> Bool {
        guard context.startedInTextField, context.pid == pid, kind != .text, field.role != nil,
              let now = field.element else { return false }
        if let start = context.element, CFEqual(start, now) { return false }
        return true
    }

    static func previousMemory(pid: pid_t, element: AXUIElement?, keystrokes: Int) -> Memory? {
        guard let last, last.pid == pid, Date().timeIntervalSince(last.at) < memoryLimit,
              last.keystrokes == keystrokes else { return nil }
        if let element, let previous = last.element, !CFEqual(element, previous) { return nil }
        return last
    }

    /// Secours quand le texte du champ est illisible : collage confirmé dans ce champ précis,
    /// sans frappe ni clic depuis. Deux conversations peuvent partager le même processus.
    static func recentPaste(pid: pid_t?, element: AXUIElement?) -> String? {
        guard let pid, let element, let last = previousMemory(pid: pid, element: element, keystrokes: KeyboardTap.keystrokes),
              last.confirmed, last.element != nil else { return nil }
        return last.text
    }

    /// Refus de coller : seulement un champ de mot de passe lu comme tel au moment du collage, ou, quand le champ ne se
    /// lit plus, celui d'un mot de passe au début de la dictée. La saisie sécurisée de macOS ne suffit plus : Chrome et
    /// les apps Electron la gardent après un champ de mot de passe, et une commande du terminal qui la demande est
    /// attribuée à l'app au premier plan. Le 6 novembre 2026, Codex (champ illisible) la tenait : 234 mots refusés.
    static func refusesSecure(context: DictationContext, field: InsertionField) -> Bool {
        field.isSecure || (context.isSecure && field.element == nil)
    }

    /// Raison du refus, pour le diagnostic : jamais de texte, seulement le rôle et l'app qui tient la saisie sécurisée.
    static func logSecureRefusal(field: InsertionField, system: InsertionSystem, target pid: pid_t) {
        let held = system.secureInput()
        let holder = held ? system.secureInputHolder() : nil
        let by = holder.map { $0 == pid ? "app visée" : "autre app" } ?? (held ? "inconnue" : "aucune")
        log.notice("collage refusé : champ de mot de passe (lu=\(field.isSecure, privacy: .public)) saisie sécurisée=\(by, privacy: .public)")
    }

    /// PID annoncé par macOS pour la saisie sécurisée, nil sans saisie sécurisée ou sans réponse.
    nonisolated static func secureInputHolder() -> pid_t? {
        guard let session = CGSessionCopyCurrentDictionary() as? [String: Any],
              let pid = session["kCGSSessionSecureInputPID"] as? NSNumber, pid.int32Value > 0 else { return nil }
        return pid.int32Value
    }

    /// Maj pour envoyer : Entrée seule, sans modificateur, dans l'app qui vient de recevoir le texte et qui a toujours le
    /// clavier. Maj encore tenue après une seconde : rien n'est envoyé (⇧↩ ferait un retour à la ligne). Le texte est
    /// déjà constaté dans le champ : Entrée part sans autre attente.
    @MainActor static func pressReturn(pid: pid_t, system: InsertionSystem = InsertionSystem()) async -> Bool {
        guard let paste = last, paste.confirmed, paste.pid == pid, let target = paste.element,
              paste.keystrokes == system.keystrokes() else { return false }
        let held = await system.modifiersStillHeld(1)
        guard held == 0, !Task.isCancelled, await system.target() == pid else {
            log.notice("Entrée retenue : touches encore maintenues ou app changée")
            return false
        }
        // Le focus peut changer de conversation dans le même processus, même sans frappe.
        let field = await system.read(pid)
        guard !Task.isCancelled, !field.isSecure, let active = field.element, CFEqual(active, target),
              last?.at == paste.at, system.keystrokes() == paste.keystrokes else {
            log.notice("Entrée retenue : champ changé ou frappe depuis le collage")
            return false
        }
        guard system.postReturn() else { return false }
        // La touche synthétique n'est pas comptée par KeyboardTap : l'envoi peut vider le même champ.
        if last?.pid == pid { last = nil }
        log.notice("Entrée envoyée après le collage (Maj pour envoyer)")
        return true
    }
}
