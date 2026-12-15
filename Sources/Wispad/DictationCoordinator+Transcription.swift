import AppKit
import Foundation
import os
import WispadCore

/// Texte retenu à la fin d'une dictée : flux en direct, enregistrement complet, ou relais.
extension DictationCoordinator {
    func launchFile(url: URL, speech: SpeechRequest, seconds: Double, run: DictationTraceRecorder, model: AppModel) -> FileLedger {
        let completion = FileLedger.Completion()
        let task = Task { @MainActor in
            let attempt: FileAttempt
            if Task.isCancelled {
                attempt = FileAttempt(text: "", started: Date(), latencyMs: 0, failed: false, called: false)
            } else {
                let started = Date()
                do {
                    let text = try await model.dependencies.transcribe(url, speech)
                    attempt = FileAttempt(text: text, started: started, latencyMs: Self.milliseconds(since: started), failed: false, called: true)
                } catch {
                    attempt = FileAttempt(text: "", started: started, latencyMs: Self.milliseconds(since: started), failed: true, called: true,
                                          failureCause: APIFailureCause.classify(error))
                }
            }
            completion.attempt = attempt
            return attempt
        }
        return FileLedger(task: task, completion: completion, speech: speech, seconds: seconds, run: run, model: model)
    }

    struct FileDecision {
        var raw = ""
        /// Texte du flux quand le fichier est retenu : la correction peut y départager un mot.
        var alternative: String?
        /// L'autre transcription cloud quand flux et fichier ont tous deux abouti : filtre la seconde écoute locale.
        var otherCloudTranscript: String?
        var rescuedLocal = false
        var speech: SpeechRequest
        var ledger: CorrectionLedger?
        var usePrepared = false
        var stop = false
    }

    static func resolvedLocal(for current: Capture, cached: String?) async -> String? {
        let rawLocal: String?
        if let cached {
            rawLocal = cached
        } else {
            rawLocal = await current.localHearing?.finalText(within: Self.localHearingWait)
        }
        guard let rawLocal else { return nil }
        let trimmed = rawLocal.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !TranscriptEquivalence.normalize(trimmed).isEmpty else { return nil }
        return trimmed
    }

