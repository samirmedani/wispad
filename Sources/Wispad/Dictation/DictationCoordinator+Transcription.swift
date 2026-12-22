import AppKit
import Foundation
import os
import WispadCore

/// Texte retenu à la fin d'une dictée : flux en direct, enregistrement complet, ou relais.
extension DictationCoordinator {
    /// Sans texte final au bout de ce temps, l'enregistrement part aussi, et le premier prêt l'emporte. Aucun des 2 000 derniers
    /// flux sains n'a dépassé 1,1 s (décembre 2026) ; un flux figé retenait la dictée, et les suivantes, plus de 12 s.
    static let streamWait: TimeInterval = 1.5
    /// Enregistrement déjà revenu : avance laissée au flux, qui doit encore le confirmer.
    static let streamGrace: TimeInterval = 0.9

    /// Première étape de la fin : le texte retenu, entre le flux, l'enregistrement et le relais. nil : dictée annulée ou sans
    /// texte, déjà rangée.
    func transcribe(_ job: FinishJob, model: AppModel) async -> HeardText? {
        let transcriptionBegan = KeyboardTap.now()
        let current = job.capture, run = current.run
        let speech = current.speech ?? model.speechRequest(context: current.context, includeRecentDictations: true)
        if speech.isLocal { return await transcribeHere(job, speech: speech, model: model, began: transcriptionBegan) }
        let service = ServiceHealth.voice(speech.provider)
        let verifies = model.settings.verifyWithFile && current.session != nil && job.url != nil && !job.cancelled
        var file: FileLedger?
        /// L'enregistrement part une seule fois, dès qu'il peut servir.
        @discardableResult
        func sendFile() -> FileLedger? {
            if file == nil, let url = job.url {
                let ledger = launchFile(url: url, speech: speech, seconds: job.duration, run: run, model: model)
                job.cancelSideWork = { ledger.task.cancel() }
                file = ledger
            }
            return file
        }
        // Sans seconde écoute, l'enregistrement part dès l'arrêt pour contrôler le flux ; avec elle, leur accord suffit souvent.
        if verifies, current.localHearing == nil { sendFile() }
        let localTask = verifies && current.localHearing != nil
            ? Task { [local = current.localHearing] in await local?.finalText(within: Self.localHearingWait) } : nil

        let streamClock = Date()
        var end: StreamEnd?
        if !job.cancelled, let streamTask = current.requestFinalText() {
            let relayed = model.voiceRelay(for: speech) != nil
            if let file {
                end = await Self.awaitStreamOrReadyFile(streamTask: streamTask, fileLedger: file, graceSeconds: Self.streamGrace, relayed: relayed)
            } else if let prompt = await Self.value(of: streamTask, within: Self.streamWait) {
                end = prompt
            } else if !job.cancelled, let late = sendFile() {
                Self.transcriptionLog.notice("flux sans réponse → enregistrement envoyé")
                end = await Self.awaitStreamOrReadyFile(streamTask: streamTask, fileLedger: late, graceSeconds: 0, relayed: relayed)
            } else {
                end = await streamTask.value
            }
            if end == nil { streamTask.cancel() }
            if end == nil || end?.failure != nil { current.streamFailure = end?.failure ?? .timeout }
        }
        let broken = end.map { !$0.started || $0.failure != nil } ?? (current.session != nil)
        let raw = end?.finish?.text ?? ""
        let streamMs = Self.milliseconds(since: streamClock)
        recordStreaming(current, seconds: job.duration, latencyMs: streamMs, succeeded: !broken, stoppedByWispad: job.cancelled)
        current.session?.cancel()
        guard !job.cancelled else {
            localTask?.cancel()
            file?.task.cancel()
            await file?.account()
            delete(job.url)
            return nil
        }
        let streamed = !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        // Le même service vient de répondre par l'enregistrement : son flux en retard n'est pas une panne.
        let answeredByFile = end == nil && file?.completion.attempt?.failed == false
        if current.session != nil, (broken && !answeredByFile) || streamed {
            model.recordHealth(service, succeeded: !broken, cause: current.streamFailure)
            if !broken { announcedRelays.remove(service) }
        }
        let doubt = streamed ? end?.finish.flatMap { StreamEndReliability.fallback($0, audioSeconds: job.duration) } : nil
        if let doubt {
            run.trace.streamFallback = doubt
            Self.transcriptionLog.notice("fin de flux douteuse (\(doubt.rawValue, privacy: .public)) → enregistrement")
        }
        let reliable = streamed && !broken && doubt == nil
        // Fichier déjà revenu : le choix est immédiat, une correction du flux partirait peut-être pour rien.
        if reliable, !verifies || file?.completion.attempt == nil { prepareFinalStreamCorrection(current, text: raw) }
        // Le flux ne suffira pas : l'enregistrement part sans attendre la seconde écoute.
        if !reliable { sendFile() }
        let local = await localTask?.value
        var decision = FileDecision(raw: raw, speech: speech)
        if reliable, !verifies || TranscriptConsensus.shouldSkipBatch(stream: raw, localHearing: local, language: model.settings.language) {
            if verifies { run.trace.streamWords = WordCount.count(raw) }
            noteChoice(.stream, verifies ? .consensus : model.settings.verifyWithFile ? .fileFailed : .settingOff,
                       nil, streamMs, job.duration, run)
            // Parti parce que le flux tardait : il ne sert plus.
            if let file {
                file.task.cancel()
                Task { @MainActor in await file.account() }
            }
        } else if let compared = await verifyAgainstFile(
            raw: raw, reliable: reliable, streamMs: streamMs, speech: speech, file: sendFile(), local: local, job: job, model: model,
            transcriptionBegan: transcriptionBegan
        ) {
            decision = compared
        } else {
            return nil
        }
        guard let transcript = transcript(from: decision.raw, job: job, model: model, began: transcriptionBegan) else { return nil }
        // Écoutes sans recoupement (« Both. » au fichier, « Je suis un peu fatigué. » inventé par le flux sur 0,6 s
        // de voix, 2 novembre 2026) : la correction recopiait la phrase du flux. Elle ne reçoit alors que le fichier.
        let alternative = decision.alternative.flatMap { TranscriptEquivalence.overlaps($0, decision.raw, language: model.settings.language) ? $0 : nil }
        return HeardText(text: transcript, speech: decision.speech, streamAlternative: decision.alternative, alternative: alternative,
                         otherCloud: decision.otherCloudTranscript, local: local)
    }

