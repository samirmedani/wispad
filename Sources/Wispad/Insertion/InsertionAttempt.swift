import AppKit
import ApplicationServices
import WispadCore
import os

/// Un essai de collage, étape par étape : la cible, la préparation du texte, l'envoi de ⌘V, sa confirmation dans le
/// champ, puis l'écriture de secours. `TextInserter.insert` fait passer les essais un par un.
@MainActor
final class InsertionAttempt {
    static let log = Logger.wispad("insertion")

    /// L'essai s'arrête là, avec ce statut.
    private struct Stop: Error {
        let status: InsertionStatus
        init(_ status: InsertionStatus) { self.status = status }
    }

    let text: String
    let context: DictationContext
    let turn: TextInserter.Turn
    let shouldProceed: @MainActor () -> Bool
    let didSendPaste: @MainActor () -> Void
    let system: InsertionSystem

    /// App visée : celle qui a le clavier.
    var pid: pid_t = 0
    /// App au premier plan à l'arrivée. Un panneau flottant visé (Spotlight, Raycast) ne la remplace pas.
    private var front: pid_t?
    var bundle: String?
    /// Champ visé, tel qu'il était juste avant ⌘V.
    var field = InsertionField()
    var kind = FocusedFieldKind.unknown
    /// Élément actif à l'arrivée, avant qu'un champ probable soit choisi.
    private var focus = InsertionField()
    /// Lectures faites pendant la correction, encore valables.
    private var ahead: InsertionPreparation.Reading?
    /// App du début de la dictée.
    private var startPID: pid_t?
    private var choseField = false
    /// La dictée accordée à l'endroit où elle arrive.
    var joined = ""
    /// Frappes et clics comptés à l'envoi de ⌘V.
    var keystrokes = 0
    /// Le texte s'est montré dans ce champ.
    private var confirmed: InsertionField?
    /// Le même champ, lisible, est resté identique.
    private var unchanged = false
    /// Ce que le champ montre depuis ⌘V : le presse-papiers revient d'autant plus tôt que le collage s'y voit.
    private var seen = ClipboardHold.Field.unreadable

    init(text: String, context: DictationContext, turn: TextInserter.Turn, shouldProceed: @escaping @MainActor () -> Bool,
         didSendPaste: @escaping @MainActor () -> Void, system: InsertionSystem) {
        self.text = text
        self.context = context
        self.turn = turn
        self.shouldProceed = shouldProceed
        self.didSendPaste = didSendPaste
        self.system = system
    }

    func run() async -> InsertionStatus {
        turn.restoring = nil
        context.pasteIgnored = false
        do throws(Stop) {
            try await chooseTarget()
            try await readFocus()
            try await chooseProbableField()
            try await checkDestination()
            try await prepareText()
            let paste = try await send()
            await confirm(paste)
            return await conclude(paste)
        } catch {
            return error.status
        }
    }

    var wanted: Bool { shouldProceed() && !Task.isCancelled }

    private func checkWanted() throws(Stop) {
        guard wanted else { throw Stop(.cancelled) }
    }

    /// L'utilisateur n'a pas changé d'app depuis l'arrivée du texte.
    var stillThere: Bool {
        let now = system.frontmostPID()
        return now == front || now == pid
    }

    /// Et l'app visée a toujours le clavier : une question à macOS, posée seulement avant de juger ou d'écrire son champ.
    func keepsKeyboard() async -> Bool {
        guard stillThere else { return false }
        return await system.target() == pid
    }

    /// Dictée toujours attendue, et app visée toujours là.
    private func checkTarget() throws(Stop) {
        try checkWanted()
        guard stillThere else { throw Stop(.noTarget) }
    }

    // MARK: Cible