    /// Fichier et flux en parallèle. Le fichier gagne seulement s'il arrive dans la borne et dit autre chose.
    func verifyAgainstFile(
        raw: String,
        streamed: Bool,
        liveBroke: Bool,
        streamMs: Int,
        finishStarted: Date,
        speech: SpeechRequest,
        ledger: FileLedger,
        job: FinishJob,
        model: AppModel,
        context: DictationContext,
        transcriptionBegan: Int,
        knownLocal: String? = nil
    ) async -> FileDecision {
        var decision = FileDecision(speech: speech)
        let current = job.capture
        if !streamed || liveBroke {
            let outcome = await consumeLaunchedFile(
                ledger: ledger, speech: &decision.speech, job: job, model: model,
                context: context, transcriptionBegan: transcriptionBegan, knownLocal: knownLocal
            )
            switch outcome {
            case .text(let text, let latency):
                decision.raw = text
                noteChoice(.file, .streamEmpty, latency, streamMs, job.duration, current.run)
            case .localRescue(let local, let latency):
                decision.raw = local
                decision.rescuedLocal = true
                noteChoice(.local, .localRescue, latency, streamMs, job.duration, current.run)
            case .stop:
                decision.stop = true
            }
            return decision
        }

        let streamText = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if !context.fieldRead, case .some(let snapshot) = await Self.value(of: current.field, within: Self.contextWait) {
            context.apply(snapshot)
        }
        // Le fichier peut être revenu pendant la finalisation du flux. Le choix est alors déjà connu :
        // inutile de corriger le flux, puis d'attendre cette correction pour finalement corriger le fichier.
        if let attempt = ledger.completion.attempt, !attempt.failed,
           !TranscriptEquivalence.normalize(attempt.text).isEmpty {
            await ledger.account()
            await selectVerifiedTranscript(attempt, raw: raw, streamText: streamText, streamMs: streamMs, job: job,
                                           model: model, decision: &decision, knownLocal: knownLocal)
            if !job.cancelled, model.settings.cleanupEnabled, !decision.rescuedLocal,
               model.commandSelection(for: decision.raw, context: context) == nil {
                decision.ledger = claimEarlyCorrection(
                    for: FranglaisNormalizer.normalize(decision.raw), current: current, model: model
                )
                decision.usePrepared = decision.ledger != nil
            }
            return decision
        }
        // Une consigne sur la sélection n'a pas de correction du flux à préparer. Hors connexion non plus : l'appel
        // échouerait, et la fin de dictée décide avec la connexion du moment. Lorsque la seconde écoute locale a déjà
        // déclenché le fichier pour trancher un désaccord, on attend l'arrivée du fichier afin d'appliquer le garde
        // d'accord cloud avant d'appeler le LLM de correction.
        if current.localHearing == nil,
           model.correctionReachable, !job.cancelled, model.commandSelection(for: streamText, context: context) == nil {
            let normalized = FranglaisNormalizer.normalize(streamText)
            prepareFinalStreamCorrection(current, text: normalized)
            if let early = claimEarlyCorrection(for: normalized, current: current, model: model) {
                // Correction déjà lancée pendant l'écoute, sur ce même texte : elle tient lieu de correction du flux.
                decision.ledger = early
                let fileTask = ledger.task
                job.cancelSideWork = {
                    fileTask.cancel()
                    early.task.cancel()
                }
            }
        }

        let remaining = max(0, TranscriptEquivalence.fileWaitSeconds(audioDuration: job.duration) - Date().timeIntervalSince(finishStarted))
        let attempt = await Self.firstFile(ledger.task, within: remaining, job: job)
        if job.cancelled {
            _ = await decision.ledger?.account(model: model, run: current.run)
            await ledger.account()
            delete(job.url)
            decision.stop = true
            return decision
        }
        // Un fichier sans aucun mot face à un flux qui en a ne gagne pas : la dictée serait perdue.
        if let attempt, !attempt.failed, !TranscriptEquivalence.normalize(attempt.text).isEmpty {
            await ledger.account()
            await selectVerifiedTranscript(attempt, raw: raw, streamText: streamText, streamMs: streamMs, job: job,
                                           model: model, decision: &decision, knownLocal: knownLocal)
            // Le fichier peut retrouver le texte de l'arrêt alors que le flux final s'en était écarté.
            if !job.cancelled, model.correctionReachable, !decision.rescuedLocal,
               model.commandSelection(for: decision.raw, context: context) == nil,
               let prepared = claimEarlyCorrection(
                   for: FranglaisNormalizer.normalize(decision.raw), current: current, model: model
               ) {
                decision.ledger = prepared
                decision.usePrepared = true
            }
            return decision
        }
        if let attempt {
            await ledger.account()
            decision.raw = raw
            decision.usePrepared = decision.ledger != nil
            noteChoice(.stream, .fileFailed, attempt.latencyMs, streamMs, job.duration, current.run)
            return decision
        }
        let waited = Self.milliseconds(since: finishStarted)
        Task { @MainActor in await ledger.account() }
        decision.raw = raw
        decision.usePrepared = decision.ledger != nil
        noteChoice(.stream, .fileTimeout, waited, streamMs, job.duration, current.run)
        return decision
    }

    private func selectVerifiedTranscript(
        _ attempt: FileAttempt, raw: String, streamText: String, streamMs: Int,
        job: FinishJob, model: AppModel, decision: inout FileDecision, knownLocal: String? = nil
    ) async {
        let run = job.capture.run
        run.trace.streamWords = WordCount.count(streamText)
        run.trace.fileWords = WordCount.count(attempt.text)
        if TranscriptEquivalence.equivalent(streamText, attempt.text) {
            decision.raw = raw
            decision.otherCloudTranscript = attempt.text
            decision.usePrepared = decision.ledger != nil
            noteChoice(.stream, .equivalent, attempt.latencyMs, streamMs, job.duration, run)
            return
        }
        run.trace.divergentWords = TranscriptEquivalence.differingWords(streamText, attempt.text)
        // Le fichier contredit le flux : la seconde écoute du Mac départage chaque passage court (`ListeningVote`). Elle
        // est presque toujours finie à l'arrivée du fichier ; sinon, 0,25 s d'attente au plus, comme pour la correction.
        let local: String?
        if let knownLocal {
            local = knownLocal
        } else {
            local = await job.capture.localHearing?.finalText(within: Self.localHearingWait)
        }
        let vote = ListeningVote.resolve(file: attempt.text, stream: streamText, local: local,
                                         protected: model.dictionary.map(\.term) + TechVocabulary.correction,
                                         isTerm: Self.englishTerm(for: attempt.text, language: model.settings.language))
        if vote.replacements > 0 { run.trace.listeningVotes = vote.replacements }
        if vote.replacements > 0, TranscriptEquivalence.equivalent(streamText, vote.text) {
            // Chaque désaccord a été tranché pour le flux : sa correction, préparée pendant l'écoute, sert telle quelle.
            decision.raw = raw
            decision.otherCloudTranscript = attempt.text
            decision.usePrepared = decision.ledger != nil
            noteChoice(.stream, .voted, attempt.latencyMs, streamMs, job.duration, run)
        } else {
            decision.raw = vote.text
            decision.alternative = streamText
            decision.otherCloudTranscript = streamText
            noteChoice(.file, .diverged, attempt.latencyMs, streamMs, job.duration, run)
        }
    }

