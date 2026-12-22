import Testing
@testable import WispadCore

struct LanguageDataTests {
    /// Une langue sans formes de base chez Apple n'est jamais demandée, et ses mots restent « courants » dans le doute.
    @Test func aLanguageWithoutWordsStaysCautious() {
        #expect(!WordLexicon.knows(.dutch) && !WordLexicon.knows(.auto))
        #expect(WordLexicon().kind(of: "fietsenmaker", language: .dutch) == .common)
    }

    /// Les autres tests du texte en dépendent. Rouge sur un Mac sans le français : lancer `scripts/language-data.sh`.
    @Test func frenchAndEnglishAreReady() {
        #expect(WordLexicon.knows(.french) && WordLexicon.knows(.english))
    }
}