    /// Le texte va là où est l'utilisateur à la fin, comme on l'attend d'une dictée, même s'il a changé d'app ou tapé
    /// entre-temps. Seule une sélection réécrite sur consigne reste liée à son app (jamais de réécriture ailleurs).
    private func chooseTarget() async throws(Stop) {
        try checkWanted()
        guard system.trusted() else {
            // Ni ⌘V ni lecture du champ : le texte attend dans le presse-papiers.
            Self.log.notice("texte copié : aucun accès aux autres apps")
            system.clipboard.pasteboard.replace(with: text)
            throw Stop(.copied)
        }
        front = system.frontmostPID()
        let active = await system.target()
        guard let target = TextInserter.followsFocus(context) ? active : context.pid ?? active, active == target else {
            // Ne pas réactiver une ancienne app pendant que l'utilisateur écrit ailleurs.
            Self.log.notice("collage retenu : app cible plus au premier plan")
            throw Stop(.noTarget)
        }
        pid = target
        if target != front { Self.log.notice("clavier dans un panneau flottant : le texte y va") }
        bundle = system.bundleID(target)
        let started = Date()
        let held = await system.modifiersStillHeld(TextInserter.modifierReleaseLimit)
        try checkWanted()
        guard held == 0 else {
            Self.log.notice("collage retenu : touches \(TextInserter.modifierNames(held), privacy: .public) encore maintenues")
            context.heldModifiers = held
            await noteInputZone()
            throw Stop(.failed)
        }
        let waited = Date().timeIntervalSince(started)
        if waited > 0.3 {
            Self.log.notice("collage attendu \(Int(waited * 1_000), privacy: .public) ms : touches modificatrices relâchées")
        }
    }

    /// Pas de ⌘V : la zone de saisie est quand même repérée, pour que la carte « Texte prêt » ne la couvre pas.
    private func noteInputZone() async {
        InputZoneTracker.note(await system.locate(pid), pid: pid)
    }

    // MARK: Préparation

    private func readFocus() async throws(Stop) {
        ahead = await context.preparation?.reading(pid: pid)
        if let ahead, await Self.lightProbe(field: ahead.field, pid: pid, system: system) == .unchanged {
            focus = ahead.field
        } else {
            focus = await system.read(pid)
        }
        try checkTarget()
        startPID = context.pid
        if context.pid != pid {
            // L'historique et l'apprentissage doivent viser l'app réellement choisie, pas celle du démarrage.
            context.pid = pid
            context.bundleID = bundle
            context.appName = system.appName(pid)
        }
        guard !focus.refused else {
            // macOS 27.3, accès limité à quelques apps : ⌘V y serait ignoré sans que rien ne le dise.
            Self.log.notice("texte copié : aucun accès à cette app")
            system.clipboard.pasteboard.replace(with: text)
            throw Stop(.copied)
        }
        try use(focus)
    }

    /// Un champ de mot de passe est jugé ici, sur le champ lu au moment du collage : le curseur a pu quitter celui du
    /// début de la dictée.
    private func use(_ read: InsertionField) throws(Stop) {
        if TextInserter.refusesSecure(context: context, field: read) {
            TextInserter.logSecureRefusal(field: read, system: system, target: pid)
            throw Stop(.refusedSecure)
        }
        field = read
        kind = read.kind(bundleID: bundle)
    }

