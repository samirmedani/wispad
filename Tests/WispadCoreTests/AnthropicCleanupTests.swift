import Foundation
import Testing
@testable import WispadCore

/// Correction par Claude (API Messages d'Anthropic) : forme des requêtes, lecture du flux et relais. Transports simulés,
/// clés fabriquées : aucun appel réseau.
struct AnthropicCleanupTests {
    private static let sentence = "Le chat dort sur le canapé du salon."

    private static func speech(relay: CleanupChoice = .automatic) -> SpeechRequest {
        SpeechRequest(
            provider: .xai, liveModel: "fixture", fileModel: "fixture", apiKey: "fixture-voice",
            language: .french, keyterms: [], prompt: "",
            cleanupKey: "fixture-ds", fallbackKey: nil,
            cleanupChoice: .claudeHaiku, chosenCleanupKey: "fixture-anthropic", cleanupRelay: relay
        )
    }

    private static func line(_ object: [String: Any]) -> String {
        let data = try! JSONSerialization.data(withJSONObject: object)
        return "data: " + String(decoding: data, as: UTF8.self)
    }

    /// Flux Messages complet : début (entrée et cache), texte en deux morceaux, fin (sortie, raison d'arrêt).
    private static func messageStream(_ text: String, stopReason: String = "end_turn") -> [String] {
        let half = text.index(text.startIndex, offsetBy: text.count / 2)
        return [
            "event: message_start",
            line(["type": "message_start", "message": ["usage": [
                "input_tokens": 30, "cache_read_input_tokens": 500, "cache_creation_input_tokens": 0, "output_tokens": 1
            ]]]),
            line(["type": "content_block_start", "index": 0, "content_block": ["type": "text", "text": ""]]),
            line(["type": "content_block_delta", "index": 0, "delta": ["type": "text_delta", "text": String(text[..<half])]]),
            line(["type": "content_block_delta", "index": 0, "delta": ["type": "text_delta", "text": String(text[half...])]]),
            line(["type": "content_block_stop", "index": 0]),
            line(["type": "message_delta", "delta": ["stop_reason": stopReason], "usage": ["output_tokens": 12]]),
            line(["type": "message_stop"])
        ]
    }

