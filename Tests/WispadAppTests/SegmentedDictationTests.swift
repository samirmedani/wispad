import Foundation
import os
import Testing
@testable import WispadApp
@testable import WispadCore

/// Longue dictée corrigée par phrases, du premier mot au collage. Le service simulé retire les « euh » et rend un brouillon, comme
/// le vrai ; les trois phrases forment 38 mots.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(1)))
struct SegmentedDictationTests {
    private static let first = "Le plombier passe euh jeudi matin pour réparer la fuite de la cuisine."
    private static let second = "Les voisins gardent euh les clés de la maison jusqu'à dimanche prochain."
    private static let third = "Je te rappelle euh demain soir pour en parler avec toute la famille."
    private static let whole = [first, second, third].joined(separator: " ")

    private static func cleaned(_ text: String) -> String { text.replacingOccurrences(of: "euh ", with: "") }

    private static func answer(_ text: String) -> CleanupOutcome {
        var outcome = CleanupOutcome(text: cleaned(text), usage: UsageEvent(api: .deepSeekCleanup, model: CleanupModel.deepSeek, costUSD: 0.00001))
        outcome.draft = cleaned(text)
        return outcome
    }

    private static func failure(_ text: String) -> CleanupOutcome {
        CleanupOutcome(text: text, usage: UsageEvent(api: .deepSeekCleanup, model: CleanupModel.deepSeek, costUSD: nil, succeeded: false,
                                                     failureCause: .timeout), uncorrected: true)
    }

    private func fixture(settings: (inout AppSettings) -> Void = { _ in }, dependencies: (inout AppDependencies) -> Void = { _ in }) throws -> EndFixture {
        let f = try EndFixture(settings: settings, dependencies: dependencies)
        f.correct = { text, _ in Self.answer(text) }
        return f
    }

    /// La voix ne s'arrête pas : le moteur fige ses phrases au fil de l'eau.
    private func say(_ text: String, to stream: EndStream) {
        stream.text = text
        stream.onSettled?(text)
    }

    @Test func releaseOnlyWaitsForTheLastWords() async throws {
        let f = try fixture()
        defer { f.dispose() }
        try await f.begin()
        say(Self.first + " " + Self.second, to: f.stream)
        try await f.wait { f.asked == [Self.first] }
        say(Self.whole, to: f.stream)
        try await f.wait { f.asked == [Self.first, Self.second] }
        await f.coordinator.end()
        #expect(f.asked == [Self.first, Self.second, Self.third])
        #expect(f.inserted == [Self.cleaned(Self.whole)])
        let trace = try #require(try f.trace())
        #expect(trace.segments == SegmentTrace(kept: 2, returned: 0, remainingWords: 13))
        #expect(trace.preparations?.map(\.reason) == [.segment, .segment, .release])
        #expect(trace.preparations?.map(\.fate) == [.used, .used, .used])
        #expect(trace.calls.filter { $0.api == .deepSeekCleanup }.count == 3)
    }

