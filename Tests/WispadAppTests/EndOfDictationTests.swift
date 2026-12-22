import Foundation
import os
import Testing
@testable import WispadApp
@testable import WispadCore

@MainActor
@Suite(.serialized, .timeLimit(.minutes(1)))
struct EndOfDictationTests {
    /// Le fichier, la bulle et le son de fin prenaient environ 80 ms avant que le texte final soit demandé. Ici la
    /// fermeture du fichier tient le fil principal : la demande doit être partie sans lui.
    @Test func theFinalTextIsRequestedBeforeTheFileCloses() async throws {
        let f = try EndFixture()
        defer { f.dispose() }
        f.stream.text = "Le colis part demain."
        let requested = DispatchSemaphore(value: 0)
        let inTime = OSAllocatedUnfairLock(initialState: false)
        f.stream.onFinish = { requested.signal() }
        f.audio.closeFile = { inTime.withLock { $0 = requested.wait(timeout: .now() + 20) == .success } }
        try await f.begin()
        await f.coordinator.end()
        #expect(inTime.withLock { $0 })
        #expect(f.inserted == ["LE COLIS PART DEMAIN."])
    }

    /// Un appui trop bref est jeté : aucun texte final n'est demandé, donc rien n'est facturé.
    @Test func aPressTooShortNeverRequestsAFinalText() async throws {
        let f = try EndFixture()
        defer { f.dispose() }
        let requests = OSAllocatedUnfairLock(initialState: 0)
        f.stream.onFinish = { requests.withLock { $0 += 1 } }
        try await f.begin()
        f.audio.forget()
        await f.coordinator.end()
        #expect(requests.withLock { $0 } == 0)
        #expect(f.asked.isEmpty)
        #expect(f.inserted.isEmpty)
    }

    /// Le texte final peut se faire attendre 12 s : Échap n'attend pas, et l'arrêt n'est pas une panne du service.
    @Test func escapeDoesNotWaitForTheFinalText() async throws {
        let f = try EndFixture()
        defer { f.dispose() }
        let requested = AsyncResult<Void>()
        f.stream.hold = AsyncResult()
        f.stream.onFinish = { requested.resolve(.success(())) }
        try await f.begin()
        let end = try #require(f.coordinator.endCapture())
        try await requested.value()
        f.coordinator.cancel()
        await end.value
        #expect(f.inserted.isEmpty)
        #expect(f.coordinator.finishingCount == 0)
        #expect(try f.trace()?.calls.first?.failureCause == .cancelled)
    }

    /// Régression : un flux figé retenait la dictée, et celles d'après, plus de 12 s avant l'envoi de l'enregistrement.
    @Test func aFrozenStreamLetsTheRecordingAnswer() async throws {
        let f = try EndFixture()
        defer { f.dispose() }
        f.stream.hold = AsyncResult()
        f.fileText = "Le colis part demain."
        try await f.begin()
        await f.coordinator.end()
        #expect(f.inserted == ["LE COLIS PART DEMAIN."])
        #expect(f.fileCalls == [.xai])
        let trace = try #require(try f.trace())
        #expect(trace.transcriptSource == .file)
        #expect(trace.calls.first { $0.api == .xaiStreaming }?.failureCause == .timeout)
    }

    /// Un flux seulement lent garde la main : l'enregistrement parti par précaution est arrêté, et son appel reste compté.
    @Test func aSlowStreamStillWinsOverASlowerRecording() async throws {
        let sent = AsyncResult<Void>(), answer = AsyncResult<String>()
        let f = try EndFixture(dependencies: {
            $0.transcribe = { _, _ in
                sent.resolve(.success(()))
                return try await withTaskCancellationHandler { try await answer.value() } onCancel: {
                    answer.resolve(.failure(CancellationError()))
                }
            }
        })
        defer { f.dispose() }
        let hold = AsyncResult<Void>()
        f.stream.hold = hold
        f.stream.text = "Le colis part demain."
        try await f.begin()
        let end = try #require(f.coordinator.endCapture())
        try await sent.value()
        hold.resolve(.success(()))
        await end.value
        #expect(f.inserted == ["LE COLIS PART DEMAIN."])
        #expect(try f.trace()?.transcriptSource == .stream)
        try await f.wait { f.model.usage.contains { $0.api == .xaiFile && $0.failureCause == .cancelled } }
    }

    /// Régression : un service muet sur l'enregistrement retenait la dictée jusqu'au délai du réseau, 60 s.
    @Test func aSilentRecordingServiceGivesWayToTheRelay() async throws {
        let calls = OSAllocatedUnfairLock(initialState: [ProviderID]())
        let f = try EndFixture(dependencies: {
            $0.isOnline = { true }
            $0.transcribe = { _, speech in
                calls.withLock { $0.append(speech.provider) }
                if speech.provider == .xai { try await Task.sleep(for: .seconds(600)) }
                return "Le colis part demain."
            }
        })
        defer { f.dispose() }
        try await f.begin()
        await f.coordinator.end()
        #expect(calls.withLock { $0 } == [.xai, .openAI])
        #expect(f.inserted == ["LE COLIS PART DEMAIN."])
        #expect(f.model.usage.contains { $0.api == .xaiFile && $0.failureCause == .timeout })
    }

