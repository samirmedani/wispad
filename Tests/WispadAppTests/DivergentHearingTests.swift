import Testing
@testable import WispadApp
@testable import WispadCore

/// Mots connus, pour juger ce que propose la seconde écoute : orthographe de macOS dans la langue de la dictée, dictionnaire
/// et vocabulaire technique. Sans dictionnaire français dans macOS, la vérification ne s'applique pas.
@MainActor
struct DivergentHearingTests {
    @Test func knownWordsComeFromMacOSTheDictionaryAndTheVocabulary() {
        guard let known = DictationCoordinator.knownWord(for: "Le correcteur bloque sur des mots", language: .french, terms: ["Wispad"]) else { return }
        #expect(known("mots"))
        #expect(!known("mope"))
        #expect(known("t'as"))
        #expect(known("Wispad"))
        #expect(known("Vercel"))
    }
}