    /// Quota gratuit compté au jour : ni les phrases, ni les pauses, ni l'arrêt ne le dépensent, seul le texte retenu part.
    @Test func aDailyQuotaIsSpentOncePerDictation() async throws {
        let f = try fixture(settings: { $0.cleanupChoice = .groqOSS })
        defer { f.dispose() }
        try await f.begin()
        for heard in [Self.first + " " + Self.second, Self.whole] {
            say(heard, to: f.stream)
            f.audio.speak(0.2)
            f.audio.pause()
            f.stream.onPartial?(heard)
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(f.asked.isEmpty)
        await f.coordinator.end()
        #expect(f.asked == [Self.whole])
        #expect(f.inserted == [Self.cleaned(Self.whole)])
        #expect(try #require(try f.trace()).preparations == nil)
    }

    /// La demande de chaque passage dit ce qui le précède, et porte le reste du contexte.
    @Test func everyPassageKnowsWhatComesBefore() async throws {
        let f = try fixture()
        defer { f.dispose() }
        var before: [String?] = []
        f.correct = { text, request in
            before.append(request.textBeforeCursor)
            #expect(request.transcript == text)
            #expect(request.appName == "Éditeur fictif")
            return Self.answer(text)
        }
        try await f.begin()
        say(Self.first + " " + Self.second, to: f.stream)
        try await f.wait { f.asked.count == 1 }
        say(Self.whole, to: f.stream)
        try await f.wait { f.asked.count == 2 }
        await f.coordinator.end()
        #expect(before == [nil, Self.first, Self.first + " " + Self.second])
    }

    /// Une correction préparée à une pause devient celle de la phrase que la suite fige : elle n'est pas demandée deux fois, et un mot
    /// nouveau ne l'annule pas.
    @Test func thePauseAfterASentencePaysForIt() async throws {
        let f = try fixture()
        defer { f.dispose() }
        let answers = AsyncResult<Void>()
        f.correct = { text, _ in
            try? await answers.value()
            return Self.answer(text)
        }
        let opening = Self.first + " " + Self.second
        try await f.begin()
        f.audio.pause()
        say(opening, to: f.stream)
        try await f.wait { f.asked == [Self.first, Self.second] }
        f.audio.speak(0.2)
        f.stream.onPartial?(opening + " Je te rappelle")
        try await Task.sleep(for: .milliseconds(50))
        say(Self.whole, to: f.stream)
        try await Task.sleep(for: .milliseconds(50))
        answers.resolve(.success(()))
        await f.coordinator.end()
        #expect(f.asked == [Self.first, Self.second, Self.third])
        #expect(f.inserted == [Self.cleaned(Self.whole)])
        let trace = try #require(try f.trace())
        #expect(trace.segments?.kept == 2)
        #expect(trace.preparations?.map(\.reason) == [.segment, .pause, .release])
        #expect(trace.preparations?.map(\.fate) == [.used, .used, .used])
    }

    /// Arrêt pendant qu'une phrase est encore en route : elle est attendue, jamais renvoyée.
    @Test func aSentenceStillInFlightAtReleaseIsWaitedFor() async throws {
        let f = try fixture()
        defer { f.dispose() }
        let late = AsyncResult<Void>()
        f.correct = { text, _ in
            if text == Self.first { try? await late.value() }
            return Self.answer(text)
        }
        try await f.begin()
        say(Self.first + " " + Self.second, to: f.stream)
        try await f.wait { f.asked == [Self.first] }
        let end = try #require(f.coordinator.endCapture())
        try await f.wait { f.asked.count == 2 }
        #expect(f.inserted.isEmpty)
        late.resolve(.success(()))
        await end.value
        #expect(f.asked == [Self.first, Self.second])
        #expect(f.inserted == [Self.cleaned(Self.first + " " + Self.second)])
    }

    @Test(arguments: [false, true]) func escapeStopsEveryPassage(_ afterRelease: Bool) async throws {
        let f = try fixture()
        defer { f.dispose() }
        let stopped = OSAllocatedUnfairLock(initialState: 0)
        f.correct = { text, _ in
            do { try await Task.sleep(for: .seconds(50)) } catch { stopped.withLock { $0 += 1 } }
            var outcome = Self.failure(text)
            outcome.usage?.failureCause = .cancelled
            return outcome
        }
        try await f.begin()
        say(Self.first + " " + Self.second, to: f.stream)
        try await f.wait { f.asked == [Self.first] }
        let end = afterRelease ? f.coordinator.endCapture() : nil
        if afterRelease { try await f.wait { f.asked.count == 2 } }
        f.coordinator.cancel()
        await end?.value
        try await f.wait { stopped.withLock { $0 } == f.asked.count }
        #expect(f.asked.count == (afterRelease ? 2 : 1))
        #expect(f.inserted.isEmpty)
        #expect(!f.model.health.isDown(ServiceHealth.correction(.deepSeekCleanup)))
    }

    /// Une seconde dictée commence pendant que la première attend encore : chacune garde ses phrases, et l'ordre du collage.
    @Test func twoDictationsInARowKeepTheirOwnSentences() async throws {
        let streams = [EndStream(), EndStream()]
        var sessions = 0
        let f = try fixture(dependencies: {
            $0.makeSession = { _ in
                sessions += 1
                return streams[sessions - 1]
            }
        })
        defer { f.dispose() }
        let late = AsyncResult<Void>()
        f.correct = { text, _ in
            if text == Self.second { try? await late.value() }
            return Self.answer(text)
        }
        await f.coordinator.begin(.toggle)
        try await streams[0].started.value()
        say(Self.first + " " + Self.second, to: streams[0])
        try await f.wait { f.asked == [Self.first] }
        let firstEnd = try #require(f.coordinator.endCapture())
        try await f.wait { f.asked == [Self.first, Self.second] }

        await f.coordinator.begin(.toggle)
        try await streams[1].started.value()
        say(Self.first + " " + Self.third, to: streams[1])
        try await f.wait { f.asked.count == 3 }
        let secondEnd = try #require(f.coordinator.endCapture())
        try await f.wait { f.asked.count == 4 }
        #expect(f.inserted.isEmpty)
        late.resolve(.success(()))
        await firstEnd.value
        await secondEnd.value
        #expect(f.asked == [Self.first, Self.second, Self.first, Self.third])
        #expect(f.inserted == [Self.cleaned(Self.first + " " + Self.second), Self.cleaned(Self.first + " " + Self.third)])
    }

    /// Refusée par le garde-fou, ou sans réponse à temps, une phrase est rendue : elle repart avec la suite, sans attendre l'arrêt.
    @Test(arguments: [true, false]) func aSentenceWithoutUsableAnswerGoesBackWithTheRest(_ refused: Bool) async throws {
        let f = try fixture()
        defer { f.dispose() }
        f.correct = { text, _ in
            guard text == Self.first else { return Self.answer(text) }
            guard refused else { return Self.failure(text) }
            var outcome = Self.answer(text)
            outcome.text = text
            outcome.draft = nil
            return outcome
        }
        try await f.begin()
        say(Self.first + " " + Self.second, to: f.stream)
        try await f.wait { f.asked == [Self.first] }
        try await Task.sleep(for: .milliseconds(50))
        say(Self.whole, to: f.stream)
        let both = Self.first + " " + Self.second
        try await f.wait { f.asked == [Self.first, both] }
        await f.coordinator.end()
        #expect(f.asked == [Self.first, both, Self.third])
        #expect(f.inserted == [Self.cleaned(Self.whole)])
        let trace = try #require(try f.trace())
        #expect(trace.segments == SegmentTrace(kept: 1, returned: 1, remainingWords: 13))
        #expect(trace.uncorrected == nil)
    }

    /// Un service muet ne se paie pas deux fois : la phrase restée sans réponse après l'arrêt est finie sur ce Mac (son « euh » s'en va).
    @Test func aServiceThatStopsAnsweringIsWaitedForOnlyOnce() async throws {
        let f = try fixture()
        defer { f.dispose() }
        let deadline = AsyncResult<Void>()
        f.correct = { text, _ in
            guard text == Self.second else { return Self.answer(text) }
            try? await deadline.value()
            return Self.failure(text)
        }
        try await f.begin()
        say(Self.first + " " + Self.second, to: f.stream)
        try await f.wait { f.asked == [Self.first] }
        say(Self.whole, to: f.stream)
        try await f.wait { f.asked == [Self.first, Self.second] }
        let end = try #require(f.coordinator.endCapture())
        try await f.wait { f.asked.count == 3 }
        deadline.resolve(.success(()))
        await end.value
        #expect(f.asked == [Self.first, Self.second, Self.third])
        #expect(f.inserted == [Self.cleaned(Self.whole)])
        #expect(try f.trace()?.uncorrected == true)
    }

    /// Deux phrases sans réponse : la dictée repart en un seul appel, chez le relais si le service est mis de côté.
    @Test func twoFailuresGoBackToOneCall() async throws {
        let f = try fixture()
        defer { f.dispose() }
        f.correct = { [weak f] text, _ in (f?.asked.count ?? 0) <= 2 ? Self.failure(text) : Self.answer(text) }
        try await f.begin()
        say(Self.first + " " + Self.second, to: f.stream)
        try await f.wait { f.asked.count == 1 }
        try await Task.sleep(for: .milliseconds(50))
        say(Self.whole, to: f.stream)
        try await f.wait { f.asked.count == 2 }
        try await Task.sleep(for: .milliseconds(50))
        #expect(f.model.health.isDown(ServiceHealth.correction(.deepSeekCleanup)))
        await f.coordinator.end()
        #expect(f.asked.last == Self.whole)
        #expect(f.asked.count == 3)
        #expect(f.inserted == [Self.cleaned(Self.whole)])
        #expect(try f.trace()?.segments?.whole == .failures)
    }

    /// La seconde écoute n'entend un passage qu'après le départ de sa phrase : elle seule est corrigée à nouveau.
    @Test func aPassageHeardDifferentlyLaterIsCorrectedAgain() async throws {
        let hearing = EndHearing()
        let f = try fixture(settings: { $0.verifyWithFile = true }, dependencies: { $0.makeLocalHearing = { _ in hearing } })
        defer { f.dispose() }
        var divergences: [[LocalDivergence]] = []
        f.correct = { text, request in
            divergences.append(request.localDivergences)
            return Self.answer(text)
        }
        let heard = "Le voisin repeint euh la porte du garage avant la fin du mois."
        let said = [heard, Self.second, Self.third].joined(separator: " ")
        hearing.text = [heard, Self.second].joined(separator: " ")
        try await f.begin()
        say(heard + " " + Self.second, to: f.stream)
        try await f.wait { f.asked == [heard] }
        say(said, to: f.stream)
        try await f.wait { f.asked == [heard, Self.second] }
        hearing.text = said.replacingOccurrences(of: "repeint", with: "répare")
        await f.coordinator.end()
        #expect(f.asked == [heard, Self.second, heard, Self.third])
        #expect(divergences.map(\.count) == [0, 0, 1, 0])
        #expect(f.inserted == [Self.cleaned(said)])
    }

    /// L'enregistrement contredit une phrase : les autres gardent leur correction.
    @Test func aRecordingThatChangesOneSentenceOnlyCorrectsThatOne() async throws {
        let f = try fixture(settings: { $0.verifyWithFile = true })
        defer { f.dispose() }
        let changed = "Le serrurier passe euh jeudi matin pour réparer la fuite de la cuisine."
        f.fileText = [changed, Self.second, Self.third].joined(separator: " ")
        var alternatives: [String: String?] = [:]
        f.correct = { text, request in
            alternatives[text] = request.alternativeTranscript
            return Self.answer(text)
        }
        try await f.begin()
        say(Self.first + " " + Self.second, to: f.stream)
        try await f.wait { f.asked == [Self.first] }
        say(Self.whole, to: f.stream)
        try await f.wait { f.asked == [Self.first, Self.second] }
        await f.coordinator.end()
        #expect(f.asked == [Self.first, Self.second, Self.third, changed])
        #expect(alternatives[changed] == Self.first)
        #expect(f.inserted == [Self.cleaned(f.fileText)])
        #expect(try f.trace()?.segments == SegmentTrace(kept: 1, returned: 1, remainingWords: 26))
    }

    /// « Efface tout » porte sur ce qui précède : seule la dictée entière permet de le comprendre.
    @Test func erasingGoesBackToOneCall() async throws {
        let f = try fixture()
        defer { f.dispose() }
        try await f.begin()
        say(Self.first + " " + Self.second, to: f.stream)
        try await f.wait { f.asked == [Self.first] }
        let restarted = [Self.first, Self.second, "Non, efface tout, on verra ça la semaine prochaine avec le propriétaire."].joined(separator: " ")
        say(restarted, to: f.stream)
        try await Task.sleep(for: .milliseconds(50))
        await f.coordinator.end()
        #expect(f.asked == [Self.first, restarted])
        #expect(f.inserted == [Self.cleaned(restarted)])
        #expect(try f.trace()?.segments?.whole == .erased)
    }

    /// Une correction coupée, ou une consigne sur du texte sélectionné, ne part jamais par phrases.
    @Test func nothingLeavesDuringSpeechWhenCorrectionIsOff() async throws {
        let f = try fixture(settings: { $0.cleanupEnabled = false })
        defer { f.dispose() }
        try await f.begin()
        say(Self.first + " " + Self.second, to: f.stream)
        say(Self.whole, to: f.stream)
        try await Task.sleep(for: .milliseconds(50))
        await f.coordinator.end()
        #expect(f.asked.isEmpty)
        #expect(f.inserted == [Self.whole])
    }

    /// Coupée pendant la dictée, la correction ne colle rien de ce qu'elle avait préparé.
    @Test func correctionTurnedOffWhileSpeakingPastesTheSpokenText() async throws {
        let f = try fixture()
        defer { f.dispose() }
        try await f.begin()
        say(Self.first + " " + Self.second, to: f.stream)
        try await f.wait { f.asked == [Self.first] }
        f.model.settings.cleanupEnabled = false
        await f.coordinator.end()
        #expect(f.asked == [Self.first])
        #expect(f.inserted == [Self.first + " " + Self.second])
    }
}
