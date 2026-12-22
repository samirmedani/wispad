import AppKit
import ApplicationServices
import WispadCore

extension InsertionAttempt {
    /// Issue de l'écriture de secours.
    enum BackupWrite: Equatable {
        /// Le texte est arrivé par l'accessibilité ou la frappe.
        case written
        /// Le collage est arrivé tard dans le champ, juste avant l'écriture de secours : rien n'a été écrit en plus.
        case arrivedLate
        /// Le champ a changé depuis ⌘V sans que le texte s'y reconnaisse : rien n'a été écrit.
        case changedLate
        /// Rien n'a été tenté : l'élément ne se déclare pas modifiable, ou un terminal lancerait chaque ligne tapée.
        case notEditable
        /// Rien n'a été écrit (focus ou app changés, frappe, écriture sans effet).
        case notWritten
    }

    /// ⌘V envoyé, et le champ lisible est resté identique : l'app n'a pas pris le collage (page qui intercepte le
    /// collage ou le raccourci, ⌘V perdu). Le 5 novembre 2026, deux dictées dans un champ de Chrome finissaient ainsi en
    /// « Texte prêt ». Le texte est écrit une seule fois dans ce même champ, autrement : remplacement de la sélection
    /// par l'accessibilité si le champ l'accepte, sinon frappe des caractères. Jamais si l'utilisateur a tapé depuis, si
    /// le focus ou l'app a changé, si le champ a bougé, est sécurisé ou ne se déclare pas modifiable. Un collage arrivé
    /// tard (le champ contient maintenant le texte) compte comme écrit, sans seconde écriture.
    func writeDirectly(_ paste: PasteboardTransaction) async -> BackupWrite {
        guard let element = field.element, !field.isSecure, !joined.isEmpty else { return .notWritten }
        if inTerminal, joined.contains(where: \.isNewline) { return .notEditable }
        guard await system.editable(element) else { return .notEditable }
        // Une page figée traitera peut-être ce ⌘V après l'écriture : il ne doit plus rien trouver à coller, ni la
        // dictée une seconde fois, ni ce que l'utilisateur avait copié.
        let pasteRead = paste.wasRead
        paste.withdraw(for: system.clipboardHold.late)
        /// Lue à l'instant où elle partait : le collage arrive peut-être.
        func untouched() async -> BackupWrite? {
            if let stop = await changed() { return stop }
            return paste.wasRead == pasteRead ? nil : .changedLate
        }
        if let stop = await untouched() {
            if stop == .arrivedLate {
                Self.log.notice("collage arrivé tard (presse-papiers lu : \(pasteRead, privacy: .public)) : aucune écriture de secours")
            }
            return stop
        }
        if await system.replaceSelection(element, joined), await showsWrite(within: 0.3) {
            Self.log.notice("collage ignoré par l'app (presse-papiers lu : \(pasteRead, privacy: .public)) : écrit par l'accessibilité")
            return .written
        }
        // L'accessibilité n'a rien changé (ou le champ la refuse) : frappe, si rien n'a bougé entre-temps.
        if let stop = await untouched() { return stop == .arrivedLate ? .arrivedLate : .notWritten }
        guard await type(), await showsWrite(within: system.confirmationLimit) else {
            Self.log.notice("collage ignoré par l'app (presse-papiers lu : \(pasteRead, privacy: .public)) : écriture de secours interrompue ou sans effet")
            return .notWritten
        }
        Self.log.notice("collage ignoré par l'app (presse-papiers lu : \(pasteRead, privacy: .public)) : écrit par la frappe")
        return .written
    }

    /// Tape le texte par parties. Entre deux, l'utilisateur a pu écrire, cliquer ou changer d'app : la suite irait ailleurs.
    /// Une app trop occupée pour dire quel champ est actif n'arrête rien.
    private func type() async -> Bool {
        for (index, part) in TextInserter.typingParts(joined).enumerated() {
            if index > 0 {
                guard await keepsKeyboard() else { return false }
                let now = await system.read(pid)
                guard wanted, system.keystrokes() == keystrokes, now.element == nil || field.sameElement(as: now)
                else { return false }
            }
            guard await system.typeText(part) else { return false }
        }
        return true
    }

    /// Dernière vérification juste avant d'écrire : même app, même champ, toujours identique, aucune frappe. Nil si
    /// c'est le cas. Champ changé : le collage est peut-être arrivé tard, et rien ne doit s'écrire en double.
    private func changed() async -> BackupWrite? {
        guard await keepsKeyboard() else { return .notWritten }
        let now = await system.read(pid)
        guard wanted, system.keystrokes() == keystrokes, stillThere, !now.isSecure, field.sameElement(as: now)
        else { return .notWritten }
        guard now.value != field.value else { return nil }
        let arrived = field.confirmsReplacement(in: now, inserted: joined) ||
            InsertionCheck.confirms(before: field.value, after: now.value, inserted: joined)
        return arrived ? .arrivedLate : .changedLate
    }

    /// Le texte écrit autrement se montre-t-il dans le champ ?
    private func showsWrite(within seconds: Double) async -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        var skippedFullRead = false
        var poll = ConfirmationPoll()
        repeat {
            guard stillThere else { return false }
            switch await Self.lightProbe(field: field, pid: pid, system: system) {
            case .secure: return false
            case .unchanged: skippedFullRead = true
            case .changed, nil:
                skippedFullRead = false
                if let shown = await writeShown() { return shown }
            }
        } while await poll.wait(until: { deadline })
        guard skippedFullRead, stillThere else { return false }
        return await writeShown() ?? false
    }

    /// Vrai si le texte y est, faux sur un champ de mot de passe, nil sinon.
    private func writeShown() async -> Bool? {
        let after = await system.read(pid)
        guard !after.isSecure else { return false }
        let shown = field.confirmsReplacement(in: after, inserted: joined) ||
            (field.sameElement(as: after) && InsertionCheck.confirms(before: field.value, after: after.value, inserted: joined))
        return shown ? true : nil
    }
}
