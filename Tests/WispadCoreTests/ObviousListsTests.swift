import Testing
@testable import WispadCore

/// Listes que la phrase annonce d'elle-même ; tout le reste demande de comprendre et reste une phrase.
struct ObviousListsTests {
    @Test(arguments: [
        ("1. Vérifier les freins. 2. Gonfler les pneus. 3. Faire le plein.", "1. Vérifier les freins\n2. Gonfler les pneus\n3. Faire le plein"),
        ("Il y a trois étapes : un, vérifier les freins, deux, gonfler les pneus, et trois, faire le plein.",
         "Il y a trois étapes :\n1. Vérifier les freins\n2. Gonfler les pneus\n3. Faire le plein"),
        ("J'ai trois choses à faire : ranger le garage, laver la voiture et appeler le plombier. Je m'en occupe demain.",
         "J'ai trois choses à faire :\n- Ranger le garage\n- Laver la voiture\n- Appeler le plombier\n\nJe m'en occupe demain."),
        ("Pour samedi, il me faut : des tomates, du pain, du lait et des œufs.", "Pour samedi, il me faut :\n- Des tomates\n- Du pain\n- Du lait\n- Des œufs"),
        ("Voici les invités de samedi : Paul, Marie et Julie.", "Voici les invités de samedi :\n- Paul\n- Marie\n- Julie"),
    ])
    func anAnnouncedListIsWritten(said: String, written: String) {
        #expect(ObviousLists.format(said, english: false) == written)
        #expect(ObviousLists.format(written, english: false) == written)
    }

    @Test(arguments: [
        "Un, deux, trois, partez !", "Tu peux prendre au choix : le bus, le train ou l'avion.", "Objet : budget, planning et recrutement.",
        "Il a dit une chose : je pars, je reviens et je reste.", "Mon avis sur le film : long, lent et triste.", "J'ai vu Paul, Marc et Julie hier au cinéma.",
        "La version 1. Elle marche. 2. Elle marche aussi.", "Trois choses à retenir : le délai est court, le budget est serré et le client est exigeant.",
        "Garde l'œil ouvert en montagne : les virages secs, les ponts étroits et les descentes rapides ralentissent la marche.",
        "Ce mois-ci c'est pareil : le loyer, les courses et l'essence augmentent.",
    ])
    func aSentenceStaysASentence(text: String) {
        #expect(ObviousLists.format(text, english: false) == text)
    }

    @Test func englishLists() {
        #expect(ObviousLists.format("I need you to do three things: update the readme, bump the version and tag the release.", english: true)
            == "I need you to do three things:\n- Update the readme\n- Bump the version\n- Tag the release")
        let sentence = "It is the same everywhere: the rent, the groceries and the gas go up."
        #expect(ObviousLists.format(sentence, english: true) == sentence)
    }
}
