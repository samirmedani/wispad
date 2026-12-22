import Foundation
import Testing
@testable import WispadCore

/// Service de correction qui tarde, sature ou refuse : le relais prend la suite sans attendre, et la cause est retenue.
struct CleanupRelayTests {
    private static let said = "le train part à midi"
    private static let first = "Le train part à midi.", second = "Le train part à midi !"
    /// Soixante mots : le premier service a le temps d'écrire sans avoir fini.
    private static let long = Array(repeating: "le train part à midi et arrive à quatre heures", count: 6).joined(separator: " ")

    /// DeepSeek tenu pour très rapide sur ce Mac : il est vite en retard.
    private static func impatient() -> SpeechRequest {
        var speech = CleanupServiceStub.speech()
        speech.cleanupPaces = [CleanupModel.deepSeek: CleanupPace(typical: 20, slow: 50)]
        return speech
    }

    private static func services(_ deepSeek: CleanupServiceStub.Script, relay: String = second) -> CleanupServiceStub {
        CleanupServiceStub([CleanupServiceStub.deepSeek: [deepSeek], CleanupServiceStub.openAI: [.init(lines: CleanupServiceStub.chat(relay))]])
    }

    /// Muet au-delà de sa durée normale : le relais est appelé à son tour, répond, et la panne est comptée.
    @Test func aSilentServiceIsReplacedAndCountedAsLate() async throws {
        let stub = Self.services(.init(delay: 60))
        let outcome = await stub.clean(Self.said, speech: Self.impatient())
        #expect(outcome.text == Self.second)
        #expect(outcome.fallback == "OpenAI")
        #expect(outcome.replaced == "DeepSeek")
        #expect(outcome.usage?.fallback == APIFallback(fromAPI: .deepSeekCleanup, stage: .correction, reason: .requestFailed))
        #expect(outcome.failedUsages.map(\.api) == [.deepSeekCleanup])
        #expect(outcome.failedUsages.first?.failureCause == .timeout)
    }

    /// En train d'écrire, mais lentement : la réponse la plus rapide sert, sans parler de panne ni la compter.
    @Test func aSlowerServiceIsOvertakenWithoutBeingBlamed() async throws {
        let stub = Self.services(.init(lines: CleanupServiceStub.chat(Self.long), gap: 0.1), relay: Self.long)
        let outcome = await stub.clean(Self.long, speech: Self.impatient())
        #expect(outcome.usage?.api == .openAICleanup)
        #expect(outcome.usage?.succeeded == true)
        #expect(outcome.usage?.fallback == nil)
        #expect(outcome.fallback == nil)
        #expect(outcome.failedUsages.map(\.failureCause) == [.cancelled])
        #expect(!outcome.uncorrected)
    }

    /// Personne n'attend encore une correction préparée à une pause ; un relais en pause ou gratuit au jour n'aide pas non plus.
    @Test(arguments: ["pause de la voix", "relais en pause", "relais au quota quotidien", "sans relais"])
    func aSlowServiceIsLeftAloneWhenASecondCallWouldBeWasted(reason: String) async throws {
        var speech = Self.impatient()
        switch reason {
        case "pause de la voix": speech.overlapsSlowCleanup = false
        case "relais en pause": speech.pausedCleanups = [.openAICleanup]
        case "relais au quota quotidien": speech.cleanupRelay = .groqOSS
        default: speech.cleanupRelay = .off
        }
        let stub = Self.services(.init(lines: CleanupServiceStub.chat(Self.first), delay: 0.4))
        let outcome = await stub.clean(Self.said, speech: speech)
        #expect(outcome.text == Self.first)
        #expect(stub.calls.map(\.host) == [CleanupServiceStub.deepSeek])
    }

    /// Les deux services échouent : chaque appel garde sa cause, et le texte dit est rendu avec les finitions du Mac.
    @Test func whenBothFailEveryCallKeepsItsCause() async throws {
        let stub = CleanupServiceStub([CleanupServiceStub.deepSeek: [.init(status: 402)], CleanupServiceStub.openAI: [.init(status: 503)]])
        let outcome = await stub.clean(Self.said)
        #expect(outcome.uncorrected)
        #expect(outcome.failedUsages.map(\.failureCause) == [.keyRejected])
        #expect(outcome.usage?.failureCause == .serverError)
    }

