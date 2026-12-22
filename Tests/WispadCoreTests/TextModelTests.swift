import Foundation
import Testing
@testable import WispadCore

@Suite struct TextModelTests {
    @Test func originalChoicesKeepTheirStoredNames() {
        #expect(CleanupChoice(rawValue: "gpt-5.6-luna") == .openAILuna)
        #expect(CleanupChoice(account: "openai", model: "gpt-5.4-mini") == .openAIMini)
        #expect(CleanupChoice(account: "xai", model: "grok-4.7").rawValue == "grok-4.7")
        #expect(CleanupChoice(rawValue: "modele-futur") == nil)
        #expect(CleanupChoice(rawValue: "inconnu/gpt-4o") == nil)
    }

    @Test func anyModelOfAKeyCanBeChosen() throws {
        let choice = CleanupChoice(account: "openai", model: "gpt-4.1-mini")
        #expect(choice.rawValue == "openai/gpt-4.1-mini")
        #expect(choice.account == "openai")
        #expect(choice.model == "gpt-4.1-mini")
        #expect(choice.providerName == "OpenAI")
        let data = try JSONEncoder().encode(choice)
        #expect(try JSONDecoder().decode(CleanupChoice.self, from: data) == choice)
        #expect(CleanupChoice(providerName: "DeepSeek", model: "deepseek-v4-pro")?.rawValue == "deepseek/deepseek-v4-pro")

        var speech = SpeechRequest(provider: .xai, liveModel: "grok-voice-transcribe-2.0", fileModel: "grok-voice-transcribe-2.0",
                                   apiKey: "voice", language: .french, keyterms: [], prompt: "")
        speech.cleanupChoice = choice
        speech.chosenCleanupKey = "chosen"
        speech.cleanupRelay = .off
        let route = try #require(TextCleaner.routes(speech).first)
        #expect(route.model == "gpt-4.1-mini")
        #expect(route.api == .openAICleanup)
        #expect(route.key == "chosen")
    }

    @Test func reasoningIsOnlySentToModelsThatTakeIt() {
        #expect(TextModelCatalog.reasoningEffort(api: .openAICleanup, model: "gpt-5.4-mini") == "none")
        #expect(TextModelCatalog.reasoningEffort(api: .openAICleanup, model: "gpt-6-luna") == "none")
        #expect(TextModelCatalog.reasoningEffort(api: .openAICleanup, model: "gpt-5-mini") == "minimal")
        #expect(TextModelCatalog.reasoningEffort(api: .openAICleanup, model: "o4-mini") == "low")
        #expect(TextModelCatalog.reasoningEffort(api: .openAICleanup, model: "gpt-4.1-mini") == nil)
        #expect(TextModelCatalog.reasoningEffort(api: .xaiCleanup, model: "grok-4.7") == "low")
        #expect(TextModelCatalog.reasoningEffort(api: .xaiCleanup, model: "grok-4.20-0309-non-reasoning") == nil)
        #expect(TextModelCatalog.reasoningEffort(api: .deepSeekCleanup, model: "deepseek-flash") == nil)
    }

    @Test func listsKeepTextModelsOnly() {
        let ids = ["gpt-4.1-mini", "gpt-4.1-mini-2025-04-14", "gpt-image-2", "whisper-1", "text-embedding-3-small",
                   "gpt-realtime", "tts-1", "gpt-5-codex", "o3", "gpt-4o-mini-transcribe", "sora-2"]
        let models = TextModelCatalog.usable(ids, account: "openai").map(\.model)
        #expect(models.contains("gpt-4.1-mini"))
        #expect(models.contains("o3"))
        #expect(!models.contains("gpt-4.1-mini-2025-04-14"))
        #expect(!models.contains(where: { ["gpt-image-2", "whisper-1", "tts-1", "gpt-realtime", "gpt-5-codex", "sora-2"].contains($0) }))
        // Les modèles d'origine restent proposés même si la liste ne les nomme pas.
        #expect(models.contains("gpt-5.4-mini") && models.contains("gpt-5.6-luna"))
        #expect(TextModelCatalog.identifiers(in: Data(#"{"data":[{"id":"a"},{"id":"b"}]}"#.utf8)) == ["a", "b"])
    }

    @Test func menusPutRecommendedThenFastAndCheapFirst() {
        let models = ["o3", "gpt-4.1-nano", "gpt-4.1-mini", "gpt-5.4-mini", "mystere"].map { TextModel(account: "openai", model: $0) }
        let order = TextModelCatalog.sorted(models).map(\.model)
        #expect(order.first == "gpt-5.4-mini")
        #expect(order.firstIndex(of: "gpt-4.1-nano")! < order.firstIndex(of: "gpt-4.1-mini")!)
        #expect(order.last == "o3")
        #expect(TextModelCatalog.speed("x", measuredMilliseconds: 900) == .fast)
        #expect(TextModelCatalog.speed("gpt-5.5-pro") == .slow)
        #expect(TextModelCatalog.costPerHundred("gpt-4.1-mini") != nil)
        #expect(TextModelCatalog.costPerHundred("mystere") == nil)
        let events = [900, 1_100, 3_000].map { UsageEvent(api: .openAICleanup, model: "gpt-4.1-mini", costUSD: 0, latencyMs: $0) }
        #expect(TextModelCatalog.medianLatencies(events)["gpt-4.1-mini"] == 1_100)
    }
}

@Suite struct TranscriptLanguageWordTests {
    /// La langue d'une dictée se devine sur les mêmes mots qu'avec la règle caractère par caractère, apostrophe
    /// typographique comprise, quel que soit le découpage choisi.
    @Test func languageWordsMatchTheCharacterRule() {
        let pieces = ["The", "and", "is", "le", "la", "c’est", "j'ai", "qu’il", "it's", "don’t", "Été", "e\u{301}te\u{301}",
                      "naïve", "l’-api", "’", "'", "😀", "👩‍💻", "İstanbul", "ﬁn", "3,5", "½", "«", "»", "\u{00A0}", "—", "Straße",
                      "x\u{200D}y", ".", "-", " ", "\n"]
        forAll(400, seed: 47, { generator in
            (0..<generator.int(0...12)).map { _ in generator.pick(pieces) }.joined(separator: generator.chance(70) ? " " : "")
        }) { text in
            let lower = text.lowercased()
            let expected = lower.split { !($0.isLetter || $0 == "'" || $0 == "’") }.map { $0.replacingOccurrences(of: "’", with: "'") }
            let words = TranscriptLanguage.words(lower)
            return words.map(\.unicodeScalars).elementsEqual(expected.map(\.unicodeScalars), by: { $0.elementsEqual($1) })
                ? nil : "\(text.debugDescription) : \(words) au lieu de \(expected)"
        }
        #expect(TranscriptLanguage.guess("I think it’s done and the build is green") == .english)
        #expect(TranscriptLanguage.guess("J’ai poussé le build, c’est vert") == .french)
    }
}
