import Foundation
import Testing
@testable import WispadApp
@testable import WispadCore

/// Les quatorze langues dans l'app : réglages, seconde écoute, et une dictée entière.
@MainActor
@Suite("Langues dans l'app")
struct WorldLanguageAppTests {
    @Test("Chaque langue porte son propre nom, et l'exemple s'écrit dans la langue choisie", arguments: DictationLanguage.allCases.filter { $0 != .auto })
    func sample(_ language: DictationLanguage) {
        #expect(language.label == language.title && !language.title.isEmpty)
        var settings = AppSettings()
        settings.language = language
        let sample = WritingSample.make(settings)
        let said = sample.said.map(\.text).joined(), written = sample.written.map(\.text).joined()
        #expect(TranscriptLanguage.guess(said, likely: .english) == language, "\(said)")
        // L'exemple montre quelque chose : l'hésitation part.
        #expect(!said.isEmpty && !sample.isSame, "\(written)")
        #expect(TranscriptLanguage.guess(written, likely: .english) == language, "\(written)")
    }

    @Test("Dates, nombres et accords ne se règlent qu'en français, en anglais et en automatique")
    func writingPane() {
        #expect(DictationLanguage.allCases.filter(WritingPane.hasGrammar) == [.french, .english, .auto])
    }

    @Test("L'exemple ne garde aucune hésitation", arguments: [
        (DictationLanguage.german, "Ich bin gestern Abend in Köln angekommen, und das Paket war schon da."),
        (.spanish, "Ayer llegué a Sevilla por la noche y el paquete ya estaba allí."),
        (.dutch, "Ik ben gisteravond in Utrecht aangekomen en het pakket was er al."),
        (.chinese, "我昨天晚上到了杭州，包裹已经到了。"),
        (.japanese, "昨日の夜、京都に着きました。荷物はもう届いていました。"),
        (.korean, "어제저녁에 부산에 도착했는데, 택배가 벌써 와 있었어요."),
    ])
    func cleanSample(_ language: DictationLanguage, _ expected: String) {
        var settings = AppSettings()
        settings.language = language
        #expect(WritingSample.make(settings).written.map(\.text).joined() == expected)
    }

    @Test("La seconde écoute suit la langue de la personne, jamais une autre à sa place")
    func localModels() {
        let models = LocalHearingEngine.models(["en-GB", "en-US", "fr-CA", "fr-FR", "pt-PT", "pt-BR", "zh-TW", "zh-CN", "de-AT"], preferred: ["pt-PT", "fr-CA"])
        #expect(models == [.english: "en-US", .french: "fr-FR", .portuguese: "pt-PT", .chinese: "zh-CN", .german: "de-AT"])
        func locale(_ language: DictationLanguage, _ preferred: [String]) -> String? {
            LocalHearingEngine.locale(for: language, among: models, preferred: preferred)
        }
        #expect(locale(.german, ["fr-FR"]) == "de-AT")
        #expect(locale(.japanese, ["fr-FR"]) == nil)
        #expect(locale(.auto, ["en-GB", "fr-FR"]) == "en-US")
        #expect(locale(.auto, ["de-DE", "en-US"]) == "de-AT")
        #expect(locale(.auto, ["ja-JP", "en-US"]) == nil)
        #expect(locale(.auto, ["sv-SE"]) == "fr-FR")
    }

    @Test("L'orthographe se vérifie dans la langue de la dictée")
    func spelling() {
        if let known = DictationCoordinator.knownWord(for: "", language: .german, terms: []) {
            #expect(known("Brötchen") && !known("Brötchän"))
        }
        // macOS n'a pas d'orthographe japonaise.
        #expect(DictationCoordinator.knownWord(for: "", language: .japanese, terms: []) == nil)
        #expect(DictationCoordinator.englishTerm(for: "", language: .german) == nil)
    }

    @Test("Une sélection ne se réécrit que sur une consigne en français ou en anglais")
    func commands() throws {
        let fixture = try EndFixture(settings: { $0.language = .german })
        defer { fixture.dispose() }
        let context = DictationContext()
        context.selectedText = "Der Text"
        #expect(fixture.model.commandSelection(for: "Fix und fertig war ich gestern", context: context) == nil)
        fixture.model.settings.language = .english
        #expect(fixture.model.commandSelection(for: "Fix this sentence", context: context) == "Der Text")
    }

    /// Du micro au collage, avec la vraie relecture hors connexion : ni règle française, ni vote, ni phrase figée.
    @Test("Une dictée entière ressort intacte", .timeLimit(.minutes(1)), arguments: [
        (DictationLanguage.german, "Wir treffen uns am 3. Mai um 15:30 Uhr. Die Suppe ist schon schön heiß."),
        (.auto, "Wir treffen uns am 3. Mai um 15:30 Uhr. Die Suppe ist schon schön heiß."),
        (.japanese, "火曜日の15:30に駅前で会いましょう。パンも買います。"),
    ])
    func wholeDictation(_ language: DictationLanguage, _ said: String) async throws {
        let requests = Requests()
        let fixture = try EndFixture(settings: { $0.language = language })
        defer { fixture.dispose() }
        fixture.correct = { text, request in
            requests.languages.append(CorrectionPrompt.language(for: request))
            return TextCleaner.withoutCorrection(text, request: request)
        }
        fixture.stream.text = said
        try await fixture.begin()
        fixture.audio.speak(1)
        await fixture.coordinator.endCapture()?.value
        try await fixture.wait { !fixture.inserted.isEmpty }
        #expect(fixture.inserted == [said])
        #expect(!requests.languages.isEmpty && !requests.languages.contains(where: \.hasGrammar))
    }

    @MainActor private final class Requests { var languages: [DictationLanguage] = [] }
}
