import Testing
@testable import WispadApp
@testable import WispadCore

struct LanguageDataLoaderTests {
    @Test func aSecondWispadReadsItsLanguages() {
        #expect(!LanguageDataLoader.handle(["Wispad", "--background"]))
        #expect(LanguageDataLoader.languages(after: "--language-data", in: ["Wispad", "--language-data", "fr", "en", "zz"]) == [.french, .english])
        #expect(LanguageDataLoader.languages(after: "--ask-language-data", in: ["Wispad", "--language-data", "fr"]) == nil)
    }

    /// Une langue qu'Apple ne connaît pas mot à mot n'est jamais demandée.
    @Test func onlyKnownLanguagesAreThere() {
        #expect(LanguageData.present(among: [.french, .english, .dutch]) == [.french, .english])
    }
}