    /// Curseur hors d'un champ : le champ le plus probable de la fenêtre (zone de message, champ du début, dernier
    /// champ utilisé, sous le dernier clic). Focus illisible ou indécis : un éditeur caché l'a peut-être, il faut une
    /// preuve forte. Jamais si l'utilisateur tape depuis l'arrêt, ni pour une sélection, ni vers un mot de passe.
    /// Second essai : le ⌘V ignoré a prouvé que l'élément actif n'est pas un champ, quoi qu'il annonce.
    private func chooseProbableField() async throws(Stop) {
        guard kind != .text || turn.retrying else { return }
        if let reason = TextInserter.searchSkipReason(context: context, pid: pid, system: system) {
            Self.log.notice("champ probable : aucune recherche (\(reason, privacy: .public)) rôle=\(self.field.role ?? "aucun", privacy: .public) nature=\(String(describing: self.kind), privacy: .public) page_web=\(self.field.isWebPageFocus, privacy: .public)")
            return
        }
        guard let typing = context.probableInputKeys else { return }
        let candidate: ProbableInput.Target?
        if !turn.retrying, let ahead, let found = ahead.search, ahead.field.sameFocus(as: field) {
            candidate = found
        } else {
            candidate = await system.probableInput(outside: field, pid: pid, start: startPID == pid ? context.element : nil,
                                                   context: context, retrying: turn.retrying)
        }
        try checkTarget()
        guard typing == system.typingKeys() else {
            // L'utilisateur s'est mis à écrire pendant la recherche : le texte va avec le sien, sans champ choisi à sa place.
            let active = await system.read(pid)
            try checkTarget()
            return try use(active)
        }
        guard let candidate else { return }
        if await system.focusProbableInput(candidate, pid, typing) {
            choseField = true
            turn.choseField = true
            context.usedProbableInput = true
            let chosen = await system.read(pid)
            try checkTarget()
            try use(chosen)
        } else if candidate.native, candidate.empty {
            // Champ natif où le focus ne se place pas : sa valeur s'écrit directement, sans touche.
            let status = await system.fillProbableInput(candidate, text, pid, typing)
            guard status != .noTarget else { return }
            turn.choseField = true
            if status.delivered {
                context.usedProbableInput = true
                TextInserter.last = nil
                didSendPaste()
                if status == .inserted { system.remember(pid, bundle, candidate.element) }
            }
            throw Stop(status)
        }
    }

    /// Une page web peut traiter le collage elle-même (message redirigé vers sa zone de saisie) : ⌘V part quand même,
    /// même depuis la page ou un lien. S'il n'est jamais lu, le texte attend un champ (voir `TextInserter.insert`).
    private func checkDestination() async throws(Stop) {
        guard !choseField else { return }
        guard !turn.retrying else { throw Stop(.noTarget) }
        guard kind != .notText || field.isWebPageFocus else {
            Self.log.notice("collage retenu : aucun champ, rôle=\(self.field.role ?? "aucun", privacy: .public)")
            throw Stop(.noTarget)
        }
        if !field.isWebPageFocus, TextInserter.leftTextField(context: context, field: field, kind: kind, pid: pid) {
            Self.log.notice("collage retenu : le curseur a quitté le champ du début de la dictée")
            context.leftTextField = true
            await noteInputZone()
            throw Stop(.noTarget)
        }
    }

    private func prepareText() async throws(Stop) {
        // Ce que l'utilisateur avait copié : lu pendant la dictée, il est presque toujours déjà là.
        await system.clipboard.save()
        try checkTarget()
        let previous = TextInserter.previousMemory(pid: pid, element: field.element, keystrokes: system.keystrokes())
        let shown = previous.flatMap { $0.confirmed ? $0.text : nil }
        var before = SmartJoin.textBefore(read: field.before, previous: shown, previousConfirmed: shown != nil)
        let language = context.language.spoken(in: text)
        // La dictée précédente finit par un point que la correction prolonge : il part avant le collage.
        if SmartJoin.continuesPreviousPaste(text, before: before, previous: shown, language: language), let known = before,
           wanted, stillThere, await system.deleteBackward(pid) {
            before = String(known.dropLast())
            try await followDeletion()
        }
        // Champ illisible juste après une autre dictée : une espace les sépare, mais la casse et le point restent, rien ne
        // prouvant ce qui précède le curseur.
        joined = SmartJoin.adjust(SmartJoin.fit(text, before: before, after: field.after, language: language), before: before ?? previous?.text)
        if inTerminal { joined = TerminalText.pasted(joined) }
    }

    /// Une fin de ligne y lance une commande.
    var inTerminal: Bool {
        TerminalText.isTerminal(bundleID: bundle) || field.isWebTerminal
    }

