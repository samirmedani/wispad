import Testing
@testable import WispadCore

/// Nombres laissés en lettres par la transcription, écrits en chiffres là où un texte les attend.
struct DictatedNumbersTests {
    private func apply(_ text: String, english: Bool = false, words: Bool = true, dates: DictationDateFormat = DictationDateFormat(timeStyle: .compact)) -> String {
        DictatedNumbers.apply(text, numbers: DictationNumberFormat(smallNumbersInWords: words), dates: dates, english: english)
    }

    @Test(arguments: [
        ("Rendez-vous mardi à neuf heures et quart.", "Rendez-vous mardi à 9h15."),
        ("Le train part à sept heures moins le quart.", "Le train part à 6h45."),
        ("De neuf heures à dix-huit heures, on est là.", "De 9h à 18h, on est là."),
        ("Je prends le bus de sept heures cinquante.", "Je prends le bus de 7h50."),
        ("Le contrat commence le premier mars deux mille vingt-sept.", "Le contrat commence le 1er mars 2027."),
        ("Je suis libre du trois au cinq novembre.", "Je suis libre du 3 au 5 novembre."),
        ("Appelle le zéro six douze trente-quatre cinquante-six soixante-dix-huit.", "Appelle le 06 12 34 56 78."),
        ("Le code est quatre sept deux neuf.", "Le code est 4729."),
        ("Le code est quatre quatre deux neuf.", "Le code est 4429."),
        ("Le dossier quarante-huit douze zéro sept est clos.", "Le dossier 48 12 07 est clos."),
        // Douze chiffres ne font pas un téléphone, mais restent ensemble.
        ("Mon numéro client est zéro six douze douze trente trente quarante.", "Mon numéro client est 06 12 12 30 30 40."),
        ("J'habite à Paris soixante-quinze zéro onze.", "J'habite à Paris 75011."),
    ])
    func datesHoursAndCodes(said: String, written: String) {
        #expect(apply(said) == written)
    }

    @Test(arguments: [
        ("Le taux passe de deux virgule trois à trois virgule un pour cent.", "Le taux passe de 2,3 à 3,1 pour cent."),
        ("La marge est de un virgule cinq pour cent.", "La marge est de 1,5 pour cent."),
        ("La version trois point cinq point un est sortie.", "La version 3.5.1 est sortie."),
        ("La livraison coûte trois euros cinquante.", "La livraison coûte 3,50 euros."),
        ("Le mur fait un mètre cinq de haut.", "Le mur fait 1 m 05 de haut."),
        ("Il pèse soixante-huit kilos cinq.", "Il pèse 68,5 kilos."),
        ("La ville compte douze mille cinq cents habitants.", "La ville compte 12\u{00A0}500 habitants."),
        ("Ils ont levé deux millions d'euros.", "Ils ont levé 2 millions d'euros."),
        ("Le budget est de deux millions cinq cent mille euros.", "Le budget est de 2\u{00A0}500\u{00A0}000 euros."),
        ("J'ai un disque de deux to et seize go de mémoire.", "J'ai un disque de 2 To et 16 Go de mémoire."),
        ("Va page quarante-trois, étape trois, voie trois.", "Va page 43, étape 3, voie 3."),
        ("Il y aura entre huit et douze personnes.", "Il y aura entre 8 et 12 personnes."),
        ("On a deux heures devant nous.", "On a 2 heures devant nous."),
        ("Lyon est à deux heures de Paris.", "Lyon est à 2 heures de Paris."),
        ("On a roulé pendant deux heures et demie.", "On a roulé pendant 2h30."),
        ("Louis quatorze a vécu longtemps.", "Louis XIV a vécu longtemps."),
        ("Trente quarante personnes attendaient.", "30-40 personnes attendaient."),
        ("Dans les années vingt, tout allait bien.", "Dans les années 20, tout allait bien."),
    ])
    func measuresAndCounts(said: String, written: String) {
        #expect(apply(said).replacingOccurrences(of: "\u{202F}", with: "\u{00A0}") == written)
    }

    /// Ces nombres-là ne comptent pas, ou un écrivain les garderait en lettres.
    @Test(arguments: [
        "Je te l'ai dit trente-six mille fois.",
        "Supprime les deux premières lignes.", "On a testé trois fois et ça marche deux fois sur trois.",
        "On a roulé une heure et demie.", "On se voit à midi et demi.",
        "On se voit à une heure moins le quart.", "Mille mercis pour hier.", "C'est la troisième fois en deux jours.", "Un jour, un homme est venu.",
        "Un deux trois quatre cinq.", "Il manque 2.5 premières minutes.",
    ])
    func theseStayInWords(text: String) {
        #expect(apply(text) == text)
    }

    /// Réglages › Petits nombres.
    @Test func smallNumbersFollowTheSetting() {
        #expect(apply("Supprime les 2 premières lignes.") == "Supprime les deux premières lignes.")
        #expect(apply("On a testé trois fois.", words: false) == "On a testé 3 fois.")
        #expect(apply("Ils sont partis à deux.", words: false) == "Ils sont partis à deux.")
    }

    @Test func aTwelveHourClockKeepsItsMinutesForTheFormat() {
        let twelve = DictationDateFormat(clock: .twelveHour, timeStyle: .compact)
        #expect(apply("On se voit à neuf heures et quart.", dates: twelve) == "On se voit à 9 h 15.")
    }

    @Test(arguments: [
        ("Can you call me at three thirty?", "Can you call me at 3:30?"),
        ("Set a reminder for seven forty-five am.", "Set a reminder for 7:45 am."),
        ("The meeting starts at 2.30 in the afternoon.", "The meeting starts at 2:30 in the afternoon."),
        ("The meeting is on November third.", "The meeting is on November 3rd."),
        ("Revenue grew by two point one percent in twenty twenty-five.", "Revenue grew by 2.1 percent in 2025."),
        ("Version two point one point three is out.", "Version 2.1.3 is out."),
        ("We need two to four people.", "We need two to four people."),
    ])
    func englishNumbers(said: String, written: String) {
        #expect(apply(said, english: true) == written)
    }
}
