import AppKit
import Foundation
import os
import WispadCore

/// Correction préparée avant de connaître le texte retenu : à chaque vraie pause du micro, à l'arrêt, puis sur le texte
/// final du flux ; et phrase par phrase dans une longue dictée (`SegmentedCorrection`). Un mot nouveau annule l'appel en vol.
/// Rien ne dépend du moteur de transcription.
extension DictationCoordinator {
    /// Au plus ce temps, une pause attend le texte suivant, qui porte les derniers mots : les provisoires arrivent toutes
    /// les secondes, et xAI fige le sien environ 0,3 s après cette pause (mesuré le 22 décembre 2026).
    static let pauseTextWait: TimeInterval = 0.5
    /// Une pause ne prépare rien pour un ou deux mots de plus : l'arrêt s'en charge.
    static let pauseNewWords = 3
    /// Débit du son du micro : 16 kHz, 16 bits, mono.
    nonisolated static let pcmBytesPerSecond = 32_000.0

    func wireEarlyCorrection(_ live: any SpeechStreaming, for current: Capture) {
        let arrivals = OSAllocatedUnfairLock(initialState: 0)
        let hear: @Sendable (String, Bool) -> Void = { [weak self, weak current] text, isSettled in
            // Numéroté avant de changer de fil : rien ne garantit l'ordre ensuite.
            let rank = arrivals.withLock { count -> Int in
                count += 1
                return count
            }
            Task { @MainActor in
                guard let self, let current else { return }
                if isSettled { self.settled(text, rank: rank, for: current) }
                guard rank > current.heardRank else { return }
                current.heardRank = rank
                self.heard(text, for: current)
            }
        }
        live.onPartial = { hear($0, false) }
        live.onSettled = { hear($0, true) }
    }

    /// Les corrections de cette dictée, créées à la première.
    func corrections(for current: Capture, model: AppModel) -> SegmentedCorrection {
        if let corrections = current.corrections { return corrections }
        var limits = StableSegments.Limits()
        // Un modèle local calcule sur ce Mac : deux appels à la fois se ralentiraient.
        if model.settings.cleanupChoice.account == CleanupModel.localAccount { limits.inFlight = 1 }
        let run = current.run
        let corrections = SegmentedCorrection(limits: limits, hearing: { [weak current] in current?.localHearing?.text }, clean: { [weak model] text, request, speech in
            guard let model else { return CleanupOutcome(text: text) }
            var speech = speech
            // Un service tombé en panne pendant cette dictée n'est plus attendu.
            speech.pausedCleanups = model.pausedCleanups
            return await model.correct(text, request, speech: speech)
        }, started: { [weak model] ledger, reason in
            if let reason {
                run.prepared(ledger, reason: reason)
                run.trace.earlyCorrections = (run.trace.earlyCorrections ?? 0) + 1
            }
            // Compté dès qu'il finit, collé ou non, même après la dictée.
            Task { @MainActor in if let model { _ = await ledger.account(model: model, run: run) } }
        })
        current.corrections = corrections
        return corrections
    }

    /// Rien ne se prépare si aucun service n'est joignable, ou si celui qui servirait compte ses corrections au jour le jour : il
    /// n'en fera qu'une, sur le texte retenu.
    private func canPrepare(_ speech: SpeechRequest, model: AppModel) -> Bool {
        guard model.correctionReachable else { return false }
        var current = speech
        current.pausedCleanups = model.pausedCleanups
        return !TextCleaner.isFrugal(current)
    }

    /// Texte que le moteur ne changera plus : dans une longue dictée, une phrase terminée part déjà à la correction.
    private func settled(_ text: String, rank: Int, for current: Capture) {
        guard let model, isCapturing(current), let speech = current.speech, canPrepare(speech, model: model) else { return }
        let text = prepared(text, language: speech.language)
        // Une phrase se fige d'après des mots français et anglais : ailleurs, toute la dictée se corrige d'un coup.
        guard speech.language.spoken(in: text).hasGrammar, model.commandSelection(for: text, context: current.context) == nil else { return }
        corrections(for: current, model: model).settled(text, rank: rank, speech: speech) { [weak self, weak current] in
            guard let self, let current else { return CorrectionRequest(transcript: text) }
            return await self.preparedRequest(text, for: current, model: model, reason: .segment)
        }
    }

    /// Texte tel que la correction le reçoit.
    private func prepared(_ text: String, language: DictationLanguage) -> String {
        VoiceFix.apply(model?.settings.voiceFixes ?? [], to: FranglaisNormalizer.normalize(text.trimmingCharacters(in: .whitespacesAndNewlines), language: language))
    }

    private func heard(_ text: String, for current: Capture) {
        let wording = TranscriptEquivalence.Wording(prepared(text, language: current.language), language: current.language)
        guard !wording.isEmpty else { return }
        current.latestHeard = text
        if !current.correctionClaimed, let last = current.earlyCorrections.last, last.wording != wording {
            current.corrections?.outdate(last.ledger)
        }
        guard isCapturing(current), current.speechPause.withLock({ $0.isPaused }) else { return }
        prepareAtPause(current)
    }

    /// Voix qui s'arrête ou reprend, vue par le micro.
    func speechChanged(_ change: SpeechPause.Change, for current: Capture) {
        current.forgetPause()
        guard change == .paused, isCapturing(current) else { return }
        current.pauseWait = Task { @MainActor [weak self, weak current] in
            do { try await Task.sleep(for: .seconds(Self.pauseTextWait)) } catch { return }
            guard let self, let current, !Task.isCancelled, self.isCapturing(current) else { return }
            self.prepareAtPause(current)
        }
    }