    /// Le texte retenu, prêt pour la relecture : retouches franglaises prudentes (références matérielles, OAuth…), refaites
    /// après elle. nil : rien n'a été dit.
    func transcript(from raw: String, job: FinishJob, model: AppModel, began: Int) -> String? {
        let run = job.capture.run
        let transcript = FranglaisNormalizer.normalize(raw.trimmingCharacters(in: .whitespacesAndNewlines), language: model.settings.language)
        run.trace.timings.transcriptionMs = max(0, KeyboardTap.now() - began)
        guard transcript.isEmpty else { return transcript }
        run.trace.outcome = .noSpeech
        delete(job.url)
        model.statusBanner = String(localized: "Aucune parole détectée.")
        return nil
    }

    /// Personne n'a pu transcrire : le son attend dans l'historique, à sa place parmi les dictées.
    func keepUnheard(_ job: FinishJob, speech: SpeechRequest, model: AppModel, began: Int) async {
        let run = job.capture.run
        run.trace.timings.transcriptionMs = max(0, KeyboardTap.now() - began)
        run.trace.outcome = .transcriptionFailed
        await waitForTurn(job)
        guard let url = job.url else { return }
        guard !job.cancelled else { return delete(url) }
        preserveFailedAudio(url, duration: job.duration, speech: speech, context: job.capture.context, model: model, run: run)
    }