    /// Un service saturé dit quand revenir : l'attente suit l'appel jusqu'à la santé du service.
    @Test func aSaturatedServiceSaysWhenToComeBack() async throws {
        let stub = Self.services(.init(status: 429, headers: ["Retry-After": "120"]))
        let outcome = await stub.clean(Self.said)
        #expect(outcome.text == Self.second)
        let failed = try #require(outcome.failedUsages.first)
        #expect(failed.failureCause == .rateLimited)
        #expect(failed.retryAfter == 120)
        var health = ServiceHealth()
        let service = ServiceHealth.correction(failed.api), now = Date()
        health.record(service, succeeded: false, cause: failed.failureCause, retryAfter: failed.retryAfter, at: now)
        #expect(health.isDown(service, now: now.addingTimeInterval(119)))
        #expect(!health.isDown(service, now: now.addingTimeInterval(121)))
    }

    @Test func waitingTimesAreReadInEveryForm() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func wait(_ status: Int, _ headers: [String: String]) -> Double? {
            TextCleaner.wait(HTTPURLResponse(url: URL(string: "https://exemple.invalid")!, statusCode: status, httpVersion: nil, headerFields: headers)!, now: now)
        }
        #expect(wait(429, ["Retry-After": "2.5"]) == 2.5)
        #expect(wait(503, ["retry-after": "Fri, 15 Jan 2027 08:01:00 GMT"]) == 60)
        // OpenRouter : l'heure de réouverture, en millisecondes.
        #expect(wait(429, ["X-RateLimit-Reset": "1800000030000"]) == 30)
        #expect(wait(429, ["Retry-After": "bientôt"]) == nil)
        #expect(wait(429, ["Retry-After": "0"]) == nil)
        #expect(wait(429, [:]) == nil)
        #expect(wait(500, ["Retry-After": "10"]) == nil)
    }

    /// Un modèle qui a refusé son réglage de réflexion ne le reçoit plus : pas de requête refusée à chaque dictée.
    @Test func aRefusedReasoningSettingIsNotSentAgain() async throws {
        let stub = CleanupServiceStub([CleanupServiceStub.openAI: [.init(status: 400), .init(lines: CleanupServiceStub.chat(Self.first))]])
        var speech = CleanupServiceStub.speech(choice: .openAIMini, relay: .off)
        let outcome = await stub.clean(Self.said, speech: speech)
        #expect(outcome.text == Self.first)
        #expect(outcome.usage?.retryOf == outcome.failedUsages.first?.id)
        speech.refusedReasoning = [CleanupModel.openAIFallback]
        _ = await stub.clean(Self.said, speech: speech)
        #expect(stub.calls.map { $0.json["reasoning_effort"] as? String } == ["none", nil, nil])
    }
}

struct CleanupPaceTests {
    private static func call(_ model: String, _ milliseconds: Int, output: Int = 100, succeeded: Bool = true) -> UsageEvent {
        UsageEvent(api: .deepSeekCleanup, model: model, tokens: TokenUsage(input: 500, output: output), costUSD: 0, latencyMs: milliseconds, succeeded: succeeded)
    }

    /// La durée d'une correction dépend de sa longueur : seule la partie fixe se compare d'un modèle à l'autre.
    @Test func thePaceLeavesOutTheTimeSpentWriting() {
        let events = (0..<10).map { Self.call("fictif", 650 + $0 * 10, output: 100) } + (0..<10).map { Self.call("fictif", 1_000 + $0 * 10, output: 200) }
        // 300 à 390 ms de temps fixe dans les deux cas.
        #expect(CleanupPace.measure(events)["fictif"] == CleanupPace(typical: 350, slow: 390))
        // 330 octets : environ 100 jetons, 350 ms d'écriture.
        #expect(abs(CleanupPace(typical: 500, slow: 1_000).patience(bytes: 330) - 1.35) < 0.001)
    }

    @Test func fewOrFailedCallsMeasureNothing() {
        #expect(CleanupPace.measure((0..<9).map { _ in Self.call("fictif", 600) }).isEmpty)
        #expect(CleanupPace.measure((0..<30).map { _ in Self.call("fictif", 600, succeeded: false) }).isEmpty)
    }

    /// Les derniers appels seulement : un service redevenu rapide n'est pas jugé sur sa semaine lente.
    @Test func onlyTheLatestCallsCount() {
        let events = (0..<40).map { _ in Self.call("fictif", 700) } + (0..<200).map { _ in Self.call("fictif", 4_000) }
        #expect(CleanupPace.measure(events)["fictif"] == CleanupPace(typical: 350, slow: 350))
    }
}

struct ServicePauseTests {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private let claude = ServiceHealth.correction(.anthropicCleanup)

    /// Clé refusée ou crédit épuisé : réessayer ne servirait à rien, le relais prend la suite dès la dictée suivante.
    @Test func aRejectedKeyPausesAtOnceAndIsNotProbed() {
        var health = ServiceHealth()
        health.record(claude, succeeded: false, cause: .keyRejected, at: start)
        #expect(health.isDown(claude, now: start))
        #expect(health.probeable(now: start).isEmpty)
        #expect(!health.isDown(claude, now: start.addingTimeInterval(ServiceHealth.pauseSeconds + 1)))
        // Nouvelle clé : l'ancien refus est oublié.
        health.clear(claude)
        #expect(health.downServices(now: start).isEmpty)
    }

