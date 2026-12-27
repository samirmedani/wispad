import Foundation
import WispadCore

/// Dictionnaire : mots ajoutés à la main, mots appris, suggestions.
extension AppModel {
    func reloadDictionary() {
        do { dictionary = try store.dictionary() } catch { Self.storageLog.error("lecture du dictionnaire impossible") }
    }

    /// Mots que ce Mac avait appris à tort quand la personne écrivait à la suite de sa dictée (« avant » → « avant mdr ») : retirés
    /// au lancement. Un mot ajouté à la main, ou retenu par un service, ne bouge pas.
    func dropMistakenTerms() {
        for entry in dictionary where entry.origin.judge?.kind == .thisMac && entry.source == .fieldCorrection {
            if let heard = entry.heard, CorrectionLearner.isAddition(entry.term, to: heard) { deleteTerm(entry) }
        }
    }

    /// Résultat d'un ajout à la main, pour que l'écran montre l'entrée concernée et dise ce qui s'est passé.
    enum TermAddition: Equatable {
        case added(id: String)
        /// Le terme y était à la casse près : la nouvelle écriture remplace l'ancienne.
        case respelled(id: String, from: String)
        /// Le terme y était déjà, écrit pareil.
        case alreadyPresent(id: String)

        var id: String {
            switch self {
            case .added(let id), .respelled(let id, _), .alreadyPresent(let id): return id
            }
        }
    }