    func launchFile(url: URL, speech: SpeechRequest, seconds: Double, run: DictationTraceRecorder, model: AppModel) -> FileLedger {
        let completion = FileLedger.Completion()
        let task = Task { @MainActor in
            let attempt: FileAttempt
            if Task.isCancelled {
                attempt = FileAttempt(text: "", started: Date(), latencyMs: 0, failed: false, called: false)
            } else {
                let started = Date()
                do {
                    let text = try await Self.boundedTranscription(url, speech: speech, seconds: seconds, model: model)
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

    /// Transcription d'un enregistrement à la fin d'une dictée, bornée selon sa durée : un service muet laisse la place au relais,
    /// au texte du flux ou à « Retranscrire ». L'appel coupé finit à part : rien ne garantit qu'il s'arrête aussitôt.
    static func boundedTranscription(_ url: URL, speech: SpeechRequest, seconds: Double, model: AppModel) async throws -> String {
        let answer = AsyncResult<String>()
        let call = Task { @MainActor in
            do { answer.resolve(.success(try await model.transcribe(url, speech: speech))) } catch { answer.resolve(.failure(error)) }
        }
        let limit = speech.isLocal ? localLimit(seconds: seconds) : TranscriptEquivalence.fileLimitSeconds(audioDuration: seconds)
        let deadline = Task {
            try await Task.sleep(for: .seconds(limit))
            answer.resolve(.failure(URLError(.timedOut)))
            call.cancel()
        }
        defer { deadline.cancel() }
        return try await withTaskCancellationHandler { try await answer.value() } onCancel: { call.cancel() }
    }

    struct FileDecision {
        var raw = ""
        /// Texte du flux quand le fichier est retenu : la correction peut y départager un mot.
        var alternative: String?
        /// L'autre transcription cloud quand flux et fichier ont tous deux abouti : filtre la seconde écoute locale.
        var otherCloudTranscript: String?
        var speech: SpeechRequest
    }

    private static func hasNoWord(_ text: String) -> Bool { TranscriptEquivalence.normalize(text).isEmpty }

    static func resolvedLocal(for current: Capture, cached: String?) async -> String? {
        let heard: String?
        if let cached { heard = cached } else { heard = await current.localHearing?.finalText(within: Self.localHearingWait) }
        return heard.flatMap { hasNoWord($0) ? nil : $0.trimmingCharacters(in: .whitespacesAndNewlines) }
    }

    /// L'enregistrement face au flux. Un flux fiable l'attend peu et garde la main : l'enregistrement ne gagne que s'il arrive
    /// dans la borne et dit autre chose. Un flux vide, en panne ou à la fin douteuse le laisse finir, puis essaie le relais de
    /// voix ; quand rien ne répond, ce que le flux ou la seconde écoute ont entendu vaut mieux qu'une dictée perdue.
    /// nil : dictée annulée, ou son gardé dans l'historique pour « Retranscrire ».
    func verifyAgainstFile(
        raw: String,
        reliable: Bool,
        streamMs: Int,
        speech: SpeechRequest,
        file: FileLedger?,
        local: String?,
        job: FinishJob,
        model: AppModel,
        transcriptionBegan: Int
    ) async -> FileDecision? {
        let current = job.capture, context = current.context, run = current.run
        let streamText = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        var decision = FileDecision(raw: raw, speech: speech)
        if !context.fieldRead, case .some(let snapshot) = await Self.value(of: current.field, within: Self.contextWait) {
            context.apply(snapshot)
        }
        // Le fichier peut être revenu pendant la finalisation du flux : le choix est alors déjà connu.
        var attempt = file?.completion.attempt
        if let file, attempt == nil {
            let bound = TranscriptEquivalence.fileWaitSeconds(audioDuration: job.duration) - Date().timeIntervalSince(file.sent)
            attempt = reliable ? await Self.firstFile(file.task, within: bound, job: job) : await file.task.value
        }
        guard !job.cancelled else {
            await file?.account()
            delete(job.url)
            return nil
        }
        let fileMs = attempt?.latencyMs ?? file.map { Self.milliseconds(since: $0.sent) }
        if attempt != nil { await file?.account() } else if let file { Task { @MainActor in await file.account() } }

        // Un fichier sans aucun mot face à un flux qui en a ne gagne pas : la dictée serait perdue.
        if let attempt, !attempt.failed, !Self.hasNoWord(attempt.text) {
            if streamText.isEmpty {
                decision.raw = attempt.text
                noteChoice(.file, .streamEmpty, fileMs, streamMs, job.duration, run)
                return decision
            }
            await selectVerifiedTranscript(attempt, raw: raw, streamText: streamText, streamMs: streamMs, job: job, model: model,
                                           decision: &decision, knownLocal: local)
            return decision
        }
        if !reliable, attempt?.failed == true, let url = job.url, let relay = model.voiceRelay(for: speech),
           let text = try? await transcribeFile(url, speech: relay, seconds: job.duration, run: run, fallback: APIFallback(
               fromAPI: .transcription(speech.provider, streaming: false), stage: .transcription, reason: .requestFailed
           )), !job.cancelled, !Self.hasNoWord(text) {
            announceRelay(ServiceHealth.voice(speech.provider),
                          String(localized: "\(speech.provider.displayName) ne répond pas : \(relay.listener) prend le relais."), job: job)
            showRelay(relay.listener)
            decision.raw = text
            decision.speech = relay
            noteChoice(.file, .streamEmpty, fileMs, streamMs, job.duration, run)
            return decision
        }
        guard !job.cancelled else {
            delete(job.url)
            return nil
        }
        if !streamText.isEmpty {
            noteChoice(.stream, attempt == nil && file != nil ? .fileTimeout : .fileFailed, fileMs, streamMs, job.duration, run)
            return decision
        }
        if let heard = await Self.resolvedLocal(for: current, cached: local) {
            decision.raw = heard
            noteChoice(.local, .localRescue, fileMs, streamMs, job.duration, run)
            return decision
        }
        noteChoice(.file, .streamEmpty, fileMs, streamMs, job.duration, run)
        guard attempt?.failed == true, job.url != nil else {
            decision.raw = attempt?.text ?? ""
            return decision
        }
        await keepUnheard(job, speech: speech, model: model, began: transcriptionBegan)
        return nil
    }

    private func selectVerifiedTranscript(
        _ attempt: FileAttempt, raw: String, streamText: String, streamMs: Int,
        job: FinishJob, model: AppModel, decision: inout FileDecision, knownLocal: String?
    ) async {
        let run = job.capture.run
        run.trace.streamWords = WordCount.count(streamText)
        run.trace.fileWords = WordCount.count(attempt.text)
        let language = model.settings.language
        if TranscriptEquivalence.equivalent(streamText, attempt.text, language: language) {
            decision.raw = raw
            decision.otherCloudTranscript = attempt.text
            noteChoice(.stream, .equivalent, attempt.latencyMs, streamMs, job.duration, run)
            return
        }
        run.trace.divergentWords = TranscriptEquivalence.differingWords(streamText, attempt.text, language: language)
        // Ce vote ne connaît que les mots français et anglais : ailleurs, l'enregistrement l'emporte et la relecture voit le flux.
        guard language.spoken(in: attempt.text).hasGrammar else {
            decision.raw = attempt.text
            decision.alternative = streamText
            decision.otherCloudTranscript = streamText
            noteChoice(.file, .diverged, attempt.latencyMs, streamMs, job.duration, run)
            return
        }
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
                                         isTerm: Self.englishTerm(for: attempt.text, language: language))
        if vote.replacements > 0 { run.trace.listeningVotes = vote.replacements }
        if vote.replacements > 0, TranscriptEquivalence.equivalent(streamText, vote.text) {
            // Chaque désaccord a été tranché pour le flux : sa correction, préparée pendant l'écoute, sert telle quelle.
            decision.raw = raw
            decision.otherCloudTranscript = attempt.text
            noteChoice(.stream, .voted, attempt.latencyMs, streamMs, job.duration, run)
        } else {
            decision.raw = vote.text
            decision.alternative = streamText
            decision.otherCloudTranscript = streamText
            noteChoice(.file, .diverged, attempt.latencyMs, streamMs, job.duration, run)
        }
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
        request.termScores = model.termScores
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
        // Les passages entendus autrement se choisissent avec des règles françaises et anglaises.
        if let local, !local.isEmpty, model.settings.language.spoken(in: transcript).hasGrammar {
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

    /// Attend la fin du flux en direct ; si le fichier a déjà réussi et que le flux ne répond toujours pas après `graceSeconds`,
    /// abandonne le flux figé pour éviter 2,5 à 12 s d'attente inutile. Pareil s'il a échoué et qu'un relais (`relayed`) peut
    /// répondre à la place de ce service.
    @MainActor
    static func awaitStreamOrReadyFile<T: Sendable>(
        streamTask: Task<T, Never>,
        fileLedger: FileLedger,
        graceSeconds: Double,
        relayed: Bool
    ) async -> T? {
        let winner = AsyncResult<T?>()
        let streamWatcher = Task { @MainActor in
            winner.resolve(.success(await streamTask.value))
        }
        let fileWatcher = Task { @MainActor in
            let attempt = await fileLedger.task.value
            guard !Task.isCancelled, attempt.failed ? relayed : !hasNoWord(attempt.text) else { return }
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
