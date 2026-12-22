import Foundation
import Observation
import WispadCore

/// Ce que montre le journal : toutes les dictées par jour ou, pendant une recherche, celles qui répondent. La recherche
/// tourne hors du fil principal et une nouvelle frappe annule la précédente.
@MainActor
@Observable
final class DictationsFeed {
    var query = ""
    /// Recherche appliquée, avec ses résultats ; nil sans recherche.
    private(set) var found: (query: String, days: [DayGroup])?

    static let pause: Duration = .milliseconds(140)

    var needle: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    func days(_ model: AppModel) -> [DayGroup] {
        guard !needle.isEmpty, let found else { return model.historyDays() }
        return found.days
    }

    /// À relancer à chaque frappe et à chaque changement de l'historique.
    func refresh(_ model: AppModel) async {
        let needle = needle
        guard !needle.isEmpty else {
            found = nil
            return
        }
        // La première lettre attend la suite du mot ; un historique qui change met à jour tout de suite.
        if found?.query != needle {
            try? await Task.sleep(for: Self.pause)
            guard !Task.isCancelled else { return }
        }
        let history = model.history
        let search = Task.detached(priority: .userInitiated) { () -> [DayGroup]? in
            var matches: [DictationRecord] = []
            for (index, record) in history.enumerated() {
                if index.isMultiple(of: 64), Task.isCancelled { return nil }
                if record.matches(search: needle) { matches.append(record) }
            }
            return DayGroup.make(matches)
        }
        let days = await withTaskCancellationHandler { await search.value } onCancel: { search.cancel() }
        guard !Task.isCancelled, let days else { return }
        found = (needle, days)
    }
}
