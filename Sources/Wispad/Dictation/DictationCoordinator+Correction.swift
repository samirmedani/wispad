import AppKit
import Foundation
import os
import WispadCore

/// Correction du texte retenu à la fin d'une dictée.
extension DictationCoordinator {
    /// Deuxième étape de la fin : la correction préparée si elle vaut pour ce texte, sinon un appel. nil : dictée annulée, ou
    /// consigne sans réponse, déjà rangée.
    func correct(_ heard: HeardText, job: FinishJob, model: AppModel) async -> WrittenText? {
        let current = job.capture, context = current.context, run = current.run
        let transcript = heard.text
        let chosen = KeyboardTap.now()
        let cleaned: CleanupOutcome
        var answered: CorrectionRequest?
        if !context.fieldRead, case .some(let snapshot) = await Self.value(of: current.field, within: Self.contextWait) {
            context.apply(snapshot)
        }
        let commandSelection = model.commandSelection(for: transcript, context: context)
        if let commandSelection {
            // Consigne sur la sélection : aucune correction préparée ne sert.
            current.correctionClaimed = true
            run.trace.selectionCommand = true
            var request = await makeCorrectionRequest(
                transcript: transcript, context: context, field: current.field, window: current.window, model: model
            )
            request.commandSelection = commandSelection
            let began = KeyboardTap.now()
            run.trace.timings.requestMs = max(0, began - chosen)
            cleaned = await model.dependencies.clean(transcript, request, heard.speech, model.correctionReachable)
            run.trace.timings.correctionMs = max(0, KeyboardTap.now() - began)
            for usage in cleaned.failedUsages { run.record(usage) }
            if let usage = cleaned.usage { run.record(usage) }
            model.recordCleanup(cleaned)
        } else {
            if !model.settings.cleanupEnabled { current.forgetCorrections() }
            // Préparée sur ce texte, elle est prête ou en route. Sinon (l'enregistrement a dit autre chose), elle part maintenant ;
            // les phrases déjà corrigées que ce texte garde servent quand même.
            let ledger = claimEarlyCorrection(for: transcript, current: current)
                ?? corrections(for: current, model: model).correct(transcript, reason: nil, speech: heard.speech) { [weak self] in
                    guard let self else { return CorrectionRequest(transcript: transcript) }
                    return await self.retainedRequest(heard, for: current, model: model)
                }
            let prepared = await ledger.account(model: model, run: run)
            ledger.markUsed()
            run.trace.timings.requestMs = ledger.departure.at.map { max(0, $0 - chosen) }
            if model.settings.cleanupEnabled { run.trace.timings.correctionMs = prepared.milliseconds }
            run.trace.segments = ledger.departure.segments
            cleaned = prepared.outcome
            if cleaned.usage?.succeeded == true { answered = ledger.departure.request }
        }
        if let fallback = cleaned.fallback {
            showRelay(fallback)
            if let replaced = cleaned.replaced {
                announceRelay("cleanup", String(localized: "\(replaced) ne répond pas : \(fallback) prend le relais."), job: job)
            }
        } else if cleaned.usage?.succeeded == true {
            announcedRelays.remove("cleanup")
        }
        noteUncorrected(cleaned, job: job, model: model)
        // Une consigne sans réponse ne colle rien : la sélection reste intacte.
        if commandSelection != nil, cleaned.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            run.trace.outcome = .commandFailed
            await waitForTurn(job)
            delete(job.url)
            guard !job.cancelled else { return nil }
            let message = String(localized: "Consigne non appliquée : la sélection est inchangée.")
            model.statusBanner = message
            showFailure(message, text: nil)
            return nil
        }
        // Une sélection réécrite sur consigne n'est pas la parole de la personne : aucun accord après coup.
        let text = commandSelection != nil ? cleaned.text : Self.finalForm(cleaned.text, model: model)
        return WrittenText(text: text, rewritesSelection: commandSelection != nil, answered: answered)
    }

    private static func finalForm(_ text: String, model: AppModel) -> String {
        SpeakerAgreementRule.apply(FranglaisNormalizer.normalize(text, language: model.settings.language), agreement: model.settings.speakerAgreement, language: model.settings.language)
    }

    /// `CleanTranscript`, observée une fois le texte collé, pour ne rien retarder : aurait-elle évité cet appel, et pour le même
    /// texte ? La trace ne garde que ces deux réponses.
    func observeCleanTranscript(_ written: WrittenText, from heard: HeardText, current: Capture, model: AppModel) {
        let run = current.run, text = heard.text
        // Les doutes de cette règle sont des mots français et anglais.
        guard let request = written.answered, model.settings.language.spoken(in: text).hasGrammar,
              let known = Self.knownWord(for: text, language: model.settings.language, terms: request.dictionary) else { return }
        // Fin de flux douteuse, gardée faute de mieux : il peut manquer des mots.
        let ended = run.trace.streamFallback == nil || run.trace.transcriptSource != .stream
        let heardTwice = ended && TranscriptEquivalence.equivalent(heard.local ?? current.localHearing?.text ?? "", text)
        let clean = CleanTranscript.doubt(text, request: request, heardTwice: heardTwice, knownWord: known) == nil
        run.trace.modelAvoidable = clean
        if clean {
            let local = TextCleaner.withoutCorrection(text, request: request).text
            run.trace.modelAvoidableSameText = Self.finalForm(local, model: model) == written.text
        }
    }

    /// Demande sur le texte retenu, avec tout ce que les autres écoutes en disent.
    private func retainedRequest(_ heard: HeardText, for current: Capture, model: AppModel) async -> CorrectionRequest {
        let local: String?
        if let known = heard.local { local = known } else { local = await current.localHearing?.finalText(within: Self.localHearingWait) }
        var request = await makeCorrectionRequest(
            transcript: heard.text, context: current.context, field: current.field, window: current.window, model: model,
            local: local, otherCloud: heard.otherCloud
        )
        current.run.trace.localPassages = max(current.run.trace.localPassages ?? 0, request.localDivergences.count)
        request.alternativeTranscript = heard.alternative.map { FranglaisNormalizer.normalize($0, language: model.settings.language) }
        return request
    }
}