    private func prepareAtPause(_ current: Capture) {
        current.forgetPause()
        let kept = current.earlyCorrections.last { !$0.ledger.discarded }?.text ?? ""
        guard !SpeechPause.isHesitation(after: current.latestHeard, language: current.language),
              TranscriptEquivalence.differingWords(kept, current.latestHeard, language: current.language) >= Self.pauseNewWords,
              current.corrections?.isBusy != true else { return }
        prepareCorrection(current, heard: current.latestHeard, reason: .pause)
    }

    /// Arrêt : le meilleur texte connu part tout de suite, sans attendre le texte final du flux.
    func prepareCorrectionAtRelease(_ current: Capture) {
        current.forgetPause()
        current.corrections?.close()
        prepareCorrection(current, heard: current.latestHeard, reason: .release)
    }

    /// Texte final du flux : préparé avant la seconde écoute et le fichier, s'il diffère de ce qui était connu à l'arrêt.
    func prepareFinalStreamCorrection(_ current: Capture, text: String) {
        // Un provisoire encore en route n'annule plus rien.
        current.heardRank = .max
        prepareCorrection(current, heard: text, reason: .final)
    }

    /// La préparation est réservée avant toute lecture asynchrone du contexte.
    private func prepareCorrection(_ current: Capture, heard: String, reason: PreparedCorrectionTrace.Reason) {
        guard let model, !current.cancelled, !current.correctionClaimed, let speech = current.speech,
              canPrepare(speech, model: model) else { return }
        let text = prepared(heard, language: speech.language)
        guard !text.isEmpty, model.commandSelection(for: text, context: current.context) == nil,
              current.prepared(for: text) == nil else { return }
        let corrections = corrections(for: current, model: model)
        for preparation in current.earlyCorrections { corrections.outdate(preparation.ledger) }
        let ledger = corrections.correct(text, reason: reason, speech: speech) { [weak self] in
            guard let self else { return CorrectionRequest(transcript: text) }
            return await self.preparedRequest(text, for: current, model: model, reason: reason)
        }
        current.earlyCorrections.append(EarlyPreparation(text: text, wording: TranscriptEquivalence.Wording(text, language: speech.language), reason: reason,
                                                         ledger: ledger))
    }

    /// Demande d'une correction qui part avant de connaître le texte retenu.
    private func preparedRequest(_ text: String, for current: Capture, model: AppModel,
                                 reason: PreparedCorrectionTrace.Reason) async -> CorrectionRequest {
        // À l'arrêt, la dernière phrase de la seconde écoute arrive pendant la lecture du contexte.
        let speaking = reason == .pause || reason == .segment
        var local = speaking ? current.localHearing?.text : await current.localHearing?.finalText(within: Self.localHearingWait)
        // Écoutes en désaccord : le fichier va trancher. S'il confirme le flux, la seconde écoute n'a rien à dire.
        if model.settings.verifyWithFile, !TranscriptConsensus.assess(stream: text, localHearing: local, language: model.settings.language).agreed { local = nil }
        let request = await makeCorrectionRequest(transcript: text, context: current.context, field: current.field,
                                                  window: current.window, model: model, local: local)
        current.run.trace.localPassages = max(current.run.trace.localPassages ?? 0, request.localDivergences.count)
        return request
    }

    /// La fin de dictée prend la préparation faite sur le texte retenu (`TranscriptEquivalence.Wording`), et plus rien ne se
    /// prépare.
    func claimEarlyCorrection(for text: String, current: Capture) -> CorrectionLedger? {
        current.correctionClaimed = true
        let used = current.prepared(for: text)
        if !current.earlyCorrections.isEmpty { current.run.trace.earlyCorrectionUsed = used != nil }
        return used
    }

    /// Mot connu : terme du dictionnaire ou du vocabulaire technique, ou mot que l'orthographe de macOS connaît dans la langue
    /// de la dictée. La seconde écoute n'en propose pas d'autre. nil si macOS n'a pas cette langue.
    static func knownWord(for file: String, language: DictationLanguage, terms: [String]) -> ((String) -> Bool)? {
        let spoken = language.spoken(in: file)
        guard let code = spoken.isoCode else { return nil }
        let checker = NSSpellChecker.shared
        guard checker.availableLanguages.contains(where: { $0.hasPrefix(code) }) else { return nil }
        let known = Set((terms + TechVocabulary.correction).flatMap { $0.split(whereSeparator: \.isWhitespace) }.map { $0.lowercased() })
        return { word in
            known.contains(word.lowercased())
                || checker.checkSpelling(of: word, startingAt: 0, language: code, wrap: false, inSpellDocumentWithTag: 0,
                                         wordCount: nil).location == NSNotFound
        }
    }

    /// Terme anglais dans une dictée française (« repo », « unlock ») : connu de l'orthographe anglaise, inconnu de la
    /// française. La seconde écoute ne le remplace jamais.
    static func englishTerm(for transcript: String, language: DictationLanguage) -> ((String) -> Bool)? {
        let spoken = language.spoken(in: transcript)
        let checker = NSSpellChecker.shared
        guard spoken == .french, checker.availableLanguages.contains(where: { $0.hasPrefix("en") }),
              checker.availableLanguages.contains(where: { $0.hasPrefix("fr") }) else { return nil }
        func known(_ word: String, _ code: String) -> Bool {
            checker.checkSpelling(of: word, startingAt: 0, language: code, wrap: false, inSpellDocumentWithTag: 0,
                                  wordCount: nil).location == NSNotFound
        }
        return { word in known(word, "en") && !known(word, "fr") }
    }
}
