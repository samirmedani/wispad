import Foundation
import Testing
import XCTest
@testable import WispadCore

/// OpenRouter et Groq, au format d'OpenAI : leur requête, leurs pannes et leur prix. Services simulés, clés fabriquées.
struct CompatibleCleanupTests {
    private typealias Stub = CleanupServiceStub
    private static let openRouter = "openrouter.ai", groq = "api.groq.com"
    private static let said = "le train part à midi", corrected = "Le train part à midi."

    private static func speech(_ choice: CleanupChoice, relay: CleanupChoice = .off) -> SpeechRequest { Stub.speech(choice: choice, relay: relay) }
    private static func host(_ choice: CleanupChoice) -> String { choice == .groqOSS ? groq : openRouter }

    // MARK: Requêtes

    /// Le même hébergeur d'abord, à chaque dictée : il garde la consigne en cache. Aucun qui garde les textes.
    @Test func openRouterAsksTheSameHostsFirst() async throws {
        let speech = Self.speech(.openRouterDeepSeek)
        #expect(TextCleaner.routes(speech).first?.url.absoluteString == "https://openrouter.ai/api/v1/chat/completions")
        let stub = Stub([Self.openRouter: [.init(lines: Stub.chat(Self.corrected))]])
        #expect(await stub.clean(Self.said, speech: speech).text == Self.corrected)
        let call = try #require(stub.calls.first), body = call.json
        #expect(call.authorization == "Bearer fixture-choice")
        #expect(body["model"] as? String == "deepseek/deepseek-v4.1-flash-1214")
        #expect((body["reasoning"] as? [String: String]) == ["effort": "none"])
        #expect(body["max_tokens"] as? Int == 400 && body["temperature"] as? Int == 0 && body["stream"] as? Bool == true)
        let hosts = try #require(body["provider"] as? [String: Any])
        #expect(hosts["order"] as? [String] == ["baseten", "fireworks", "particle-ai"])
        #expect(hosts["data_collection"] as? String == "deny" && hosts["allow_fallbacks"] as? Bool == true)
        // Il donne toujours ses compteurs : les demander est un réglage abandonné.
        #expect(body["stream_options"] == nil)
    }

    /// Sa réflexion, qu'il ne coupe pas, ne prend pas la place du texte dans le plafond.
    @Test func groqLeavesRoomForItsReasoning() async throws {
        let speech = Self.speech(.groqOSS)
        #expect(TextCleaner.routes(speech).first?.url.absoluteString == "https://api.groq.com/openai/v1/chat/completions")
        let thinking = Stub.line(["choices": [["delta": ["reasoning": "Voyons"]]]])
        let stub = Stub([Self.groq: [.init(lines: [thinking] + Stub.chat(Self.corrected))]])
        #expect(await stub.clean(Self.said, speech: speech).text == Self.corrected)
        let body = try #require(stub.calls.first).json
        #expect(body["model"] as? String == "openai/gpt-oss-120b")
        #expect(body["reasoning_effort"] as? String == "low")
        #expect(body["max_completion_tokens"] as? Int == 900 && body["max_tokens"] == nil)
        #expect((body["stream_options"] as? [String: Bool]) == ["include_usage": true])
    }

    // MARK: Pannes

    struct Outage: Sendable, CustomTestStringConvertible {
        var testDescription: String
        var script: CleanupServiceStub.Script
        var cause: APIFailureCause
        var retryAfter: Double?
    }