    /// Régression : une fin de flux douteuse, sans transcription de l'enregistrement, faisait échouer une dictée entendue.
    @Test func anUncertainEndIsKeptWhenNothingElseAnswers() async throws {
        let calls = OSAllocatedUnfairLock(initialState: [ProviderID]())
        let f = try EndFixture(dependencies: {
            $0.isOnline = { true }
            $0.transcribe = { _, speech in
                calls.withLock { $0.append(speech.provider) }
                throw URLError(.cannotConnectToHost)
            }
        })
        defer { f.dispose() }
        f.stream.text = "Le colis part demain."
        f.stream.endingFinalized = false
        try await f.begin()
        await f.coordinator.end()
        #expect(calls.withLock { $0 } == [.xai, .openAI])
        #expect(f.inserted == ["LE COLIS PART DEMAIN."])
        let trace = try #require(try f.trace())
        #expect(trace.transcriptSource == .stream)
        #expect(trace.streamFallback == .unfinalized)
    }

    /// Une fin douteuse peut manquer de mots : l'enregistrement a le temps de finir. Un flux fiable, lui, ne l'attend que 1,5 s.
    @Test func anUncertainEndWaitsForTheRecording() async throws {
        let f = try EndFixture(settings: { $0.verifyWithFile = true }, dependencies: {
            $0.transcribe = { _, _ in
                try await Task.sleep(for: .seconds(2))
                return "Le colis part demain matin."
            }
        })
        defer { f.dispose() }
        f.stream.text = "Le colis part demain"
        f.stream.endingFinalized = false
        try await f.begin()
        f.audio.speak(5)
        await f.coordinator.end()
        #expect(f.inserted == ["LE COLIS PART DEMAIN MATIN."])
        #expect(try f.trace()?.transcriptSource == .file)
    }

    /// Régression : sans connexion ou sans réponse, le texte brut partait en silence, sans dates, nombres ni grammaire.
    /// Dictée courte déjà propre : le modèle est appelé comme avant, la trace note seulement s'il a servi à quelque chose.
    @Test(arguments: [true, false]) func aCleanShortDictationIsOnlyObserved(_ unchanged: Bool) async throws {
        let hearing = EndHearing()
        let f = try EndFixture(settings: { $0.verifyWithFile = true }, dependencies: { $0.makeLocalHearing = { _ in hearing } })
        defer { f.dispose() }
        f.stream.text = "Je passe te voir demain matin."
        hearing.text = "je passe te voir demain matin"
        f.correct = { text, _ in
            var outcome = EndFixture.corrected(text)
            if unchanged { outcome.text = text }
            return outcome
        }
        try await f.begin()
        await f.coordinator.end()
        #expect(f.asked == [f.stream.text])
        #expect(f.inserted == [unchanged ? f.stream.text : f.stream.text.uppercased()])
        let trace = try #require(try f.trace())
        #expect(trace.modelAvoidable == true)
        #expect(trace.modelAvoidableSameText == unchanged)
    }

    /// Une seconde écoute différente, ou un nombre : la règle demande le modèle, et la comparaison n'a pas lieu.
    @Test(arguments: [("Je passe te voir demain matin.", "je passe te boire demain matin"), ("Je passe dans trois jours.", "je passe dans trois jours")])
    func aDoubtfulDictationNeedsTheModel(_ said: String, _ heard: String) async throws {
        let hearing = EndHearing()
        let f = try EndFixture(settings: { $0.verifyWithFile = true }, dependencies: { $0.makeLocalHearing = { _ in hearing } })
        defer { f.dispose() }
        f.stream.text = said
        f.fileText = said
        hearing.text = heard
        try await f.begin()
        await f.coordinator.end()
        let trace = try #require(try f.trace())
        #expect(trace.modelAvoidable == false)
        #expect(trace.modelAvoidableSameText == nil)
    }

    @Test func aTextPastedWithoutCorrectionIsFinishedHereAndSaidOnce() async throws {
        let online = OSAllocatedUnfairLock(initialState: false)
        let f = try EndFixture(dependencies: { $0.isOnline = { online.withLock { $0 } } })
        defer { f.dispose() }
        f.stream.text = "Faut inspecter le toit."
        func dictate() async throws {
            try await f.begin()
            #expect(!f.coordinator.uncorrected)
            await f.coordinator.end()
        }
        try await dictate()
        #expect(f.inserted == ["Il faut inspecter le toit."])
        #expect(f.asked.isEmpty)
        #expect(f.coordinator.uncorrected)
        #expect(try f.trace()?.uncorrected == true)
        #expect(f.coordinator.notice == "Hors connexion : texte collé sans relecture.")
        // Même panne : une seule annonce.
        try await dictate()
        #expect(f.coordinator.uncorrected && f.coordinator.notice == nil)
        // Le service revient, puis plus aucun ne répond : c'est une autre panne.
        online.withLock { $0 = true }
        try await dictate()
        #expect(!f.coordinator.uncorrected && f.coordinator.notice == nil)
        #expect(try f.trace()?.uncorrected == nil)
        f.correct = { text, request in
            var outcome = TextCleaner.withoutCorrection(text, request: request)
            outcome.usage = UsageEvent(api: .deepSeekCleanup, model: CleanupModel.deepSeek, costUSD: nil, succeeded: false, failureCause: .serverError)
            return outcome
        }
        try await dictate()
        #expect(f.inserted.last == "Il faut inspecter le toit.")
        #expect(f.coordinator.notice == "Aucun service de relecture ne répond : texte collé tel que tu l'as dit.")
    }
}
