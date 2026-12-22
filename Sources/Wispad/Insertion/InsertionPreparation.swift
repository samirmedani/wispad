import AppKit
import WispadCore

/// Ce que le collage lit d'avance : ce que l'utilisateur a copié, pendant qu'il parle ; le champ actif et, si le curseur
/// n'est dans aucun champ, le plus probable, pendant la correction. Le texte prêt, seul ce qui a pu changer est relu.
@MainActor
final class InsertionPreparation {
    struct Reading {
        let pid: pid_t
        let field: InsertionField
        /// Résultat de la recherche d'un champ, si elle a eu lieu.
        var search: ProbableInput.Target??
    }

    private let system: InsertionSystem
    private var reading: Task<Reading?, Never>?
    /// Frappes et clics au moment de la lecture : un de plus, et le curseur a pu bouger.
    private var inputs = 0

    /// Au début de la dictée.
    init(system: InsertionSystem = InsertionSystem()) {
        self.system = system
        system.clipboard.prepare()
    }

    /// À l'arrêt de la dictée.
    func start(_ context: DictationContext) {
        system.clipboard.prepare()
        inputs = system.keystrokes()
        reading = Task { [system] in
            guard system.trusted(), let pid = await system.target() else { return nil }
            var reading = Reading(pid: pid, field: await system.read(pid))
            if reading.field.kind(bundleID: system.bundleID(pid)) != .text,
               TextInserter.searchSkipReason(context: context, pid: pid, system: system) == nil {
                let start = context.pid == pid ? context.element : nil
                reading.search = .some(await system.probableInput(outside: reading.field, pid: pid, start: start, context: context))
            }
            return reading
        }
    }

    /// Ce qui a été lu dans cette app, si l'utilisateur n'a rien tapé ni cliqué depuis. Encore en cours, la lecture est
    /// attendue : elle finit avant une neuve.
    func reading(pid: pid_t) async -> Reading? {
        guard inputs == system.keystrokes(), let reading = await reading?.value, reading.pid == pid,
              inputs == system.keystrokes() else { return nil }
        return reading
    }
}

extension InsertionSystem {
    /// Champ le plus probable quand le curseur n'est dans aucun champ : la même recherche pendant la correction et au moment
    /// de coller. `start` : champ du début de la dictée, dans cette app. `retrying` : l'élément actif vient d'ignorer ⌘V, ce
    /// n'est pas un champ, quoi qu'il annonce.
    func probableInput(outside field: InsertionField, pid: pid_t, start: AXUIElement?, context: DictationContext,
                       retrying: Bool = false) async -> ProbableInput.Target? {
        let bundle = bundleID(pid)
        return await findProbableInput(ProbableInput.Request(
            pid: pid, bundleID: bundle, focus: field.element, start: start,
            click: click(context.startedAt), pointer: pointer(),
            strict: field.kind(bundleID: bundle) == .unknown && !retrying, outsideField: field.isWebContainer || retrying
        ))
    }
}
