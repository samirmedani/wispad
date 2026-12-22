import Testing
@testable import WispadApp

struct LanguageDataLoaderTests {
    @Test func theSecondWispadSaysWhichLanguagesAreThere() {
        #expect(LanguageDataLoader.answer(["Wispad", "--background"]) == nil)
        #expect(LanguageDataLoader.answer(["Wispad", "--language-data", "fr", "en"]) == "en fr")
        // Une langue qu'Apple ne connaît pas mot à mot n'est jamais demandée, un code inconnu non plus.
        #expect(LanguageDataLoader.answer(["Wispad", "--language-data", "nl", "zz"]) == "")
    }
}
