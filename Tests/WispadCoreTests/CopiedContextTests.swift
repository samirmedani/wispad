import Testing
@testable import WispadCore

/// Les derniers mots du texte d'avant, recopiés en tête d'une réponse. Phrases inventées.
struct CopiedContextTests {
    @Test(arguments: [
        ("Tu tournes à droite après la boulangerie, et c'est la troisième maison.", "On a, on avait prévu de partir en juillet.",
         "et c'est la troisième maison. On avait prévu de partir en juillet.", "On avait prévu de partir en juillet."),
        // Recopié avec ses corrections : les mots se comparent collés.
        ("La page se recharge parce que le use effect dépend du state.", "est-ce que tu peux envoyer la photo du compteur",
         "que le useEffect dépend du state. Est-ce que tu peux envoyer la photo du compteur ?", "Est-ce que tu peux envoyer la photo du compteur ?"),
        // Au milieu d'une phrase, la suite garde sa minuscule.
        ("Bonjour Claire, je pense que", "on devrait partir samedi", "Je pense que on devrait partir samedi", "on devrait partir samedi"),
    ])
    func copiedWordsGoAway(before: String, heard: String, answer: String, expected: String) {
        #expect(CopiedContext.removed(from: answer, before: before, transcript: heard) == expected)
        var request = CorrectionRequest(transcript: heard, language: .french)
        request.textBeforeCursor = before
        #expect(TextCleaner.faithful(answer, transcript: heard, request: request) == expected)
    }

    /// Redire les mêmes mots, même mal entendus, n'est pas une copie ; deux mots communs non plus.
    @Test(arguments: [
        ("On se voit mardi matin.", "on se voit euh mardi matin devant la gare", "On se voit mardi matin devant la gare."),
        ("Le composant dépend du state.", "le compo sang dépend du state et la page se recharge", "Le composant dépend du state et la page se recharge."),
        ("Il est tard, et puis", "et puis la route est longue", "Et puis la route est longue."),
        ("Merci pour ton aide.", "merci pour ton aide", "Merci pour ton aide."),
    ])
    func wordsSaidAgainStay(before: String, heard: String, answer: String) {
        #expect(CopiedContext.removed(from: answer, before: before, transcript: heard) == answer)
    }

    @Test func aParagraphMarkSurvives() {
        let mark = String(CorrectionPassage.paragraph)
        #expect(CopiedContext.removed(from: "la cuisine est prête. " + mark + "On mange à midi.", before: "Voilà, la cuisine est prête.", transcript: "on mange à midi")
            == mark + "On mange à midi.")
    }
}