    private static let outages: [Outage] = [
        Outage(testDescription: "clé refusée", script: .init(status: 401, lines: [#"{"error":{"message":"Invalid API Key","code":"invalid_api_key"}}"#]),
               cause: .keyRejected),
        Outage(testDescription: "crédit épuisé", script: .init(status: 402), cause: .keyRejected),
        Outage(testDescription: "trop long pour le quota", script: .init(status: 413), cause: .refused),
        Outage(testDescription: "quota atteint", script: .init(status: 429, headers: ["Retry-After": "7"]), cause: .rateLimited, retryAfter: 7),
        Outage(testDescription: "aucun hébergeur", script: .init(status: 503), cause: .serverError),
        Outage(testDescription: "flux coupé", script: .init(lines: Stub.chat(corrected, stop: nil)), cause: .badResponse),
        Outage(testDescription: "erreur en plein flux", script: .init(lines: Stub.chat(corrected, stop: nil, words: 2) + [
            Stub.line(["error": ["code": 502, "message": "Provider disconnected"], "choices": [["delta": ["content": ""], "finish_reason": "error"]]])
        ]), cause: .serverError)
    ]

    @Test(arguments: [CleanupChoice.openRouterDeepSeek, .groqOSS], outages)
    func anOutageGoesToTheRelayWithItsCause(_ choice: CleanupChoice, _ outage: Outage) async throws {
        let stub = Stub([Self.host(choice): [outage.script], Stub.openAI: [.init(lines: Stub.chat(Self.corrected))]])
        let outcome = await stub.clean(Self.said, speech: Self.speech(choice, relay: .openAIMini))
        #expect(outcome.text == Self.corrected)
        #expect(outcome.fallback == "OpenAI" && outcome.replaced == choice.providerName)
        #expect(outcome.failedUsages.map(\.failureCause) == [outage.cause])
        #expect(outcome.failedUsages.first?.retryAfter == outage.retryAfter)
        #expect(stub.calls(Self.host(choice)).count == 1)
    }

    /// OpenRouter garde la connexion avec des commentaires : ils ne cassent pas une réponse, et ne passent pas pour un signe de vie.
    @Test func commentsNeitherBreakAReplyNorHideASilence() async {
        let comment = ": OPENROUTER PROCESSING"
        let stub = Stub([
            Self.openRouter: [.init(lines: [comment, ""] + Stub.chat(Self.corrected).flatMap { [$0, "", comment] }),
                              .init(lines: Array(repeating: comment, count: 600), gap: 0.1)],
            Stub.openAI: [.init(lines: Stub.chat(Self.corrected))]
        ])
        let speech = Self.speech(.openRouterDeepSeek, relay: .openAIMini)
        let answered = await stub.clean(Self.said, speech: speech)
        #expect(answered.text == Self.corrected && answered.usage?.api == .openRouterCleanup)
        let silent = await stub.clean(Self.said, speech: speech)
        #expect(silent.fallback == "OpenAI" && silent.failedUsages.first?.failureCause == .timeout)
    }

    // MARK: Prix

    /// OpenRouter dit le prix de chaque appel, selon l'hébergeur qui a répondu : il vaut mieux que le tarif publié. Groq est gratuit.
    @Test func thePriceIsTheOneTheServiceGives() async throws {
        let usage: [String: Any] = ["prompt_tokens": 6_000, "completion_tokens": 10, "prompt_tokens_details": ["cached_tokens": 5_000]]
        func reply(_ usage: [String: Any]) -> CleanupServiceStub.Script {
            .init(lines: Stub.chat(Self.corrected, stop: nil) + [Stub.line(["choices": [["delta": [:], "finish_reason": "stop"]]]),
                                                                 Stub.line(["choices": [], "usage": usage]), "data: [DONE]"])
        }
        let stub = Stub([Self.openRouter: [reply(usage.merging(["cost": 0.00042]) { $1 }), reply(usage), .init(status: 503)],
                         Self.groq: [reply(usage), .init(status: 429)]])
        let paid = Self.speech(.openRouterDeepSeek), free = Self.speech(.groqOSS)
        let given = try #require(await stub.clean(Self.said, speech: paid).usage)
        #expect(abs(try #require(given.costUSD) - 0.00042) < 1e-9)
        #expect(given.tokens == TokenUsage(input: 1_000, cachedInput: 5_000, output: 10))
        let listed = try #require(await stub.clean(Self.said, speech: paid).usage?.costUSD)
        #expect(abs(listed - 0.000285) < 1e-9)
        #expect(await stub.clean(Self.said, speech: paid).usage?.costUSD == nil)
        #expect(await stub.clean(Self.said, speech: free).usage?.costUSD == 0)
        #expect(await stub.clean(Self.said, speech: free).usage?.costUSD == 0)
    }

    // MARK: Choix

    /// Une clé gratuite suffit à corriger ; un service sans quota quotidien passe avant elle, et l'ordre habituel ne change pas.
    @Test func aFreeKeyAloneIsEnoughToCorrect() {
        var speech = SpeechRequest(provider: .xai, liveModel: "fixture", fileModel: "fixture", apiKey: "", language: .french, keyterms: [], prompt: "")
        func providers() -> [String] { TextCleaner.services(speech).map(\.provider) }
        #expect(providers().isEmpty && !TextCleaner.isFrugal(speech))
        speech.cleanupKeys = [CleanupModel.groqAccount: "fixture-groq"]
        #expect(TextCleaner.services(speech) == [CleanupService(provider: "Groq", model: CleanupModel.groqOSS)])
        #expect(TextCleaner.isFrugal(speech))
        speech.cleanupKeys[CleanupModel.openRouterAccount] = "fixture-openrouter"
        #expect(providers() == ["OpenRouter"] && !TextCleaner.isFrugal(speech))
        speech.cleanupKey = "fixture-ds"
        #expect(providers() == ["DeepSeek"])
        // Groq en relais ne compte ses corrections que lorsqu'il sert.
        speech.cleanupRelay = .groqOSS
        speech.relayCleanupKey = "fixture-groq"
        #expect(providers() == ["DeepSeek", "Groq"] && !TextCleaner.isFrugal(speech))
        speech.pausedCleanups = [.deepSeekCleanup]
        #expect(TextCleaner.isFrugal(speech))
    }

    @Test func everyServiceOfTheTableIsToldApart() throws {
        let all = CleanupProvider.all
        #expect(Set(all.map(\.account)).count == all.count && Set(all.map(\.api)).count == all.count && Set(all.map(\.name)).count == all.count)
        for choice in CleanupChoice.models {
            let account = try #require(choice.account), model = try #require(choice.model), service = try #require(CleanupProvider.of(account: account))
            #expect(CleanupChoice(rawValue: choice.rawValue) == choice)
            #expect(CleanupChoice(account: account, model: model) == choice)
            #expect(CleanupChoice(providerName: service.name, model: model) == choice)
            #expect(service.isFree || TextModelCatalog.costPerHundred(model) != nil)
        }
    }

    /// La liste d'OpenRouter se lit sans clé : elle accepterait n'importe quoi. Les deux services ne proposent que leur modèle d'origine.
    @Test func aKeyIsCheckedWhereItCanBeRefused() {
        let openRouter = CleanupModel.openRouterAccount, groq = CleanupModel.groqAccount
        #expect(CleanupProvider.of(account: openRouter)?.keyCheckURL?.absoluteString == "https://openrouter.ai/api/v1/key")
        #expect(CleanupProvider.of(account: groq)?.keyCheckURL?.absoluteString == "https://api.groq.com/openai/v1/models")
        #expect(CleanupProvider.of(account: CleanupModel.localAccount)?.keyCheckURL == nil)
        #expect([openRouter, groq].allSatisfy { TextModelCatalog.listURL(account: $0) == nil })
        #expect(TextModelCatalog.listURL(account: CleanupModel.deepSeekAccount) != nil)
    }
}

/// Vraies réponses d'OpenRouter et de Groq à une clé inventée : gratuit. Réseau : seulement via `scripts/live-test.sh CleanupKeyLiveTests`.
final class CleanupKeyLiveTests: XCTestCase {
    func testAnInventedKeyIsRefusedEverywhere() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["WISPAD_LIVE_TESTS"] == "1", "Test réseau réservé à scripts/live-test.sh.")
        let invented = [(CleanupChoice.openRouterDeepSeek, "sk-or-v1-" + String(repeating: "0", count: 64)),
                        (CleanupChoice.groqOSS, "gsk_" + String(repeating: "0", count: 52))]
        for (choice, key) in invented {
            var check = URLRequest(url: try XCTUnwrap(choice.account.flatMap(CleanupProvider.of(account:))?.keyCheckURL), timeoutInterval: 15)
            check.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
            let (_, response) = try await Network.session.data(for: check)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 401, choice.rawValue)
            let speech = SpeechRequest(provider: .xai, liveModel: "", fileModel: "", apiKey: "", language: .french, keyterms: [], prompt: "",
                                       cleanupChoice: choice, chosenCleanupKey: key, cleanupRelay: .off)
            let outcome = await TextCleaner.clean(transcript: "le train part à midi", request: CorrectionRequest(transcript: "le train part à midi", language: .french),
                                                  speech: speech, enabled: true)
            XCTAssertEqual(outcome.usage?.failureCause, .keyRejected, choice.rawValue)
            XCTAssertTrue(outcome.uncorrected)
        }
    }
}
