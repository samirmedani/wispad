import Testing
@testable import WispadCore

@Suite("Listes de mots importées")
struct DictionaryListTests {
    @Test("Un mot par ligne, puces et doublons retirés")
    func lines() {
        #expect(DictionaryList.parse("- Kubernetes\n• Figma\n\nfigma\n  Rue des Lilas  \n") == ["Kubernetes", "Figma", "Rue des Lilas"])
    }

    @Test("Première colonne d'un tableur, guillemets compris")
    func table() {
        #expect(DictionaryList.parse("Nouakchott,ville\n\"Dupont, Martin et fils\";client\nOdoo\tlogiciel") == ["Nouakchott", "Dupont, Martin et fils", "Odoo"])
    }

    @Test("Une seule ligne se découpe aux virgules")
    func commas() {
        #expect(DictionaryList.parse("Zoé, Loïc ; PostgreSQL") == ["Zoé", "Loïc", "PostgreSQL"])
        #expect(DictionaryList.parse("Rue des Lilas") == ["Rue des Lilas"])
    }

    @Test("Un texte n'est pas un mot, ni un nombre seul")
    func refused() {
        #expect(DictionaryList.parse(String(repeating: "blabla ", count: 20) + "\n42\n…\n").isEmpty)
    }

    @Test("L'export se réimporte à l'identique")
    func roundTrip() {
        let terms = ["Élodie", "TestFlight", "carte grise"]
        #expect(DictionaryList.parse(DictionaryList.text(terms)) == terms)
    }
}