    private enum LaunchedFileResult {
        case text(String, Int)
        case localRescue(String, Int?)
        case stop
    }

    /// Le flux n'a rien donné : on attend le fichier déjà lancé, sans le rappeler.
    private func consumeLaunchedFile(
        ledger: FileLedger,
        speech: inout SpeechRequest,
        job: FinishJob,
        model: AppModel,
        context: DictationContext,
        transcriptionBegan: Int,
        knownLocal: String? = nil
    ) async -> LaunchedFileResult {
        let attempt = await ledger.task.value
        await ledger.account()
        if job.cancelled {
            delete(job.url)
            return .stop
        }
        if !attempt.failed {
            if TranscriptEquivalence.normalize(attempt.text).isEmpty,
               let local = await Self.resolvedLocal(for: job.capture, cached: knownLocal) {
                return .localRescue(local, attempt.latencyMs)
            }
            return .text(attempt.text, attempt.latencyMs)
        }
        guard let url = job.url else {
            if let local = await Self.resolvedLocal(for: job.capture, cached: knownLocal) {
                return .localRescue(local, attempt.latencyMs)
            }
            return .stop
        }
        let service = ServiceHealth.voice(speech.provider)
        if let fallback = model.voiceRelay(for: speech),
           let text = try? await transcribeFile(url, speech: fallback, seconds: job.duration, run: job.capture.run, fallback: APIFallback(
               fromAPI: .transcription(speech.provider, streaming: false),
               stage: .transcription, reason: .requestFailed
           )) {
            if job.cancelled {
                delete(url)
                return .stop
            }
            if !TranscriptEquivalence.normalize(text).isEmpty {
                announceRelay(service, String(localized: "\(speech.provider.displayName) ne répond pas : voix via \(fallback.provider.displayName)."), job: job)
                speech = fallback
                showRelay(fallback.provider.displayName)
                return .text(text, attempt.latencyMs)
            }
        }
        if job.cancelled {
            delete(url)
            return .stop
        }
        if let local = await Self.resolvedLocal(for: job.capture, cached: knownLocal) {
            return .localRescue(local, attempt.latencyMs)
        }
        job.capture.run.trace.timings.transcriptionMs = max(0, KeyboardTap.now() - transcriptionBegan)
        job.capture.run.trace.outcome = .transcriptionFailed
        await waitForTurn(job)
        guard !job.cancelled else {
            delete(url)
            return .stop
        }
        preserveFailedAudio(url, duration: job.duration, speech: speech, context: context, model: model, run: job.capture.run)
        return .stop
    }