    /// Deux pannes de suite : le contrôle d'arrière-plan peut le rétablir avant la fin.
    @Test func anOutageIsProbedEveryMinute() {
        var health = ServiceHealth()
        for _ in 0..<2 { health.record(claude, succeeded: false, cause: .serverError, at: start) }
        #expect(health.probeable(now: start) == [claude])
        health.record(claude, succeeded: true)
        #expect(health.downServices(now: start).isEmpty)
    }

    /// Une attente annoncée est respectée, dans la limite d'un jour, puis le service est réessayé.
    @Test func anAnnouncedWaitIsBelievedForADayAtMost() {
        var health = ServiceHealth()
        health.record(claude, succeeded: false, cause: .rateLimited, retryAfter: 1e9, at: start)
        #expect(health.probeable(now: start).isEmpty)
        #expect(health.isDown(claude, now: start.addingTimeInterval(86_000)))
        #expect(!health.isDown(claude, now: start.addingTimeInterval(87_000)))
    }
}

struct CorrectionProbeTests {
    private static func answer(_ status: Int, _ body: String = "{}") -> TextCleaner.HTTPTransport {
        { request in
            (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
        }
    }

    /// Claude se contrôle à son format, sur le modèle choisi, avec sa clé.
    @Test func everyServiceIsProbedInItsOwnFormat() async throws {
        let sent = AsyncResult<URLRequest>()
        let reply = Self.answer(200, #"{"content":[{"type":"text","text":"OK"}],"stop_reason":"end_turn","usage":{"input_tokens":12,"output_tokens":2}}"#)
        let answer = await HealthProbe.correction(.anthropicCleanup, speech: CleanupServiceStub.speech(choice: .claudeHaiku)) { request in
            sent.resolve(.success(request))
            return try await reply(request)
        }
        #expect(answer?.answered == true)
        #expect(answer?.usages.first?.tokens == TokenUsage(input: 12, output: 2))
        let request = try await sent.value()
        #expect(request.url == AnthropicAPI.messagesURL)
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer fixture-choice")
    }

    /// Quota quotidien : la liste des modèles, gratuite, suffit à savoir si le service répond.
    @Test func aDailyQuotaIsNotSpentOnProbes() async throws {
        let sent = AsyncResult<URLRequest>()
        let answer = await HealthProbe.correction(.groqCleanup, speech: CleanupServiceStub.speech(choice: .groqOSS)) { request in
            sent.resolve(.success(request))
            return try await Self.answer(200)(request)
        }
        #expect(answer == HealthProbe.Answer(answered: true))
        let request = try await sent.value()
        #expect(request.url?.absoluteString == "https://api.groq.com/openai/v1/models" && request.httpMethod == "GET")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer fixture-choice")
    }

    /// Un modèle qui n'a eu le temps que de réfléchir répond quand même.
    @Test func aReplyCutBeforeItsFirstWordStillProvesTheServiceIsBack() async throws {
        let cut = #"{"choices":[{"message":{"content":""},"finish_reason":"length"}],"usage":{"prompt_tokens":9,"completion_tokens":16}}"#
        #expect(await HealthProbe.correction(.deepSeekCleanup, speech: CleanupServiceStub.speech(), transport: Self.answer(200, cut))?.answered == true)
        #expect(await HealthProbe.correction(.deepSeekCleanup, speech: CleanupServiceStub.speech(), transport: Self.answer(200))?.answered == false)
    }

    /// Modèle de ce Mac : la liste de ses modèles, sans le charger ni rien compter.
    @Test func theLocalModelIsProbedWithoutLoadingIt() async throws {
        var speech = CleanupServiceStub.speech(choice: CleanupChoice(account: CleanupModel.localAccount, model: "fictif"))
        speech.chosenCleanupKey = CleanupModel.ollamaURL
        let sent = AsyncResult<URLRequest>()
        let answer = await HealthProbe.correction(.localCleanup, speech: speech) { request in
            sent.resolve(.success(request))
            return (Data(), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
        #expect(answer == HealthProbe.Answer(answered: true))
        #expect(try await sent.value().url?.absoluteString == "http://localhost:11434/v1/models")
    }

    /// Un service qui ne corrige plus (autre modèle choisi) n'est pas appelé.
    @Test func aServiceOutOfTheChainIsNotProbed() async {
        let answer = await HealthProbe.correction(.anthropicCleanup, speech: CleanupServiceStub.speech()) { _ in throw URLError(.badURL) }
        #expect(answer == nil)
    }
}
