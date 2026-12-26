import Foundation
import Testing
@testable import WispadCore

/// Relecture coupée : la mise en forme change, jamais les mots.
struct KeepingWordsTests {
    private func written(_ text: String, dictionary: [String] = [], language: DictationLanguage = .french, tone: DictationTone = .natural) -> String {
        var request = CorrectionRequest(transcript: text, dictionary: dictionary, language: language)
        request.tone = tone
        return TextCleaner.asSaid(text, request: request)
    }

    @Test(arguments: [
        "Demain y a pas école.",
        "J'ai pas reçu le colis.",
        "Faut que je passe à la boulangerie.",
        "Je pense que je pense que le train est parti.",
        "Le le portail est ouvert.",
        "On se voit mardi, non pardon, mercredi.",
        "S'te plaît, ferme la fenêtre.",
        "Je prends le bus ou plutôt le tram.",
        "Il faut acheter du pain, du lait, du beurre et des œufs.",
        "Je voudrais un white screen au démarrage.",
        "Je pense, que le jardin est grand.",
        "Je vais à Lyon pour. Un salon de jardin.",
        "Bon ben du coup voilà, on y va, quoi.",
    ], [DictationTone.natural, .casual, .polished])
    func leavesFrenchWordsAlone(_ text: String, tone: DictationTone) {
        #expect(written(text, tone: tone) == text)
    }

    @Test(arguments: [
        "I get a white screen when the page loads.",
        "I think I think the the door is open.",
        "I think, we should go on Tuesday, no sorry, Wednesday.",
        "I gotta go, it ain't raining.",
    ])
    func leavesEnglishWordsAlone(_ text: String) {
        #expect(written(text, language: .english) == text)
    }

    @Test func writesOnlyTheForm() {
        #expect(written("Il reste, euh, vingt-cinq euros à payer virgule merci.") == "Il reste 25\u{00A0}€ à payer, merci.")
        #expect(written("C'est dans slash etc slash nginx.") == "C'est dans /etc/nginx.")
        #expect(written("Le, euh, le portail est ouvert.") == "Le le portail est ouvert.")
    }

    /// Un mot du dictionnaire dit lettre pour lettre prend sa forme ; un mot qui lui ressemble reste.
    @Test func dictionaryNeverReplacesAnotherWord() {
        #expect(written("Ouvre git hub ce soir.", dictionary: ["GitHub"]) == "Ouvre GitHub ce soir.")
        #expect(written("J'ai un white screen.", dictionary: ["Widescreen"]) == "J'ai un white screen.")
        #expect(written("Le quai est ouvert.", dictionary: ["Kay"]) == "Le quai est ouvert.")
    }

    @Test func repeatingItChangesNothing() {
        for text in ["Il reste, euh, vingt-cinq euros à payer.", "Rendez-vous le trois novembre à quatorze heures trente."] {
            let once = written(text)
            #expect(written(once) == once)
        }
    }
}
