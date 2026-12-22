import Testing
@testable import WispadCore

/// Bruits d'hésitation et adresses épelées.
struct HesitationsTests {
    private func clean(_ text: String) -> String { Hesitations.elide(Hesitations.remove(text, english: false)) }

    @Test(arguments: [
        ("Euh, je pense que euh on peut commencer.", "Je pense qu'on peut commencer."),
        ("Je pense que, euh, on peut commencer.", "Je pense qu'on peut commencer."),
        ("On va, euh, partir.", "On va partir."),
        ("On part demain, euh, vers midi.", "On part demain, vers midi."),
        ("Il y a des pommes, euh, des poires et des bananes.", "Il y a des pommes, des poires et des bananes."),
        ("C'est bon ? euh non.", "C'est bon ? Non."),
        ("Bonjour,\neuh je voulais te dire.", "Bonjour,\nJe voulais te dire."),
        ("Tu peux venir, euh ?", "Tu peux venir ?"),
        ("Le prix est euh non négociable.", "Le prix est non négociable."),
        // L'hésitation était la pause d'une reprise : des virgules la gardent.
        ("On se voit mardi euh non mercredi.", "On se voit mardi, non, mercredi."),
        ("Si il pleut, on reste ; si elle vient, on part.", "S'il pleut, on reste ; si elle vient, on part."),
    ])
    func hesitationsLeaveNoTrace(said: String, written: String) {
        #expect(clean(said) == written)
    }

    @Test(arguments: [
        "Heureux de te voir, un parfum d'humus.", "Il a dit « euh, je sais pas ».", "Je pense que, à mon avis, on peut commencer.", "Que, elle, elle vienne.",
        "Euh.", "Bon, enfin, du coup on part.",
    ])
    func realWordsStay(text: String) {
        #expect(clean(text) == text)
    }

    @Test func englishHesitationsAndStutters() {
        #expect(Hesitations.remove("So, um, I think we should, uh, go.", english: true) == "So, I think we should go.")
        #expect(Hesitations.remove("i i think the the light is on.", english: true) == "I think the light is on.")
        #expect(Hesitations.remove("The hum of the fridge.", english: true) == "The hum of the fridge.")
    }

    @Test(arguments: [
        ("Écris-moi à jean point dupont arobase exemple point com.", "Écris-moi à jean.dupont@exemple.com."),
        ("Mon site est exemple point fr slash tarifs.", "Mon site est exemple.fr/tarifs."),
        ("Le fichier est config point json.", "Le fichier est config.json."),
        ("Range-le dans photos slash vacances slash été.", "Range-le dans photos/vacances/été."),
        ("C'est un bon point com d'habitude.", "C'est un bon point com d'habitude."),
        ("Le thème jour slash nuit est réglable.", "Le thème jour slash nuit est réglable."),
        ("Le site est en point fr.", "Le site est en point fr."),
    ])
    func spelledAddresses(said: String, written: String) {
        #expect(DictatedAddress.apply(said, english: false) == written)
    }

    @Test func englishAddresses() {
        #expect(DictatedAddress.apply("Reach me at john dot smith at example dot com.", english: true) == "Reach me at john.smith@example.com.")
    }
}
