import Testing
@testable import WispadCore

@Suite struct FamiliarWordsTests {
    private func finish(_ text: String, dictionary: [String] = [], from source: LocalFinish.Source = .transcript) -> String {
        LocalFinish.apply(text, from: source, request: CorrectionRequest(transcript: text, dictionary: dictionary, language: .french))
    }

    @Test(arguments: [
        ("Ce gâteau est géga bon.", "Ce gâteau est giga bon."),
        ("La piste est gega large, vraiment.", "La piste est giga large, vraiment."),
    ])
    func mishearing(heard: String, written: String) {
        #expect(finish(heard) == written)
        #expect(finish(written) == written)
    }

    /// Mots justes, noms, adresses et mots de la personne : rien ne bouge.
    @Test(arguments: [
        "Le bébé est gaga de son doudou.", "Ton jardin est méga beau.", "On appelle Géga demain.", "Écris à gega@exemple.fr.",
        "Ouvre le fichier gega.txt.", "Il danse la gigue.", "Une flamme éclaire la cave.", "Il jette un mégo.", "La flemme de ranger.", "Il gifle, il kiffe, il coiffe.",
        "Ce film est hyper long mais ultra drôle.", "Le voisin est chelou et relou.",
    ])
    func untouched(text: String) {
        #expect(finish(text) == text)
    }

    @Test func dictionaryWins() {
        #expect(finish("Le robot géga avance.", dictionary: ["géga"]) == "Le robot géga avance.")
    }

    @Test func correctionIsLeftAlone() {
        #expect(finish("Ce gâteau est géga bon.", from: .correction) == "Ce gâteau est géga bon.")
    }
}