    /// Ajout à la main dans l'écran Dictionnaire : le mot est noté « ajouté par toi ». Un terme déjà présent à la
    /// casse près n'est jamais ignoré en silence : une autre écriture remplace l'ancienne, la même est signalée.
    @discardableResult
    func addTerm(_ term: String) -> TermAddition? {
        let cleaned = term.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return nil }
        if let existing = dictionary.first(where: { $0.term.caseInsensitiveCompare(cleaned) == .orderedSame }) {
            if existing.term == cleaned { return .alreadyPresent(id: existing.id) }
            return renameTerm(existing, to: cleaned) ? .respelled(id: existing.id, from: existing.term) : .alreadyPresent(id: existing.id)
        }
        persist("ajout au dictionnaire") { try store.addTerm(cleaned, origin: .user) }
        reloadDictionary()
        sync.scheduleSyncIfEnabled(model: self)
        return dictionary.first { $0.term.caseInsensitiveCompare(cleaned) == .orderedSame }.map { .added(id: $0.id) }
    }

    /// Ajoute une liste d'un coup ; rend le nombre de mots nouveaux.
    @discardableResult
    func addTerms(_ terms: [String]) -> Int {
        var known = Set(dictionary.map { $0.term.lowercased() })
        var added = 0
        for term in terms {
            let word = term.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !word.isEmpty, known.insert(word.lowercased()).inserted else { continue }
            if persist("import au dictionnaire", { try store.addTerm(word, origin: .user) }) { added += 1 }
        }
        if added > 0 {
            reloadDictionary()
            sync.scheduleSyncIfEnabled(model: self)
        }
        return added
    }

    /// Nouvelle écriture d'une entrée, origine et date gardées. false : vide, ou déjà prise par une autre entrée.
    @discardableResult
    func renameTerm(_ entry: DictionaryEntry, to term: String) -> Bool {
        let cleaned = term.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return false }
        guard cleaned != entry.term else { return true }
        var renamed = false
        persist("modification d'un mot") { renamed = try store.renameTerm(id: entry.id, to: cleaned) }
        if renamed {
            reloadDictionary()
            sync.scheduleSyncIfEnabled(model: self)
        }
        return renamed
    }

    func deleteTerm(_ entry: DictionaryEntry) {
        guard confirmDeletion("retrait du dictionnaire", { try store.deleteTerm(id: entry.id) }) else { return }
        recentlyLearned.removeAll { $0.caseInsensitiveCompare(entry.term) == .orderedSame }
        dictionary.removeAll { $0.id == entry.id }
        finishDeletion(of: entry.createdAt)
        sync.scheduleSyncIfEnabled(model: self)
    }

    /// Retire un mot par son nom (menu de la barre : mot appris à tort).
    func removeTerm(named term: String) {
        guard let entry = dictionary.first(where: { $0.term.caseInsensitiveCompare(term) == .orderedSame }) else { return }
        deleteTerm(entry)
    }

    /// Mots corrigés à la main juste après une dictée : un juge décide lesquels méritent le dictionnaire, pour qu'une retouche
    /// sans intérêt (mot courant, faute de frappe) n'y entre pas.
    func considerLearning(_ candidates: [CorrectionLearner.Candidate], dictated: String, speech: SpeechRequest, traceID: String? = nil) {
        guard !candidates.isEmpty else { return }
        enqueueLearning { model, refused in
            var seen = Set<String>()
            let fresh = candidates.filter { candidate in
                let term = candidate.corrected.trimmingCharacters(in: .whitespacesAndNewlines)
                return !term.isEmpty && seen.insert(term.lowercased()).inserted
                    && !model.dictionary.contains { $0.term.caseInsensitiveCompare(term) == .orderedSame }
                    && !refused.contains { $0.caseInsensitiveCompare(term) == .orderedSame }
            }
            await model.judge(fresh, dictated: dictated, speech: speech, traceID: traceID, source: .fieldCorrection)
        }
    }

    /// Noms que la relecture vient de réparer (« revenu quatre » → « RevenueCat ») : ceux qu'elle avait déjà réparés
    /// dans une autre dictée récente passent par le même juge que les mots corrigés à la main, puis sont appris.
    /// L'analyse de l'historique tourne hors du fil principal ; seules les nouvelles dictées sont analysées.
    func considerRepeatedFixes(raw: String, final: String, dictationID: String, speech: SpeechRequest, traceID: String? = nil) {
        // Sans relecture, personne n'a réparé de nom : l'écart n'est que de la mise en forme.
        guard raw != final, settings.cleanupEnabled else { return }
        enqueueLearning { model, refused in
            let recent = model.recentDictations(), known = model.insightFixes
            // Même une longue dictée s'analyse hors du fil principal : la bulle ne doit pas saccader.
            let (index, fixes) = await Task.detached(priority: .utility) {
                let index = DictionaryInsights.fixIndex(recent, known: known)
                return (index, index[dictationID] ?? DictionaryInsights.fixes(raw: raw, final: final))
            }.value
            guard !Task.isCancelled else { return }
            model.insightFixes = index
            let ready = DictionaryInsights.learnable(fixes, currentID: dictationID, recent: recent, fixes: index,
                                                     dictionary: model.dictionary, refused: refused)
            await model.judge(model.notJudgedOut(ready), dictated: raw, speech: speech, traceID: traceID, source: .repeatedFix)
        }
    }

    /// Noms de la dictée qui vient de finir écrits de plusieurs façons dans les dictées récentes (« Testflight » puis
    /// « TestFlight ») : la graphie marquée passe par le même juge, puis est apprise, comme un nom réparé. L'analyse,
    /// limitée aux dictées qui contiennent ces noms, tourne hors du fil principal.
    func considerSpellings(final: String, dictationID: String, speech: SpeechRequest, traceID: String? = nil) {
        guard !final.isEmpty else { return }
        enqueueLearning { model, refused in
            var recent = model.recentDictations()
            if !recent.contains(where: { $0.id == dictationID }) {
                recent.append(DictionaryInsights.Dictation(id: dictationID, date: Date(), raw: final, final: final))
            }
            let entries = model.dictionary
            let found = await Task.detached(priority: .utility) { [recent] in
                DictionaryInsights.learnableSpellings(final: final, recent: recent, dictionary: entries, refused: refused)
            }.value
            await model.judge(model.notJudgedOut(found), dictated: final, speech: speech, traceID: traceID, source: .spelling)
        }
    }

    /// Un jugement après l'autre : le précédent a pu ajouter ou refuser un mot pendant l'attente.
    private func enqueueLearning(_ work: @escaping @MainActor (AppModel, _ refused: [String]) async -> Void) {
        guard settings.learnCorrections else { return }
        let previous = learning
        learning = Task {
            await previous?.value
            guard !Task.isCancelled, settings.learnCorrections, let refused = try? store.refusedTerms() else { return }
            await work(self, refused)
        }
    }

    private func recentDictations() -> [DictionaryInsights.Dictation] {
        let cutoff = Date().addingTimeInterval(-DictionaryInsights.window)
        return history.compactMap { record in
            guard record.createdAt >= cutoff, !record.finalText.isEmpty else { return nil }
            return DictionaryInsights.Dictation(record)
        }
    }

    private func notJudgedOut(_ fixes: [DictionaryInsights.Fix]) -> [CorrectionLearner.Candidate] {
        fixes.filter { !judgedOut.contains(DictionaryInsights.key($0.written)) }.prefix(CorrectionLearner.maxTermsPerDictation)
            .map { CorrectionLearner.Candidate(heard: $0.heard, corrected: $0.written) }
    }

    /// Le service de relecture juge s'il relit déjà les dictées ; sinon ce Mac tranche, et rien ne part en ligne pour un mot.
    private func judge(_ candidates: [CorrectionLearner.Candidate], dictated: String, speech: SpeechRequest, traceID: String?,
                       source: DictionarySource) async {
        guard !candidates.isEmpty, !Task.isCancelled, settings.learnCorrections else { return }
        let judgement = await dependencies.judgeTerms(candidates, dictated, settings.cleanupEnabled ? speech : nil)
        for usage in judgement.usages { recordUsage(usage) }
        if let traceID, !judgement.usages.isEmpty,
           (try? store.appendTraceCalls(id: traceID, calls: judgement.usages.map(DictationAPICall.init))) != nil {
            traceRevision += 1
        }
        guard !Task.isCancelled, settings.learnCorrections else { return }
        // Une réponse ne peut introduire un terme qui n'avait pas été proposé.
        let kept = judgement.kept.filter { kept in candidates.contains { $0.corrected == kept.term } }
        // Un nom réparé ou écrit de plusieurs façons revient à chaque dictée : son refus vaut jusqu'au prochain lancement. Un mot
        // corrigé à la main, lui, est rejugé à chaque correction.
        if judgement.isSettled, source != .fieldCorrection {
            judgedOut.formUnion(candidates.map(\.corrected).filter { term in !kept.contains { $0.term == term } }.map(DictionaryInsights.key))
        }
        learn(kept, source: source, candidates: candidates)
    }

    /// Mots retenus après une dictée, ajoutés au dictionnaire avec le juge qui les a retenus, ce qui avait été
    /// entendu (`candidates`) et d'où ils viennent.
    func learn(_ terms: [LearnedTerm], source: DictionarySource = .fieldCorrection, candidates: [CorrectionLearner.Candidate] = []) {
        guard settings.learnCorrections, let refused = try? store.refusedTerms() else { return }
        var known = Set(dictionary.map { $0.term.lowercased() })
        var added: [String] = []
        for learned in terms {
            let term = learned.term.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !term.isEmpty, !known.contains(term.lowercased()),
                  !refused.contains(where: { $0.caseInsensitiveCompare(term) == .orderedSame }) else { continue }
            let heard = candidates.first { $0.corrected == learned.term }?.heard
            if persist("ajout au dictionnaire", { try store.addTerm(term, origin: .learned(learned.judge), heard: heard, source: source) }) {
                known.insert(term.lowercased())
                added.append(term)
            }
        }
        guard !added.isEmpty else { return }
        recentlyLearned = Array((added.reversed() + recentlyLearned.filter { !added.contains($0) }).prefix(5))
        reloadDictionary()
        sync.scheduleSyncIfEnabled(model: self)
        coordinator.notifyLearned(added)
    }

    /// Non dans la bulle : le mot sort du dictionnaire et ne sera plus proposé.
    func refuseLearnedTerm(_ term: String) {
        removeTerm(named: term)
        guard !dictionary.contains(where: { $0.term.caseInsensitiveCompare(term) == .orderedSame }) else { return }
        persist("refus d'un mot") { try store.rememberRefusal(term) }
        insightsInputsRevision &+= 1
        sync.scheduleSyncIfEnabled(model: self)
    }

    /// Compte, hors du fil principal, les dictées récentes où revient chaque mot : une fois par heure au plus, ou quand le
    /// dictionnaire change (`now`). Sous la limite, tous les mots partent et il n'y a rien à compter.
    func refreshTermScores(now isUrgent: Bool = false) {
        guard dictionary.count > DictionaryChoice.limit else {
            termScoresTask?.cancel()
            termScores = [:]
            return
        }
        guard isUrgent || Date().timeIntervalSince(termScoresDate) > 3_600 else { return }
        // L'historique arrive après le dictionnaire au lancement : son arrivée relance le compte.
        termScoresDate = history.isEmpty ? .distantPast : Date()
        termScoresTask?.cancel()
        let entries = dictionary, start = Date().addingTimeInterval(-DictionaryInsights.window)
        let texts = history.filter { $0.createdAt >= start }.map(\.finalText)
        termScoresTask = Task {
            let scores = await Task.detached(priority: .utility) {
                DictionaryChoice.scores(for: entries, usage: DictionaryInsights.usage(of: entries, in: texts))
            }.value
            if !Task.isCancelled { termScores = scores }
        }
    }

    /// Recalcule suggestions et usage hors du fil principal ; un calcul en cours est abandonné au profit du nouveau.
    func refreshDictionaryInsights() {
        guard insightsRequestedRevision != insightsInputsRevision else { return }
        insightsRequestedRevision = insightsInputsRevision
        insightsTask?.cancel()
        let dictations = history.map(DictionaryInsights.Dictation.init)
        let entries = dictionary
        let refused = (try? store.refusedTerms()) ?? []
        let known = insightFixes
        insightsTask = Task {
            let result = await Task.detached(priority: .utility) {
                DictionaryInsights.analyze(dictations, dictionary: entries, refused: refused, known: known)
            }.value
            guard !Task.isCancelled else { return }
            insightFixes = result.fixes
            if dictionaryInsights != result.report { dictionaryInsights = result.report }
        }
    }

    /// « Tout ajouter » : chaque suggestion est acceptée, comme un clic sur son bouton.
    func acceptAllSuggestions() {
        for suggestion in dictionaryInsights.suggestions { acceptSuggestion(suggestion) }
    }

    /// « Ajouter » ou « Corriger » sur une suggestion : le terme entre au dictionnaire comme ajouté par toi, ou
    /// l'entrée prend la nouvelle écriture.
    func acceptSuggestion(_ suggestion: DictionaryInsights.Suggestion) {
        switch suggestion.reason {
        case .respell(let entryID, _, _, _):
            guard let entry = dictionary.first(where: { $0.id == entryID }) else { return }
            _ = renameTerm(entry, to: suggestion.term)
        case .repeatedFix(let heard, _):
            persist("ajout au dictionnaire") {
                try store.addTerm(suggestion.term, origin: .user, heard: heard.first, source: .suggestion)
            }
            reloadDictionary()
            sync.scheduleSyncIfEnabled(model: self)
        case .spellings:
            persist("ajout au dictionnaire") { try store.addTerm(suggestion.term, origin: .user, source: .suggestion) }
            reloadDictionary()
            sync.scheduleSyncIfEnabled(model: self)
        }
        dictionaryInsights.suggestions.removeAll { $0.id == suggestion.id }
    }

    /// « Ignorer » : le terme proposé est refusé, comme « Non » dans la bulle ; il ne sera ni reproposé ni appris.
    func ignoreSuggestion(_ suggestion: DictionaryInsights.Suggestion) {
        persist("refus d'une suggestion") { try store.rememberRefusal(suggestion.term) }
        dictionaryInsights.suggestions.removeAll { $0.id == suggestion.id }
        insightsInputsRevision &+= 1
        sync.scheduleSyncIfEnabled(model: self)
    }
}