    private static func stream(_ lines: [String]) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            for line in lines { continuation.yield(line) }
            continuation.finish()
        }
    }

    @Test func claudeHaikuIsAChoiceServedByTheAnthropicAccount() {
        #expect(CleanupChoice.models.contains(.claudeHaiku))
        #expect(CleanupChoice.claudeHaiku.account == CleanupModel.anthropicAccount)
        #expect(CleanupChoice.claudeHaiku.model == CleanupModel.claudeHaiku)
        #expect(CleanupChoice.claudeHaiku.providerName == "Anthropic")
        #expect(CleanupChoice(providerName: "Anthropic", model: "claude-sonnet-5-5")?.account == CleanupModel.anthropicAccount)
        #expect(CleanupChoice.accounts.contains(CleanupModel.anthropicAccount))
    }

    @Test func chosenClaudeComesFirstAndTheAutomaticRelayFollows() {
        let routes = TextCleaner.routes(Self.speech())
        #expect(routes.first?.api == .anthropicCleanup)
        #expect(routes.first?.url == AnthropicAPI.messagesURL)
        #expect(routes.first?.isFallback == false)
        #expect(routes.dropFirst().first?.api == .deepSeekCleanup)
        #expect(routes.dropFirst().first?.isFallback == true)
        // Sans clé Anthropic, la correction reste automatique.
        var keyless = Self.speech()
        keyless.chosenCleanupKey = nil
        #expect(TextCleaner.routes(keyless).first?.api == .deepSeekCleanup)
    }

    @Test func thinkingIsOffOrMinimalForEachClaudeFamily() {
        #expect(AnthropicAPI.thinking(model: "claude-haiku-5-5") == "disabled")
        #expect(AnthropicAPI.thinking(model: "claude-sonnet-5-5") == "between_tools")
        #expect(AnthropicAPI.thinking(model: "claude-opus-5-5") == "low")
        #expect(AnthropicAPI.thinking(model: "claude-fable-5-2") == "low")
        #expect(AnthropicAPI.thinking(model: "claude-haiku-4-5") == nil)
        #expect(TextModelCatalog.reasoningEffort(api: .anthropicCleanup, model: "claude-haiku-5-5") == "disabled")

        let opus = AnthropicAPI.body(system: "S", user: "U", model: "claude-opus-5-5", maxTokens: 64, thinking: "low", stream: false)
        #expect((opus["output_config"] as? [String: String])?["effort"] == "low")
        #expect(opus["thinking"] == nil)
        #expect(opus["stream"] == nil)
        let old = AnthropicAPI.body(system: "S", user: "U", model: "claude-haiku-4-5", maxTokens: 64, thinking: nil, stream: true)
        #expect(old["thinking"] == nil && old["output_config"] == nil)
        #expect(old["stream"] as? Bool == true)
    }

    @Test func versionHeaderIsAddedOnlyForAnthropic() {
        var anthropic = URLRequest(url: AnthropicAPI.modelsURL)
        AnthropicAPI.prepare(&anthropic)
        #expect(anthropic.value(forHTTPHeaderField: "anthropic-version") == AnthropicAPI.version)
        var other = URLRequest(url: URL(string: "https://api.deepseek.com/models")!)
        AnthropicAPI.prepare(&other)
        #expect(other.value(forHTTPHeaderField: "anthropic-version") == nil)
        #expect(TextModelCatalog.listURL(account: CleanupModel.anthropicAccount) == AnthropicAPI.modelsURL)
    }

    @Test func streamedCorrectionSendsAMessagesRequestAndReadsTextAndUsage() async throws {
        let captured = RequestBox()
        let streamTransport: TextCleaner.StreamTransport = { request in
            await captured.set(request)
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (Self.stream(Self.messageStream(Self.sentence)), response)
        }
        let outcome = await TextCleaner.clean(
            transcript: Self.sentence, request: CorrectionRequest(transcript: Self.sentence), speech: Self.speech(),
            enabled: true, transport: nil, streamTransport: streamTransport
        )
        #expect(outcome.text == Self.sentence)
        #expect(outcome.fallback == nil)
        #expect(outcome.usage?.api == .anthropicCleanup)
        #expect(outcome.usage?.model == CleanupModel.claudeHaiku)
        #expect(outcome.usage?.tokens == TokenUsage(input: 30, cachedInput: 500, output: 12))
        #expect(outcome.failedUsages.isEmpty)

        let request = try #require(await captured.value)
        #expect(request.url == AnthropicAPI.messagesURL)
        #expect(request.value(forHTTPHeaderField: "anthropic-version") == AnthropicAPI.version)
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer fixture-anthropic")
        let data = try #require(request.httpBody)
        let body = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(body["model"] as? String == CleanupModel.claudeHaiku)
        #expect(body["stream"] as? Bool == true)
        #expect((body["thinking"] as? [String: String])?["type"] == "disabled")
        // Réglages d'échantillonnage et options du format OpenAI : refusés par l'API Messages.
        for refused in ["temperature", "top_p", "stream_options", "max_completion_tokens", "reasoning_effort"] {
            #expect(body[refused] == nil)
        }
        #expect((body["max_tokens"] as? Int ?? 0) > 0)
        let system = try #require(body["system"] as? [[String: Any]])
        #expect((system.first?["cache_control"] as? [String: String])?["type"] == "ephemeral")
        let messages = try #require(body["messages"] as? [[String: Any]])
        #expect(messages.count == 1 && messages.first?["role"] as? String == "user")
    }

    @Test func refusalAndStreamErrorsHandTheDictationToTheRelay() async {
        for failing in [
            Self.messageStream("", stopReason: "refusal"),
            [Self.line(["type": "error", "error": ["type": "overloaded_error", "message": "Overloaded"]])]
        ] {
            let counter = Counter()
            let streamTransport: TextCleaner.StreamTransport = { request in
                let attempt = await counter.next()
                let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
                if attempt == 0 { return (Self.stream(failing), response) }
                return (Self.stream([
                    Self.line(["choices": [["delta": ["content": Self.sentence], "finish_reason": "stop"]]]),
                    "data: [DONE]"
                ]), response)
            }
            let outcome = await TextCleaner.clean(
                transcript: Self.sentence, request: CorrectionRequest(transcript: Self.sentence), speech: Self.speech(),
                enabled: true, transport: nil, streamTransport: streamTransport
            )
            #expect(outcome.text == Self.sentence)
            #expect(outcome.usage?.api == .deepSeekCleanup)
            #expect(outcome.fallback == "DeepSeek")
            #expect(outcome.failedUsages.first?.api == .anthropicCleanup)
        }
    }

    @Test func truncatedStreamIsRejected() async {
        let streamTransport: TextCleaner.StreamTransport = { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (Self.stream(Self.messageStream(Self.sentence, stopReason: "max_tokens")), response)
        }
        let outcome = await TextCleaner.clean(
            transcript: Self.sentence, request: CorrectionRequest(transcript: Self.sentence), speech: Self.speech(relay: .off),
            enabled: true, transport: nil, streamTransport: streamTransport
        )
        // Seul service, tronqué : la dictée garde le texte entendu et l'appel compte comme échoué.
        #expect(outcome.text == Self.sentence)
        #expect(outcome.fallback == nil)
        #expect(outcome.usage?.api == .anthropicCleanup)
        #expect(outcome.usage?.failureCause == .badResponse)
        #expect(outcome.failedUsages.isEmpty)
    }

    @Test func nonStreamedReplyKeepsOnlyTheTextBlocks() {
        let reply = AnthropicAPI.reply([
            "content": [["type": "thinking", "thinking": ""], ["type": "text", "text": "Bonjour"], ["type": "text", "text": " Paul."]],
            "stop_reason": "end_turn",
            "usage": ["input_tokens": 10, "cache_creation_input_tokens": 600, "cache_read_input_tokens": 0, "output_tokens": 3]
        ])
        #expect(reply.text == "Bonjour Paul.")
        #expect(reply.stopReason == "end_turn")
        // L'écriture en cache compte au tarif d'entrée.
        #expect(reply.tokens == TokenUsage(input: 610, cachedInput: 0, output: 3))
        #expect(TokenUsage.parseAnthropic(["input_tokens": -1, "output_tokens": 3]) == nil)
        #expect(TokenUsage.parseAnthropic(["input_tokens": 5, "output_tokens": 2]) == TokenUsage(input: 5, cachedInput: 0, output: 2))
    }

    @Test func claudePricesAreKnown() {
        let now = Date()
        #expect(Pricing.tokenRate(model: "claude-haiku-5-5", at: now) == Pricing.TokenRate(input: 0.10, cachedInput: 0.01, output: 0.50))
        let small = Pricing.tokenCost(model: "claude-haiku-5-5", tokens: TokenUsage(input: 50_000, cachedInput: 0, output: 10_000), at: now)
        #expect(small.map { abs($0 - 0.01) < 1e-9 } == true)
        // Au-delà de 100 000 jetons d'entrée : 0,50 $ / 2,50 $.
        let large = Pricing.tokenCost(model: "claude-haiku-5-5", tokens: TokenUsage(input: 200_000, cachedInput: 0, output: 0), at: now)
        #expect(large.map { abs($0 - 0.10) < 1e-9 } == true)
        #expect(Pricing.tokenRate(model: "claude-opus-5-5", at: now)?.output == 20)
        #expect(TextModelCatalog.speed("claude-haiku-5-5") == .fast)
        #expect(TextModelCatalog.speed("claude-opus-5-5") == .slow)
    }
}

private actor RequestBox {
    var value: URLRequest?
    func set(_ request: URLRequest) { value = request }
}

private actor Counter {
    private var count = 0
    func next() -> Int {
        defer { count += 1 }
        return count
    }
}
