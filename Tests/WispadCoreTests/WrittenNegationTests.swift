import Testing
@testable import WispadCore

/// Le « ne » que l'oral avale : ajouté seulement là où la négation a été dite.
struct WrittenNegationTests {
    @Test(arguments: [
        ("Je sais pas.", "Je ne sais pas."), ("J'ai pas le temps.", "Je n'ai pas le temps."), ("C'est pas grave.", "Ce n'est pas grave."),
        ("T'as pas vu mes clés ?", "Tu n'as pas vu mes clés ?"), ("T'inquiète pas, ça va aller.", "Ne t'inquiète pas, ça va aller."),
        ("On s'est pas vus depuis un an.", "On ne s'est pas vus depuis un an."), ("Il y a pas de problème.", "Il n'y a pas de problème."),
        ("Vous nous avez pas répondu.", "Vous ne nous avez pas répondu."), ("Ça sert à rien.", "Ça ne sert à rien."),
        ("Le serveur répond pas.", "Le serveur ne répond pas."), ("Personne est venu.", "Personne n'est venu."),
        ("J'ai reçu aucun mail.", "Je n'ai reçu aucun mail."), ("Pour pas oublier, note-le.", "Pour ne pas oublier, note-le."),
        ("Oublie pas le pain.", "N'oublie pas le pain."), ("Il est ni venu ni parti.", "Il n'est ni venu ni parti."),
        ("Je hais pas ce film.", "Je ne hais pas ce film."), ("J'habite pas ici.", "Je n'habite pas ici."),
        ("J'ai que dix minutes.", "Je n'ai que dix minutes."), ("Il reste que des miettes.", "Il ne reste que des miettes."),
        ("Il y a qu'une solution.", "Il n'y a qu'une solution."),
    ])
    func theSilentHalfIsWritten(said: String, written: String) {
        #expect(WrittenNegation.complete(said) == written)
        #expect(WrittenNegation.complete(written) == written)
    }

    /// Aucune négation n'apparaît là où personne n'a nié.
    @Test(arguments: [
        "C'est pas mal du tout.", "Avec elle pas de souci.", "La marche pas trop haute.", "Une personne est venue.", "C'est pour pas cher.",
        "On va pas à pas.", "J'ai plus de batterie.", "Il dit « je sais pas » tout le temps.", "Tu viens ou pas ?", "Pourquoi pas demain ?",
        "Je viens toujours, pas toi.", "On a fait un pas.", "Elle fait les cent pas.", "Même pas en rêve.", "Si jamais tu passes.", "Peut-il pas venir ?",
        "Il reste que le vélo est cassé.", "Je sais que des gens attendent.", "Il a dit que dix personnes viennent.",
    ])
    func nothingIsNegatedByMistake(text: String) {
        #expect(WrittenNegation.complete(text) == text)
    }

    @Test func thePolishedToneExpandsContractions() {
        #expect(WrittenNegation.expandFamiliar("T'as vu mon message, t'es où ?", english: false) == "Tu as vu mon message, tu es où ?")
        #expect(WrittenNegation.expandFamiliar("I'm gonna call, I dunno when.", english: true) == "I'm going to call, I don't know when.")
    }
}
