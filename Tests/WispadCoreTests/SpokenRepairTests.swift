import Testing
@testable import WispadCore

/// Autocorrection orale sans modèle : deux morceaux du même genre autour d'une marque claire ; dans le doute, rien ne bouge.
struct SpokenRepairTests {
    private func apply(_ text: String, english: Bool = false) -> String {
        SpokenRepair.apply(text, dictionary: ["Paul", "Marc", "Figma", "Sketch"], english: english)
    }

    @Test(arguments: [
        ("On se voit mardi, non, mercredi.", "On se voit mercredi."),
        ("On se voit mardi, non, mercredi, non, jeudi.", "On se voit jeudi."),
        ("Mardi, non, mercredi, je passe te voir.", "Mercredi, je passe te voir."),
        ("Elle arrive jeudi, non, vendredi matin.", "Elle arrive vendredi matin."),
        ("On se voit demain, ou plutôt après-demain.", "On se voit après-demain."),
        ("Rendez-vous à 15h, pardon, à 16h.", "Rendez-vous à 16h."),
        ("Prends le train de 8 heures, non pardon, de 9 heures.", "Prends le train de 9 heures."),
        ("Je te rappelle dans cinq minutes, non, dans dix minutes.", "Je te rappelle dans dix minutes."),
        ("Il en faut douze, enfin, quatorze.", "Il en faut quatorze."),
        ("Il faut douze chaises, non, quatorze.", "Il faut quatorze chaises."),
        ("Ça coûte 20 euros, enfin non, 25 euros.", "Ça coûte 25 euros."),
        ("Le code, c'est quatre deux sept, non pardon, quatre deux neuf un.", "Le code, c'est quatre deux neuf un."),
        ("Envoie le devis à Paul, je veux dire à Marc.", "Envoie le devis à Marc."),
        ("C'est fait avec Figma, pardon, Sketch.", "C'est fait avec Sketch."),
    ])
    func theLastVersionIsKept(said: String, written: String) {
        #expect(apply(said) == written)
    }

    @Test(arguments: [
        // Une question, une phrase finie, une négation, une énumération, un choix.
        "Il vient lundi ? Non, mardi.", "Il vient lundi. Non, mardi.", "Il ne vient pas mardi, non, mercredi.",
        "On a lundi, mardi, non, mercredi.", "Il faut choisir lundi ou mardi, non, mercredi.", "Il en reste trois, non ?",
        // Deux morceaux qui ne se répondent pas.
        "Je préfère le bleu, non, le vert.", "Elle arrive jeudi matin, non, vendredi.", "On a deux heures, non, trois jours.",
        "J'ai fini l'étape 3, enfin, 4 jours de travail.", "Il a dit oui, enfin, mardi il a dit oui.", "Non, mardi c'est bon pour moi.",
        "On sera deux trois personnes, non, quatre personnes.",
        // Un nom que le dictionnaire ne connaît pas.
        "C'est Paul, non, Julie.",
    ])
    func whenInDoubtNothingChanges(text: String) {
        #expect(apply(text) == text)
    }

    /// Une longue dictée se reprend souvent : chaque reprise compte, et un second passage n'en trouve plus.
    @Test func everyRepairOfALongDictationIsMade() {
        let said = Array(repeating: "On se voit mardi, non, mercredi. Il faut douze chaises, non, quatorze, non, seize.", count: 30).joined(separator: " ")
        let written = Array(repeating: "On se voit mercredi. Il faut seize chaises.", count: 30).joined(separator: " ")
        #expect(apply(said) == written)
    }

    @Test func englishRepairs() {
        #expect(apply("See you Tuesday, no, Wednesday at 9 a.m.", english: true) == "See you Wednesday at 9 a.m.")
        #expect(apply("We need 12, I mean 14 chairs.", english: true) == "We need 14 chairs.")
        #expect(apply("See you Tuesday. No, Wednesday.", english: true) == "See you Tuesday. No, Wednesday.")
    }
}
