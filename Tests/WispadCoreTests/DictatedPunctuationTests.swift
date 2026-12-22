import Testing
@testable import WispadCore

/// Ponctuation dite à voix haute : écrite quand c'est une commande, laissée en mots quand la phrase en parle.
struct DictatedPunctuationTests {
    @Test(arguments: [
        ("Bonjour virgule j'arrive demain matin point", "Bonjour, j'arrive demain matin."),
        ("Tu viens ce soir point d'interrogation", "Tu viens ce soir ?"),
        ("Quelle bonne nouvelle, point d'exclamation.", "Quelle bonne nouvelle !"),
        ("Bonjour Claire à la ligne je te confirme le rendez-vous de lundi.", "Bonjour Claire\nJe te confirme le rendez-vous de lundi."),
        ("Le budget est validé. Nouveau paragraphe. Pour la suite, il faut un devis.", "Le budget est validé.\n\nPour la suite, il faut un devis."),
        ("Merci pour ton aide virgule à demain point à la ligne bonne soirée.", "Merci pour ton aide, à demain.\nBonne soirée."),
        ("Objet deux points devis de mars à la ligne bonjour virgule", "Objet : devis de mars\nBonjour,"),
        ("Il a dit deux points ouvrez les guillemets je passe demain fermez les guillemets.", "Il a dit : « je passe demain »."),
        ("Le devis ouvre la parenthèse voir annexe ferme la parenthèse est prêt.", "Le devis (voir annexe) est prêt."),
        ("Je te laisse décider points de suspension", "Je te laisse décider…"),
        // Un nombre qui compte des choses ouvre la ligne ; seul, il la numérote.
        ("Du lait à la ligne cinq œufs à la ligne une baguette à la ligne 200 g de beurre", "Du lait\nCinq œufs\nUne baguette\n200 g de beurre"),
        // Le point de la dernière phrase ouvre une ligne vide, comme demandé.
        ("Merci pour ton aide virgule à demain point à la ligne", "Merci pour ton aide, à demain.\n"),
    ])
    func aCommandIsWritten(said: String, written: String) {
        #expect(DictatedPunctuation.apply(said, english: false, lines: true) == written)
    }

    @Test(arguments: [
        "C'est un point important, ne va pas à la ligne pour rien.", "Il manque un point d'interrogation à la fin de ta phrase.",
        "Regarde à la ligne 42 du fichier.", "À la ligne cinq mets une virgule.", "À la ligne un remplace le titre.", "Il pêche à la ligne tous les dimanches.", "On a marqué deux points à la dernière minute.",
        "C'est un très bon point.", "Fais le point avec Marc demain.", "C'est non, point barre.", "Il n'en veut point.",
        "La virgule flottante pose problème.", "Mets une virgule après bonjour.", "Il faut fermer les guillemets.", "Le retour à la ligne ne marche pas.",
        "La commande nouveau paragraphe ne marche pas.", "Tu peux ajouter une nouvelle ligne au tableau ?", "Le prix est de deux virgule cinq euros.",
        "Il a répondu « à la ligne » sans réfléchir.",
    ])
    func aSignTheSentenceTalksAboutStaysAWord(text: String) {
        #expect(DictatedPunctuation.apply(text, english: false, lines: true) == text)
    }

    @Test(arguments: [
        ("Dear team new line the release is ready period", "Dear team\nThe release is ready."),
        ("Buy milk new line five eggs new line two loaves", "Buy milk\nFive eggs\nTwo loaves"),
        ("The release is ready, comma, and the tests pass.", "The release is ready, and the tests pass."),
        ("Are you coming tonight? Question mark.", "Are you coming tonight?"),
        ("I'm not going. Period.", "I'm not going. Period."),
        ("We need a new line of products.", "We need a new line of products."),
    ])
    func englishCommands(said: String, written: String) {
        #expect(DictatedPunctuation.apply(said, english: true, lines: true) == written)
    }

    /// Réglages › Structurer les listes, coupé : les retours à la ligne dictés restent des mots.
    @Test func lineCommandsFollowTheSetting() {
        #expect(DictatedPunctuation.apply("Bonjour virgule Claire à la ligne merci point", english: false, lines: false) == "Bonjour, Claire à la ligne merci.")
    }
}