    /// Attend de voir le point disparaître : le champ sans lui devient la référence. Comparé à celui d'avant, un ⌘V ignoré
    /// passerait pour un texte arrivé. Un champ illisible n'a rien à montrer, et reçoit les deux touches dans l'ordre.
    private func followDeletion() async throws(Stop) {
        guard field.value != nil else { return }
        let deadline = Date().addingTimeInterval(TextInserter.fieldReadLimit)
        var poll = ConfirmationPoll()
        repeat {
            let now = await system.read(pid)
            try checkTarget()
            if now.isSecure || (now.value != nil && now.value != field.value) {
                try use(now)
                return
            }
        } while await poll.wait(until: { deadline })
    }

    // MARK: Envoi

    /// Un ⌘V parti : la dictée au presse-papiers, et ce qui l'en retire.
    struct Paste {
        let transaction: PasteboardTransaction
        /// Vrai si personne n'a lu la dictée avant qu'elle soit retirée.
        let restoring: Task<Bool, Never>
        let sentAt: Date
    }

    private func send() async throws(Stop) -> Paste {
        keystrokes = system.keystrokes()
        turn.keystrokes = keystrokes
        guard let transaction = system.clipboard.lend(joined) else {
            Self.log.notice("collage impossible : presse-papiers non modifiable")
            throw Stop(.failed)
        }
        guard wanted, stillThere, await system.postPaste(pid) else {
            transaction.restoreIfUnchanged()
            try checkTarget()
            throw Stop(.failed)
        }
        didSendPaste()
        seen = field.value == nil ? .unreadable : .unchanged
        let sentAt = Date()
        // Où écrit l'utilisateur : lu après l'envoi, sans retarder le texte ni l'apparition de la bulle.
        Task { @MainActor in await self.noteInputZone() }
        return Paste(transaction: transaction, restoring: returnClipboard(transaction, sentAt: sentAt), sentAt: sentAt)
    }

    /// Garde la dictée au presse-papiers tant que l'app visée peut encore la lire (`ClipboardHold`), puis rend ce que
    /// l'utilisateur avait copié. Vrai si personne ne l'a lue.
    private func returnClipboard(_ transaction: PasteboardTransaction, sentAt: Date) -> Task<Bool, Never> {
        let hold = system.clipboardHold
        return Task { @MainActor in
            while transaction.stillOwnsContents {
                let left = hold.remaining(elapsed: Date().timeIntervalSince(sentAt),
                                          sinceRead: transaction.readAt.map { Date().timeIntervalSince($0) }, field: self.seen)
                guard left > 0 else { break }
                try? await Task.sleep(nanoseconds: UInt64(max(0.001, min(left, 0.05)) * 1_000_000_000))
            }
            if transaction.wasRead { transaction.restoreIfUnchanged() } else { transaction.withdraw(for: hold.late) }
            return transaction.wasIgnored
        }
    }

    // MARK: Confirmation

    private enum Observation {
        case confirmed(InsertionField)
        case unchanged
        /// Le champ a changé sans montrer le texte, ou ne se lit pas.
        case unclear
        /// App quittée, champ de mot de passe, ou frappe après la lecture du presse-papiers : plus rien à prouver.
        case over
    }