    /// Réglage coupé, ou pas de flux : le fichier ne part que si le flux est vide ou sa fin peu fiable.
    func legacyTranscript(
        raw: String,
        streamed: Bool,
        streamFinish: StreamFinish?,
        streamMs: Int,
        speech: inout SpeechRequest,
        job: FinishJob,
        model: AppModel,
        context: DictationContext,
        transcriptionBegan: Int,
        knownLocal: String? = nil
    ) async -> String? {
        let current = job.capture
        var text = raw
        let streamFallback = streamFinish.flatMap { finish -> StreamEndFallback? in
            guard streamed else { return nil }
            return StreamEndReliability.fallback(finish, audioSeconds: job.duration)
        }
        if let streamFallback {
            current.run.trace.streamFallback = streamFallback
            let audioMs = max(0, Int((job.duration * 1_000).rounded()))
            switch streamFallback {
            case .unfinalized:
                Self.transcriptionLog.notice("fin de flux non finalisée → repli fichier audio=\(audioMs, privacy: .public) ms flux=\(streamMs, privacy: .public) ms")
            case .shortCoverage:
                let coveredMs = max(0, Int(((streamFinish?.coveredSeconds ?? 0) * 1_000).rounded()))
                Self.transcriptionLog.notice("couverture du flux trop courte → repli fichier audio=\(audioMs, privacy: .public) ms couvert=\(coveredMs, privacy: .public) ms flux=\(streamMs, privacy: .public) ms")
            }
        }
        let needsFile = !streamed || streamFallback != nil
        var fileMs: Int?
        var keptStream = false
        if needsFile, let url = job.url {
            let fileClock = Date()
            do {
                let file = try await transcribeFile(url, speech: speech, seconds: job.duration, run: current.run)
                // Fichier sans aucun mot alors que le flux en a : le texte du flux reste, rien n'est perdu.
                if !streamed || !TranscriptEquivalence.normalize(file).isEmpty { text = file } else { keptStream = true }
                fileMs = Self.milliseconds(since: fileClock)
                guard !job.cancelled else {
                    delete(url)
                    return nil
                }
                model.recordHealth(ServiceHealth.voice(speech.provider), succeeded: true)
            } catch {
                fileMs = Self.milliseconds(since: fileClock)
                guard !job.cancelled else {
                    delete(url)
                    return nil
                }
                let service = ServiceHealth.voice(speech.provider)
                model.recordHealth(service, succeeded: false)
                if let fallback = model.voiceRelay(for: speech),
                   let recovered = try? await transcribeFile(url, speech: fallback, seconds: job.duration, run: current.run, fallback: APIFallback(
                       fromAPI: .transcription(speech.provider, streaming: false),
                       stage: .transcription, reason: .requestFailed
                   )) {
                    guard !job.cancelled else {
                        delete(url)
                        return nil
                    }
                    announceRelay(service, String(localized: "\(speech.provider.displayName) ne répond pas : voix via \(fallback.provider.displayName)."), job: job)
                    text = recovered
                    speech = fallback
                    showRelay(fallback.provider.displayName)
                    fileMs = Self.milliseconds(since: fileClock)
                } else {
                    guard !job.cancelled else {
                        delete(url)
                        return nil
                    }
                    if let local = await Self.resolvedLocal(for: current, cached: knownLocal) {
                        noteChoice(.local, .localRescue, fileMs, streamMs, job.duration, current.run)
                        return local
                    }
                    current.run.trace.timings.transcriptionMs = max(0, KeyboardTap.now() - transcriptionBegan)
                    current.run.trace.outcome = .transcriptionFailed
                    noteChoice(needsFile ? .file : .stream, legacyReason(model: model, needsFile: true, streamed: streamed), fileMs, streamMs, job.duration, current.run)
                    await waitForTurn(job)
                    guard !job.cancelled else {
                        delete(url)
                        return nil
                    }
                    preserveFailedAudio(url, duration: job.duration, speech: speech, context: context, model: model, run: current.run)
                    return nil
                }
            }
        }
        if TranscriptEquivalence.normalize(text).isEmpty,
           let local = await Self.resolvedLocal(for: current, cached: knownLocal) {
            noteChoice(.local, .localRescue, needsFile ? fileMs : nil, streamMs, job.duration, current.run)
            return local
        }
        noteChoice(
            needsFile && !keptStream ? .file : .stream,
            legacyReason(model: model, needsFile: needsFile, streamed: streamed),
            needsFile ? fileMs : nil,
            streamMs,
            job.duration,
            current.run
        )
        return text
    }

    private func legacyReason(model: AppModel, needsFile: Bool, streamed: Bool) -> TranscriptChoice {
        if !model.settings.verifyWithFile { return .settingOff }
        if needsFile || !streamed { return .streamEmpty }
        return .fileFailed
    }