    /// Le texte est-il dans le champ ? Relecture immédiate, puis de plus en plus espacée. App qui a lu la dictée et dont
    /// le champ paraît identique : son accessibilité peut être en retard, l'attente va jusqu'à `lateConfirmationLimit`.
    private func confirm(_ paste: Paste) async {
        let deadline = paste.sentAt.addingTimeInterval(system.confirmationLimit)
        let lateDeadline = paste.sentAt.addingTimeInterval(max(system.confirmationLimit, system.lateConfirmationLimit))
        var skippedFullRead = false
        var poll = ConfirmationPoll()
        repeat {
            switch await observe(paste, skippedFullRead: &skippedFullRead) {
            case .confirmed(let after):
                confirmed = after
                return
            case .over:
                unchanged = false
                seen = .unreadable
                return
            case .unchanged:
                unchanged = true
            case .unclear:
                unchanged = false
            }
        } while await poll.wait(until: { self.unchanged && paste.transaction.wasRead ? lateDeadline : deadline })
        // Si toutes les vérifications rapides ont conclu à l'absence de changement, lire le texte une dernière fois
        // avant d'échouer (couvre une modification de même longueur avec curseur revenu au même point).
        guard skippedFullRead, !actedAfterRead(paste), stillThere else {
            if actedAfterRead(paste) { unchanged = false }
            return
        }
        switch await readBack(paste) {
        case .confirmed(let after): confirmed = after
        case .unchanged: unchanged = !actedAfterRead(paste)
        case .unclear, .over: unchanged = false
        }
    }

    /// L'app a lu le presse-papiers et l'utilisateur a déjà agi (ex. Entrée pour envoyer, ce qui vide le champ).
    private func actedAfterRead(_ paste: Paste) -> Bool {
        paste.transaction.wasRead && system.keystrokes() != keystrokes
    }

    private func observe(_ paste: Paste, skippedFullRead: inout Bool) async -> Observation {
        // App quittée avant la fin de la relecture : un instantané antérieur ne prouve pas un échec.
        guard stillThere, !actedAfterRead(paste) else { return .over }
        let observation: Observation
        switch await Self.lightProbe(field: field, pid: pid, system: system) {
        case .secure: return .over
        case .unchanged:
            skippedFullRead = true
            observation = .unchanged
        case .changed, nil:
            skippedFullRead = false
            observation = await readBack(paste)
        }
        if case .confirmed = observation { return observation }
        return actedAfterRead(paste) ? .over : observation
    }

    private func readBack(_ paste: Paste) async -> Observation {
        let after = await system.read(pid)
        guard !after.isSecure else { return .over }
        if Self.shows(joined, in: after, from: field) {
            seen = .changed
            return .confirmed(after)
        }
        // Un composant web peut recréer son nœud après input : le focus est relu à chaque fois.
        guard field.sameElement(as: after), field.value != nil, after.value == field.value else {
            seen = after.value == nil ? .unreadable : .changed
            return .unclear
        }
        let selectionMoved = paste.transaction.wasRead && field.selection != nil && after.selection != nil
            && after.selection != field.selection
        return selectionMoved ? .unclear : .unchanged
    }

    static func shows(_ inserted: String, in after: InsertionField, from field: InsertionField) -> Bool {
        let sameTarget = field.sameElement(as: after)
        return field.confirmsReplacement(in: after, inserted: inserted) ||
            ((sameTarget || field.element == nil) && InsertionCheck.confirms(before: field.value, after: after.value, inserted: inserted)) ||
            (sameTarget && InsertionCheck.confirmsBeforeCursor(before: field.before, after: after.before, inserted: inserted))
    }

    /// Nombre de caractères et sélection seulement : relire tout un long texte à chaque tour coûterait cher.
    static func lightProbe(field: InsertionField, pid: pid_t, system: InsertionSystem) async -> InsertionConfirmationProbe? {
        if let customProbe = system.probeConfirmation {
            return await customProbe(pid, field)
        }
        guard !system.hasCustomRead, let element = field.element, field.value != nil,
              let count = field.characterCount else { return nil }
        return await InsertionField.probeConfirmation(
            pid: pid, previousElement: element, previousCharacterCount: count,
            previousSelection: field.selection, within: TextInserter.fieldReadLimit
        )
    }

    // MARK: Bilan