    func makeCorrectionRequest(
        transcript: String,
        context: DictationContext,
        field: Task<FieldSnapshot?, Never>,
        window: Task<String?, Never>?,
        model: AppModel,
        local: String? = nil,
        otherCloud: String? = nil
    ) async -> CorrectionRequest {
        if !context.fieldRead, case .some(let snapshot) = await Self.value(of: field, within: Self.contextWait) {
            context.apply(snapshot)
        }
        var windowText: String?
        if let window, case .some(let text) = await Self.value(of: window, within: Self.windowWait) {
            windowText = text
        }
        var request = CorrectionRequest(
            transcript: transcript,
            dictionary: model.dictionary.map(\.term),
            appName: context.appName,
            selectedText: context.selectedText,
            nearbyText: context.nearbyText,
            previousDictations: model.recentDictationTexts(bundleID: context.bundleID),
            windowText: windowText,
            structureDictation: model.settings.structureDictation,
            language: model.settings.language
        )
        request.autoParagraphs = model.settings.autoParagraphs
        request.tone = model.tone(bundleID: context.bundleID, appName: context.appName, windowTitle: context.windowTitle)
        // Un champ lu vide a sa propre valeur : il ne reprend jamais un collage d'un brouillon précédent.
        if !context.isSecure {
            request.textBeforeCursor = context.beforeCursor ?? TextInserter.recentPaste(pid: context.pid, element: context.element)
            request.windowMayResolveAgreement = context.fieldIsEmpty && windowText != nil
        }
        request.dateFormat = model.settings.dateFormat
        request.numberFormat = model.settings.numberFormat
        request.speakerAgreement = model.settings.speakerAgreement
        if let local, !local.isEmpty {
            let terms = request.dictionary
            request.localDivergences = LocalHearing.divergences(
                transcript: transcript, hearing: local,
                knownWord: Self.knownWord(for: transcript, language: model.settings.language, terms: terms),
                isTerm: Self.englishTerm(for: transcript, language: model.settings.language),
                protectedTerms: terms + TechVocabulary.correction,
                agreedWith: otherCloud
            )
        }
        return request
    }

    func noteChoice(
        _ source: TranscriptSource,
        _ reason: TranscriptChoice,
        _ fileMs: Int?,
        _ streamMs: Int,
        _ audioSeconds: Double,
        _ run: DictationTraceRecorder
    ) {
        run.trace.transcriptSource = source
        run.trace.transcriptChoice = reason
        run.trace.fileLatencyMs = fileMs
        let audioMs = max(0, Int((audioSeconds * 1_000).rounded()))
        let fileLabel = fileMs.map(String.init) ?? "absent"
        Self.transcriptionLog.notice("source=\(source.rawValue, privacy: .public) raison=\(reason.rawValue, privacy: .public) audio=\(audioMs, privacy: .public) ms flux=\(streamMs, privacy: .public) ms fichier=\(fileLabel, privacy: .public) ms")
    }

    /// Attend la fin du flux en direct ; si le fichier parallèle a déjà réussi et que le flux ne répond toujours pas
    /// après `graceSeconds`, abandonne le flux figé pour éviter 2,5 à 12 s d'attente inutile.
    @MainActor
    static func awaitStreamOrReadyFile<T: Sendable>(
        streamTask: Task<T, Never>,
        fileLedger: FileLedger,
        graceSeconds: Double
    ) async -> T? {
        let winner = AsyncResult<T?>()
        let streamWatcher = Task { @MainActor in
            winner.resolve(.success(await streamTask.value))
        }
        let fileWatcher = Task { @MainActor in
            let attempt = await fileLedger.task.value
            guard !Task.isCancelled, !attempt.failed,
                  !TranscriptEquivalence.normalize(attempt.text).isEmpty else { return }
            try? await Task.sleep(nanoseconds: UInt64(max(0, graceSeconds) * 1_000_000_000))
            guard !Task.isCancelled else { return }
            winner.resolve(.success(nil))
        }
        let result = await withTaskCancellationHandler {
            (try? await winner.value()) ?? nil
        } onCancel: {
            winner.resolve(.success(nil))
        }
        streamWatcher.cancel()
        fileWatcher.cancel()
        return result
    }

    /// Premier résultat : le fichier, l'échéance, ou une annulation. Le fichier lui-même continue.
    private static func firstFile(_ task: Task<FileAttempt, Never>, within seconds: Double, job: FinishJob) async -> FileAttempt? {
        let stop = OSAllocatedUnfairLock(initialState: false)
        let winner = AsyncResult<FileAttempt?>()
        func win(_ value: FileAttempt?) {
            let first = stop.withLock { flag -> Bool in
                if flag { return false }
                flag = true
                return true
            }
            if first { winner.resolve(.success(value)) }
        }
        let fileWaiter = Task { @MainActor in win(await task.value) }
        let timer = Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(max(0, seconds) * 1_000_000_000))
            win(nil)
        }
        let cancelWatch = Task { @MainActor in
            while !stop.withLock({ $0 }), !job.cancelled {
                try? await Task.sleep(nanoseconds: 20_000_000)
            }
            win(nil)
        }
        let result = (try? await winner.value()) ?? nil
        fileWaiter.cancel()
        timer.cancel()
        cancelWatch.cancel()
        return result
    }
}