    private func conclude(_ paste: Paste) async -> InsertionStatus {
        // Un panneau ouvert au moment de ⌘V a pris le texte à la place du champ relu : resté identique, celui-ci ne prouve
        // aucun échec, et le texte ne doit pas s'y écrire en plus.
        if unchanged { unchanged = await keepsKeyboard() }
        // Même champ, toujours lisible et inchangé une seconde après ⌘V : le texte n'est pas arrivé.
        var status: InsertionStatus = confirmed != nil ? .inserted : unchanged ? .failed : .pasteSent
        // Un champ illisible (apps Electron, éditeurs dessinés) ne prouve rien : si quelqu'un a lu la dictée, elle est
        // considérée comme collée, sans alerte. Jamais lue de toute l'attente, elle n'est nulle part : la carte la garde.
        if status == .pasteSent, !paste.transaction.wasRead, await paste.restoring.value { status = .failed }
        if confirmed == nil {
            Self.log.notice("collage non confirmé : champ_inchangé=\(self.unchanged, privacy: .public) statut=\(status.rawValue, privacy: .public) rôle=\(self.field.role ?? "aucun", privacy: .public) nature=\(String(describing: self.focus.kind(bundleID: self.bundle)), privacy: .public) conteneur_web=\(self.focus.isWebContainer, privacy: .public) page_web=\(self.focus.isWebPageFocus, privacy: .public) champ_choisi=\(self.choseField, privacy: .public) presse-papiers_lu=\(paste.transaction.wasRead, privacy: .public)")
        }
        // Rien n'a été écrit autrement que par ⌘V : s'il n'est jamais lu, le texte peut encore partir sans doublon.
        var onlyPasted = true
        if confirmed == nil, unchanged, kind == .text, wanted {
            switch await writeDirectly(paste.transaction) {
            case .written, .arrivedLate:
                confirmed = field
                status = .inserted
            case .notEditable:
                break
            case .changedLate:
                onlyPasted = false
                // L'app a lu la dictée et son champ a bougé, sans que le texte s'y reconnaisse tel quel (mise en forme
                // de l'éditeur) : rien ne prouve un échec. Sans lecture du presse-papiers, l'échec reste signalé.
                if paste.transaction.wasRead { status = .pasteSent }
            case .notWritten:
                onlyPasted = false
            }
        }
        if status == .failed, onlyPasted, !paste.transaction.wasRead, await paste.restoring.value {
            context.pasteIgnored = true
        }
        if status == .failed {
            // La carte « Texte prêt » s'écarte du champ tel qu'il est maintenant : il a pu grandir depuis ⌘V.
            await noteInputZone()
        }
        let arrived = confirmed != nil || (status == .pasteSent && paste.transaction.wasRead)
        TextInserter.last = !arrived ? nil : TextInserter.Memory(
            pid: pid, element: (confirmed ?? field).element, text: joined, keystrokes: keystrokes, at: Date(),
            confirmed: confirmed != nil
        )
        if confirmed != nil {
            // Champ confirmé : il compte pour les prochaines dictées finies sans curseur dans un champ.
            if context.probableInputKeys != nil { system.remember(pid, bundle, field.element) }
            paste.transaction.restoreIfUnchanged()
        } else {
            turn.restoring = paste.restoring
        }
        return status
    }
}

/// Attente entre deux relectures du champ : courte d'abord, une insertion déjà visible n'attend aucun minuteur.
@MainActor
struct ConfirmationPoll {
    private static let intervals = [0.02, 0.04, 0.08, 0.15]
    private var index = 0

    /// Faux quand le délai est passé. Une dernière lecture a toujours lieu à son terme.
    mutating func wait(until deadline: () -> Date) async -> Bool {
        let remaining = deadline().timeIntervalSinceNow
        guard remaining > 0 else { return false }
        let interval = Self.intervals[min(index, Self.intervals.count - 1)]
        index += 1
        try? await Task.sleep(nanoseconds: UInt64(max(1, min(remaining, interval) * 1_000_000_000)))
        return remaining <= interval || Date() < deadline()
    }
}
