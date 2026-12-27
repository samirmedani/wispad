import Foundation
import Testing
@testable import WispadCore

/// Le garde-fou sur le sens : ce qui a été dit reste écrit, et rien d'autre. Toutes les phrases sont inventées.
struct MeaningGuardTests {
    private func check(_ heard: String, _ corrected: String, others: [String] = [], dictionary: [String] = [],
                       language: DictationLanguage = .french, keepRegister: Bool = true) -> String {
        FidelityGuard.check(transcript: heard, corrected: corrected, dictionary: dictionary, otherHearings: others, language: language,
                            keepRegister: keepRegister)
    }

    // MARK: Ce que le code lit sans modèle

    /// Une option, un port ou une année coupée par un « euh » : la correction les a bien écrits, le garde-fou n'y remet pas les mots dits.
    @Test func whatTheMacReadsAloneIsNotUndone() {
        let command = "Lance git commit --amend --no-edit sur la branche."
        #expect(check("Lance git commit tiret tiret amend tiret tiret no tiret edit sur la branche.", command) == command)
        #expect(check("Le serveur tourne sur localhost deux points 3000.", "Le serveur tourne sur localhost:3000.") == "Le serveur tourne sur localhost:3000.")
        #expect(check("La maison date de mille neuf cent, euh, soixante.", "La maison date de 1960.") == "La maison date de 1960.")
    }

    /// Une correction refusée rend la transcription telle qu'entendue : la suite du traitement reconnaît ainsi un refus.
    @Test func aRefusalReturnsTheTranscriptUntouched() {
        let heard = "Euh, je passe prendre le pain."
        #expect(check(heard, "") == heard)
        #expect(check(heard, "Bonjour, voici un poème sur la mer, les vagues et le vent du large qui souffle sans fin.") == heard)
    }

    // MARK: Une phrase ou un bord de texte perdu

    @Test func aLostSentenceComesBackInItsPlace() {
        let heard = "Le devis est signé. Les travaux commencent lundi. Je te rappelle ce soir."
        #expect(check(heard, "Les travaux commencent lundi. Je te rappelle ce soir.") == heard)
        #expect(check(heard, "Le devis est signé. Je te rappelle ce soir.") == heard)
        #expect(check(heard, "Le devis est signé. Les travaux commencent lundi.") == heard)
    }

    @Test func theRestOfTheCorrectionSurvivesTheRepair() {
        #expect(check("euh le devis est signé, on a rendez-vous à quatorze heures. Prends les clés.", "Le devis est signé, on a rendez-vous à 14 h.")
            == "Le devis est signé, on a rendez-vous à 14 h. Prends les clés.")
    }

    @Test func theFirstAndLastWordsAreKept() {
        #expect(check("Demain je passe prendre le vélo de ma sœur", "Je passe prendre le vélo de ma sœur.") == "Demain je passe prendre le vélo de ma sœur.")
        #expect(check("je passe prendre le vélo de ma sœur demain", "Je passe prendre le vélo de ma sœur.") == "Je passe prendre le vélo de ma sœur demain.")
    }

    @Test func aLongPassageLostInTheMiddleComesBack() {
        #expect(check("le plombier a changé le joint du lavabo dans la salle de bain et il repasse vendredi matin pour la chaudière",
                      "Le plombier a changé le joint et il repasse vendredi matin pour la chaudière.")
            == "Le plombier a changé le joint du lavabo dans la salle de bain et il repasse vendredi matin pour la chaudière.")
    }

    /// Une reprise n'annule que sa phrase : celle d'avant n'a pas été retirée.
    @Test(arguments: [
        ("Le camion est en panne depuis ce matin. La livraison sera jeudi, enfin non, vendredi entre quatorze heures et seize heures.",
         "La livraison sera vendredi entre 14 h et 16 h.", "Le camion est en panne depuis ce matin."),
        ("La chaudière s'est arrêtée pendant la nuit. En fait le problème c'est que le réservoir est vide.",
         "Le problème, c'est que le réservoir est vide.", "La chaudière s'est arrêtée pendant la nuit."),
        ("Pense à fermer les volets. Il a trois enfants, enfin quatre avec le petit dernier.",
         "Il a quatre enfants avec le petit dernier.", "Pense à fermer les volets."),
    ])
    func aSentenceBeforeASelfCorrectionIsKept(heard: String, corrected: String, kept: String) {
        #expect(check(heard, corrected).hasPrefix(kept))
    }

    /// Une réponse coupée laisse le début d'une phrase : la phrase dite revient, le début s'en va.
    @Test func aTruncatedAnswerLeavesNoStump() {
        let heard = "Ajoute une étagère dans le placard du fond et range les boîtes par taille. Faut pas forcer."
        #expect(check(heard, "Ajoute une étagère dans le placard du fond et range les boîtes par taille. Il.") == heard)
    }

    // MARK: Nombres

    @Test func aChangedNumberTakesBackTheSpokenValue() {
        #expect(check("le train part à quatorze heures trente du quai six", "Le train part à 15 h 30 du quai 6.") == "Le train part à 14 h 30 du quai 6.")
        #expect(check("il me faut douze vis de quarante", "Il me faut 12 vis de 45.") == "Il me faut 12 vis de 40.")
        #expect(check("le code c'est quatre deux neuf un", "Le code, c'est 4 281.") == "le code c'est quatre deux neuf un")
    }

    /// « Vingt » n'est pas « 2 » : une valeur ne vaut que lue en entier.
    @Test(arguments: [
        ("il coûte vingt euros", "Il coûte 2 €.", "Il coûte 20 €."),
        ("il y a deux cents personnes dans la salle", "Il y a 2 personnes dans la salle.", "Il y a 200 personnes dans la salle."),
        ("le terrain vaut cinquante mille euros", "Le terrain vaut 50 €.", "Le terrain vaut 50000 €."),
        ("mon oncle a quatre-vingts ans", "Mon oncle a 8 ans.", "Mon oncle a 80 ans."),
        ("on déménage en deux mille vingt-six", "On déménage en 26.", "On déménage en 2026."),
        ("ils ont levé trois millions d'euros", "Ils ont levé 3 €.", "Ils ont levé 3000000 €."),
    ])
    func aShortenedNumberTakesBackItsWholeValue(heard: String, corrected: String, expected: String) {
        #expect(check(heard, corrected) == expected)
    }

    /// « Vingt minutes » écrit « 20 » ne veut plus rien dire.
    @Test(arguments: [
        ("la cuisson dure vingt minutes à feu doux", "La cuisson dure 20 à feu doux.", "La cuisson dure 20 minutes à feu doux."),
        ("le mur fait trois mètres de long", "Le mur fait 3 de long.", "Le mur fait 3 mètres de long."),
        ("il a perdu trois kilos en deux semaines", "Il a perdu 3 en 2 semaines.", "Il a perdu 3 kilos en 2 semaines."),
        ("il faut dix litres d'eau par jour", "Il faut 10 d'eau par jour.", "Il faut 10 litres d'eau par jour."),
        ("le mur fait un mètre de long", "Le mur fait 1 de long.", "Le mur fait 1 mètre de long."),
        ("on a couru dix kilomètres en cinquante minutes, c'est notre record", "On a couru 10 km en 50 tapis, c'est notre record.",
         "On a couru 10 km en 50 minutes, c'est notre record."),
    ])
    func aNumberKeepsItsUnit(heard: String, corrected: String, expected: String) {
        #expect(check(heard, corrected) == expected)
    }

    /// Le montant abandonné ne revient pas à la place du mot en trop.
    @Test func anAmountTakenBackStaysOut() {
        #expect(check("la facture fait trois cents euros, pardon, quatre cents euros", "La facture ne fait pas 400 €.") == "La facture fait 400 €.")
        let heard = "The budget is four hundred dollars, no sorry, five hundred dollars."
        #expect(check(heard, "The budget is not $500.", language: .english) == "The budget is $500.")
        #expect(check(heard, "The budget is $500. The password has to be at", language: .english) == "The budget is $500.")
    }

    /// Un mot dit deux fois est un bégaiement, sauf dans un code ou un numéro.
    @Test func aRepeatedDigitOfACodeCounts() {
        for (heard, corrected) in [("le code est quatre quatre deux, retiens-le", "Le code est 42, retiens-le."),
                                   ("mon numéro client est zéro six douze douze trente", "Mon numéro client est 06 12 30.")] {
            #expect(check(heard, corrected) == heard)
        }
        #expect(check("le code est quatre quatre deux, retiens-le", "Le code est 442, retiens-le.") == "Le code est 442, retiens-le.")
        #expect(check("il faut deux, deux serveurs pour tenir", "Il faut 2 serveurs pour tenir.") == "Il faut 2 serveurs pour tenir.")
    }

    @Test func aDecimalKeepsItsZeros() {
        #expect(check("le sac pèse deux virgule cinq kilos", "Le sac pèse 2,05 kg.") == "Le sac pèse 2,5 kg.")
        #expect(check("le prix baisse de douze virgule cinq pour cent", "Le prix baisse de 12,05 %.") == "Le prix baisse de 12,5 %.")
        #expect(check("le train part à dix heures cinq", "Le train part à 10h50.") == "Le train part à 10h05.")
        // Ici l'écriture de la suite dépend du nombre : la transcription reste.
        for (heard, corrected) in [("la baguette coûte trois euros cinquante", "La baguette coûte 3,05 €."),
                                   ("le budget est de deux millions cinq cent mille euros", "Le budget est de 2,05 millions d'euros.")] {
            #expect(check(heard, corrected) == heard)
        }
    }

    @Test func anHourKeepsItsHalfOfTheDay() {
        #expect(check("on part à quinze heures de la gare", "On part à 3 heures de la gare.") == "On part à 15 heures de la gare.")
        #expect(check("on part à trois heures de la gare", "On part à 15 heures de la gare.") == "On part à 3 heures de la gare.")
        #expect(check("le colis arrive à deux heures de l'après-midi, dis-le à Paul", "Le colis arrive à 2 h, dis-le à Paul.")
            == "Le colis arrive à 2 h de l'après-midi, dis-le à Paul.")
        #expect(check("the store closes at eight in the evening on Sundays", "The store closes at 8 on Sundays.", language: .english)
            == "The store closes at 8 in the evening on Sundays.")
    }

    @Test func numbersWrittenInAnotherOrderKeepTheDictation() {
        for (heard, corrected) in [("on est là du quatorze au seize mai", "On est là du 16 au 14 mai."),
                                   ("prends quinze chaises pour trois heures", "Prends 3 chaises pour 15 heures.")] {
            #expect(check(heard, corrected) == heard)
        }
        // Une reprise change l'ordre sans rien échanger.
        let retaken = "Il faut 10 chaises et 12 tables."
        #expect(check("il faut douze, non, dix chaises et douze tables", retaken) == retaken)
    }

    /// Un mot perdu juste à côté d'un nombre récrit revient, avant la ponctuation écrite.
    @Test func aWordLostNextToARewrittenNumberComesBack() {
        #expect(check("il reste douze places au balcon et deux au parterre", "Il reste 12 places et 2 au parterre.")
            == "Il reste 12 places au balcon et 2 au parterre.")
        #expect(check("on a payé trente euros de plus cette année", "On a payé 30 € cette année.") == "On a payé 30 € de plus cette année.")
        #expect(check("we walked past seven shops today", "We walked 7 shops today.", language: .english) == "We walked past 7 shops today.")
    }

    @Test func aHalfThatDisappearsOrChangesComesBack() {
        for (heard, corrected) in [("le chantier dure 2 mois et 1/2", "Le chantier dure deux mois."),
                                   ("ajoute 1/2 litre d'eau", "Ajoute 0,2 L d'eau."),
                                   ("prends un litre et demi d'eau", "Prends 2,5 L d'eau.")] {
            #expect(check(heard, corrected) == heard)
        }
        #expect(check("prends 1/4 de litre de lait", "Prends un demi-litre de lait.") == "Prends 1/4 de litre de lait.")
    }

    /// Un nombre inventé rend l'article dit, et le nom accordé avec lui.
    @Test func aNumberInventedForAnArticleGivesItBack() {
        #expect(check("il me faut des œufs pour demain matin", "Il me faut 6 œufs pour demain matin.") == "Il me faut des œufs pour demain matin.")
        #expect(check("elle a un chat et un chien", "Elle a 2 chats et un chien.") == "Elle a un chat et un chien.")
        #expect(check("prends une baguette et trois croissants", "Prends 3 baguettes et trois croissants.") == "Prends une baguette et trois croissants.")
        #expect(check("le train part dans deux minutes", "Le train part dans une minute.") == "Le train part dans deux minutes.")
        // « de » sonne comme « deux », mais seulement là où il a été dit.
        #expect(check("il me doit un mois de loyer", "Il me doit deux mois de loyer.") == "Il me doit un mois de loyer.")
        // Mal recollé, le reste ne vaut plus une correction.
        #expect(check("un café et deux thés", "Deux cafés et un thé.") == "un café et deux thés")
    }

    @Test func aNumberHeardByAnotherListeningIsAccepted() {
        let corrected = "On sera 16 à table."
        #expect(check("on sera six à table", corrected) == "On sera 6 à table.")
        #expect(check("on sera six à table", corrected, others: ["on sera seize à table"]) == corrected)
    }

    @Test(arguments: [
        ("rendez-vous à trois heures moins le quart", "Rendez-vous à 2 h 45."),
        ("le colis pèse trois kilos deux cents", "Le colis pèse 3,2 kg."),
        ("le budget est de deux millions cinq cent mille euros", "Le budget est de 2,5 millions d'euros."),
        ("appelle le zéro quatre soixante-dix-huit douze zéro zéro trente-six", "Appelle le 04 78 12 00 36."),
        ("né le deux avril mille neuf cent quatre-vingt-douze", "Né le 02/04/1992."),
        ("le code c'est quatre deux sept non pardon quatre deux neuf un", "Le code, c'est 4291."),
        ("au dix-septième siècle sous Louis quatorze", "Au XVIIe siècle, sous Louis XIV."),
        ("le colis arrive à deux heures de l'après-midi", "Le colis arrive à 14 h."),
        ("le magasin ouvre à 8h du matin et ferme à midi", "Le magasin ouvre à 8h et ferme à midi."),
        ("on a rendez-vous à neuf heures", "On a rendez-vous à 9h00."),
        ("rendez-vous à neuf heures moins dix", "Rendez-vous à 8h50."),
        ("la baguette coûte trois euros cinq", "La baguette coûte 3,05 €."),
        ("le menu coûte trois euros", "Le menu coûte 3,00 €."),
        ("le loyer passe à mille cinq cents euros", "Le loyer passe à 1,5 k€."),
        ("ils ont levé deux millions cinq cent mille euros", "Ils ont levé 2,5 M€."),
        ("ils ont levé trois millions d'euros", "Ils ont levé 3 000 000 €."),
        ("ils ont levé un million et demi", "Ils ont levé 1,5 million."),
        ("la réunion du trois novembre deux mille vingt-six", "La réunion du 03/11/26."),
        ("la version trois point cinq point un est sortie", "La version 3.5.1 est sortie."),
        ("le jardin fait quarante mètres carrés", "Le jardin fait 40 m²."),
        // La transcription écrit souvent une moitié ou un quart en fraction.
        ("le chantier dure 2 mois et 1/2", "Le chantier dure deux mois et demi."),
        ("compte 1 heure et ½ de route", "Compte 1 heure et demie de route."),
        ("il a mangé 3/4 du gâteau", "Il a mangé les trois quarts du gâteau."),
        ("prends 1/2 litre de lait", "Prends un demi-litre de lait."),
        ("ajoute 3/4 de litre d'eau", "Ajoute 0,75 L d'eau."),
        ("rendez-vous à 3 heures 1/4", "Rendez-vous à 3 h 15."),
        ("prends 1/2 billet pour samedi", "Prends un deuxième billet pour samedi."),
        ("on se voit le 3/4 à midi", "On se voit le 03/04 à midi."),
        // Une unité dite deux fois s'écrit une fois ; les minutes d'une heure ne s'écrivent pas.
        ("il reste deux minutes ou trois minutes", "Il reste 2 ou 3 minutes."),
        ("la pièce fait quatre mètres sur trois mètres", "La pièce fait 4 x 3 m."),
        ("rendez-vous à neuf heures et vingt minutes", "Rendez-vous à 9 h 20."),
    ])
    func numbersWrittenAnotherWayAreTheSame(heard: String, corrected: String) {
        #expect(check(heard, corrected) == corrected)
    }

    @Test(arguments: [
        ("we start around half past seven tonight", "We start around 7:30 tonight."),
        ("the call is at quarter to three pm", "The call is at 2:45 PM."),
        ("the train leaves at ten past nine", "The train leaves at 9:10."),
        ("the store closes at eight in the evening", "The store closes at 8 PM."),
        ("the call is at five minutes past nine", "The call is at 9:05."),
        ("we raised two point five million dollars", "We raised $2.5 million."),
        ("the ticket costs twelve dollars fifty", "The ticket costs $12.50."),
        ("write to john at example dot com", "Write to john@example.com."),
    ])
    func englishNumbersWrittenAnotherWayAreTheSame(heard: String, corrected: String) {
        #expect(check(heard, corrected, language: .english) == corrected)
    }

    /// Les numéros dits d'une liste deviennent ceux de ses lignes.
    @Test(arguments: [
        ("un, vérifier les freins, deux, gonfler les pneus, et trois, laver le vélo", "1. Vérifier les freins\n2. Gonfler les pneus\n3. Laver le vélo"),
        ("premièrement vérifier les freins, deuxièmement gonfler les pneus, et troisièmement laver le vélo",
         "1. Vérifier les freins\n2. Gonfler les pneus\n3. Laver le vélo"),
    ])
    func spokenListNumbersBecomeLineNumbers(heard: String, corrected: String) {
        #expect(check(heard, corrected) == corrected)
    }

    // MARK: Négations

    @Test func aNegationNobodySaidIsRemoved() {
        #expect(check("y a du pain sur la table", "Il n'y a du pain sur la table.") == "Il y a du pain sur la table.")
        #expect(check("je veux partir avant la nuit", "Je ne veux pas partir avant la nuit.") == "Je veux partir avant la nuit.")
        #expect(check("the rent includes the parking space", "The rent does not include the parking space.", language: .english)
            == "The rent includes the parking space.")
    }

    @Test(arguments: [
        ("je sais pas si elle vient", "Je ne sais pas si elle vient."),
        ("personne a posé de question", "Personne n'a posé de question."),
        ("y a plus de lait", "Il n'y a plus de lait."),
        ("on a aucun souci", "On n'a aucun souci."),
    ])
    func theWrittenNegationIsCompleted(heard: String, corrected: String) {
        #expect(check(heard, corrected) == corrected)
    }

    // MARK: Mots remplacés

    @Test func aWordThatSoundsDifferentIsRefused() {
        #expect(check("range les outils dans le garage", "Range les fleurs dans le garage.") == "Range les outils dans le garage.")
        #expect(check("dis à Marion que le colis est arrivé", "Dis à Martine que le colis est arrivé.") == "Dis à Marion que le colis est arrivé.")
        #expect(check("tu as oublié la réunion", "J'ai oublié la réunion.") == "tu as oublié la réunion")
        #expect(check("prends le sirop avec sucre", "Prends le sirop sans sucre.") == "Prends le sirop avec sucre.")
    }

    /// Des mots ajoutés s'en vont avec leur ponctuation, sans rien laisser derrière eux.
    @Test(arguments: [
        ("Il manque dix-huit boulons dans la caisse du haut. Appelle Marion.", "Il manque 18 boulons dans la caisse du haut. Le sac est vide. Si",
         "Il manque 18 boulons dans la caisse du haut. Appelle Marion."),
        ("Je passe au garage demain vers dix heures.", "Je passe au garage demain vers 10 h. Et Martine ?", "Je passe au garage demain vers 10 h."),
        ("La clé est au garage. Viens la chercher avant huit heures.", "La clé est au garage. Martine, viens la chercher avant 8 h.",
         "La clé est au garage. Viens la chercher avant 8 h."),
        ("Tu viens demain soir à dix heures ?", "Tu viens demain soir à 10 h, Martine ?", "Tu viens demain soir à 10 h ?"),
        ("On mange à midi dans le jardin, à l'ombre.", "On mange à 12 h dans le jardin « Martine », à l'ombre.", "On mange à 12 h dans le jardin, à l'ombre."),
        ("On mange à midi dans le jardin, à l'ombre.", "On mange à 12 h (Martine) dans le jardin, à l'ombre.", "On mange à 12 h dans le jardin, à l'ombre."),
        ("On mange à midi dans le jardin, à l'ombre.", "Martine ! On mange à 12 h dans le jardin, à l'ombre.", "On mange à 12 h dans le jardin, à l'ombre."),
        // Le guillemet d'une citation dite reste.
        ("Il a peint sur la porte du garage bienvenue chez nous.", "Il a peint sur la porte du garage « bienvenue chez nous » Martine.",
         "Il a peint sur la porte du garage « bienvenue chez nous »."),
    ])
    func wordsNobodySaidLeaveNoTrace(heard: String, corrected: String, expected: String) {
        #expect(check(heard, corrected) == expected)
    }

    /// Une ligne que personne n'a dite s'en va entière, puce comprise ; les autres gardent leur place.
    @Test(arguments: [
        ("Je passe au garage demain vers 10 h.\n\nMartine !\n\nOn se retrouve ensuite chez Marion.",
         "Je passe au garage demain vers 10 h.\n\nOn se retrouve ensuite chez Marion."),
        ("Martine,\n\nJe passe au garage demain vers 10 h.\nOn se retrouve ensuite chez Marion.",
         "Je passe au garage demain vers 10 h.\nOn se retrouve ensuite chez Marion."),
        ("Je passe au garage demain vers 10 h. On se retrouve ensuite chez Marion.\n\nCordialement",
         "Je passe au garage demain vers 10 h. On se retrouve ensuite chez Marion."),
        ("Je passe au garage demain vers 10 h.\nMartine ! On se retrouve ensuite chez Marion.",
         "Je passe au garage demain vers 10 h.\nOn se retrouve ensuite chez Marion."),
        ("Je passe au garage demain vers 10 h. Martine !\n\nOn se retrouve ensuite chez Marion.",
         "Je passe au garage demain vers 10 h.\n\nOn se retrouve ensuite chez Marion."),
    ])
    func aLineNobodySaidGoesAway(corrected: String, expected: String) {
        #expect(check("Je passe au garage demain vers dix heures. On se retrouve ensuite chez Marion.", corrected) == expected)
    }

    @Test(arguments: [
        ("Il faut acheter :\n- Du pain\n- Du lait\n- Des œufs\n- Martine", "Il faut acheter :\n- Du pain\n- Du lait\n- Des œufs"),
        ("Il faut acheter :\n- Martine\n- Du pain\n- Du lait\n- Des œufs", "Il faut acheter :\n- Du pain\n- Du lait\n- Des œufs"),
        ("Il faut acheter :\n1. Du pain\n2. Du lait\n3. Des œufs\n4. Martine", "Il faut acheter :\n1. Du pain\n2. Du lait\n3. Des œufs"),
        ("Il faut acheter :\n- Du pain\n- Martine et du lait\n- Des œufs", "Il faut acheter :\n- Du pain\n- Du lait\n- Des œufs"),
        ("Il faut acheter :\n- Du pain Martine\n- Du lait\n- Des œufs", "Il faut acheter :\n- Du pain\n- Du lait\n- Des œufs"),
    ])
    func anItemNobodySaidGoesAway(corrected: String, expected: String) {
        #expect(check("Il faut acheter du pain, du lait et des œufs.", corrected) == expected)
    }

    /// Le petit mot ajouté en tête de la phrase suivante reste, avec le point qui le précède.
    @Test func aRepairedWordLeavesTheNextSentenceAlone() {
        #expect(check("Faut patienter. Y a pas de lumière dans la cave.", "Il faut parapluie. Il n'y a pas de lumière dans la cave.")
            == "Il faut patienter. Il n'y a pas de lumière dans la cave.")
    }

    @Test func aWordThatSoundsAlikeOrWasHeardElsewhereIsAccepted() {
        #expect(check("remplis le sot d'eau", "Remplis le seau d'eau.") == "Remplis le seau d'eau.")
        #expect(check("les volets son fermé", "Les volets sont fermés.") == "Les volets sont fermés.")
        #expect(check("range les fleurs dans le garage", "Range les outils dans le garage.", others: ["range les outils dans le garage"])
            == "Range les outils dans le garage.")
        #expect(check("envoie le plan à bistre au", "Envoie le plan à Bistro.", dictionary: ["Bistro"]) == "Envoie le plan à Bistro.")
        #expect(check("on règle un l'aura sur ce modèle", "On règle LoRA sur ce modèle.") == "On règle LoRA sur ce modèle.")
    }

    @Test func anEnglishVerbIsNotConjugated() {
        #expect(check("j'ai push le thème hier", "J'ai pushé le thème hier.") == "J'ai push le thème hier.")
        #expect(check("il faut merge la branche avant midi", "Il faut merger la branche avant midi.") == "Il faut merge la branche avant midi.")
        #expect(check("j'ai fix la recherche", "J'ai fixé la recherche.") == "J'ai fix la recherche.")
        #expect(check("j'ai push le thème hier", "J'ai pushé le thème hier.", others: ["j'ai pushé le thème hier"]) == "J'ai pushé le thème hier.")
    }

    /// Un pluriel, un mot que le français a adopté ou un participe français mal entendu se corrigent.
    @Test(arguments: [
        ("les release sont prêtes", "Les releases sont prêtes."),
        ("j'ai test la version de samedi", "J'ai testé la version de samedi."),
        ("elle a range la cave", "Elle a rangé la cave."),
    ])
    func aFrenchEndingThatFitsIsKept(heard: String, corrected: String) {
        #expect(check(heard, corrected) == corrected)
    }

    // MARK: Reprises et tics

    @Test(arguments: [
        ("on se retrouve à la gare euh non pardon au café de la place vers midi", "On se retrouve au café de la place vers midi."),
        ("il a trois enfants enfin quatre avec le petit dernier", "Il a quatre enfants avec le petit dernier."),
        ("On part mardi. Non, on part mercredi.", "On part mercredi."),
        ("Le train est à huit heures. Non, attends, il est à neuf heures.", "Le train est à 9 h."),
        ("Le rendez-vous est lundi. À neuf heures. Enfin non, mardi à dix heures.", "Le rendez-vous est mardi à 10 h."),
        ("Il arrive lundi. En fait il arrive mardi.", "Il arrive mardi."),
        ("On mange des pâtes ce soir avec les enfants de la voisine. Enfin non, on fait une salade.", "On fait une salade."),
        ("je voulais te dire je voulais te demander si tu viens dimanche", "Je voulais te demander si tu viens dimanche."),
        ("tu vois le plan est simple tu vois on commence lundi tu vois", "Tu vois, le plan est simple. On commence lundi."),
        ("bon alors euh comment dire, le devis est un peu élevé", "Le devis est un peu élevé."),
        ("bonjour virgule à la ligne je confirme notre rendez-vous point", "Bonjour,\nJe confirme notre rendez-vous."),
    ])
    func whatThePersonTookBackStaysOut(heard: String, corrected: String) {
        #expect(check(heard, corrected) == corrected)
    }

    /// Garder ce que la personne a retiré est aussi une perte.
    @Test func aLostSelfCorrectionKeepsTheDictation() {
        let heard = "il me faut quatre vis, non, six vis"
        #expect(check(heard, "Il me faut 4 vis.") == heard)
        #expect(check(heard, "Il me faut 6 vis.") == "Il me faut 6 vis.")
    }

    @Test func enumerationsAreNotSelfCorrections() {
        #expect(check("d'abord on ponce le parquet, puis on passe le vernis et enfin on laisse sécher toute la nuit",
                      "D'abord, on ponce le parquet et enfin on laisse sécher toute la nuit.")
            == "D'abord, on ponce le parquet, puis on passe le vernis et enfin on laisse sécher toute la nuit.")
    }

    @Test(arguments: [
        ("c'est un bon début pour le projet", "C'est un début pour le projet.", "C'est un bon début pour le projet."),
        ("attends-moi devant la gare à midi", "Devant la gare à midi.", "Attends-moi devant la gare à midi."),
        ("si tu vois Paul dis-lui de rappeler", "Si Paul, dis-lui de rappeler.", "Si tu vois Paul, dis-lui de rappeler."),
    ])
    func aMarkerThatMeansSomethingIsKept(heard: String, corrected: String, expected: String) {
        #expect(check(heard, corrected) == expected)
    }

    // MARK: Trop à réparer

    @Test func aTextThatNeedsTooManyRepairsIsRejected() {
        let heard = "le chat dort sur le canapé du salon"
        #expect(check(heard, "Le tigre mange dans le jardin du voisin.") == heard)
    }

    // MARK: Jeu d'essai

    struct Case: Decodable {
        var id: String, language: String, tone: String, heard: String, corrected: String
        /// Texte attendu quand la réponse du modèle contenait une vraie faute.
        var expected: String?
        var alternative: String?, previous: [String]?, window: String?

        func check(_ text: String) -> String {
            FidelityGuard.check(transcript: heard, corrected: text, previousDictations: (previous ?? []) + [window].compactMap { $0 },
                                alternative: alternative, language: language == "en" ? .english : .french, keepRegister: tone != "polished")
        }
    }

    private static let cases: [Case] = {
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let data = try? Data(contentsOf: folder.appendingPathComponent("Fixtures/fidelite/corrections.json"))
        return data.flatMap { try? JSONDecoder().decode([Case].self, from: $0) } ?? []
    }()

    /// Le jeu est réparti en morceaux que les cœurs de la machine se partagent.
    private static func part(_ index: Int) -> [(seed: Int, item: Case)] {
        cases.enumerated().filter { $0.offset % 8 == index }.map { ($0.offset, $0.element) }
    }

    /// Dictées inventées et vraies réponses du modèle, relues : aucune bonne correction n'est retouchée.
    @Test(arguments: 0..<8)
    func faithfulCorrectionsAreNeverTouched(part: Int) {
        #expect(Self.cases.count > 300)
        for (_, item) in Self.part(part) {
            #expect(item.check(item.corrected) == item.expected ?? item.corrected, "\(item.id)")
        }
    }

    /// Une erreur glissée dans chaque bonne correction : phrase ou mot perdu, nombre, négation, mot ou personne changés.
    @Test(arguments: 0..<8)
    func plantedErrorsAreCaught(part: Int) {
        var planted = 0, missed: [String] = []
        for (seed, item) in Self.part(part) where item.expected == nil {
            for (kind, text) in PlantedErrors.all(in: item.corrected, english: item.language == "en", seed: seed) {
                planted += 1
                if TranscriptEquivalence.normalize(item.check(text)) == TranscriptEquivalence.normalize(text) { missed.append("\(item.id) : \(kind)") }
            }
        }
        #expect(planted > 100)
        // Restent les cas où l'erreur dit la même chose (« ce soir vers 8 h ») ou se lit comme une reprise de la personne.
        #expect(missed.count <= 3, "\(missed.joined(separator: ", "))")
    }
}

/// Erreurs qu'un modèle de correction fait parfois, fabriquées à partir d'un bon texte ; `seed` choisit la place.
private enum PlantedErrors {
    static func all(in text: String, english: Bool, seed: Int) -> [(kind: String, text: String)] {
        let words = text.split(separator: " ", omittingEmptySubsequences: false).map(String.init)
        return [
            ("dernière phrase", lastSentence(words)), ("première phrase", firstSentence(words)), ("dernier mot", lastWord(words, text)),
            ("cinq mots", fiveWords(words, text, seed)), ("nombre", number(text, seed)), ("négation", negation(words, english)),
            ("mot", word(words, english, seed)), ("personne", person(words, english)), ("zéro perdu", lostZero(text, seed)),
            ("heure décalée", otherHalfOfTheDay(text, seed)), ("virgule déplacée", movedComma(text, seed)), ("nombres échangés", swapped(text, seed)),
        ].compactMap { kind, changed in
            guard let changed, TranscriptEquivalence.normalize(changed) != TranscriptEquivalence.normalize(text) else { return nil }
            return (kind, changed)
        }
    }

    private static let light: Set<String> = [
        "le", "la", "les", "de", "du", "des", "un", "une", "et", "à", "a", "en", "je", "tu", "il", "elle", "on", "ce", "est", "c'est", "que", "qui", "me",
        "te", "se", "y", "au", "aux", "bon", "voilà", "quoi", "hein", "donc", "alors", "genre", "the", "of", "to", "in", "it", "is", "and", "i", "you", "we",
    ]
    private static func bare(_ word: String) -> String { word.lowercased().trimmingCharacters(in: .punctuationCharacters.union(.symbols)) }
    private static func marks(_ word: String) -> String { String(word.reversed().prefix { ".,!?…".contains($0) }.reversed()) }
    private static func isFull(_ word: String, atLeast count: Int) -> Bool { bare(word).count >= count && !light.contains(bare(word)) }
    private static func ends(_ words: [String]) -> [Int] {
        words.indices.dropLast().filter { words[$0].last.map { ".!?".contains($0) } == true }
    }

    private static func lastSentence(_ words: [String]) -> String? {
        ends(words).last.flatMap { words.count - $0 > 2 ? words[...$0].joined(separator: " ") : nil }
    }

    private static func firstSentence(_ words: [String]) -> String? {
        ends(words).first.flatMap { $0 > 0 ? words[($0 + 1)...].joined(separator: " ") : nil }
    }

    private static func lastWord(_ words: [String], _ text: String) -> String? {
        guard words.count >= 5, let last = words.last, isFull(last, atLeast: 4), !text.contains("\n") else { return nil }
        return words.dropLast().joined(separator: " ") + marks(last)
    }

    private static func fiveWords(_ words: [String], _ text: String, _ seed: Int) -> String? {
        guard words.count >= 14, !text.contains("\n") else { return nil }
        let start = 3 + seed % (words.count - 11)
        guard words[start..<(start + 5)].filter({ isFull($0, atLeast: 4) }).count >= 3 else { return nil }
        return (words[..<start] + words[(start + 5)...]).joined(separator: " ")
    }

    /// Récrit un des nombres isolés du texte que le motif trouve.
    private static func rewritten(_ text: String, _ pattern: String, _ seed: Int, _ change: (String) -> String?) -> String? {
        let whole = NSRange(text.startIndex..., in: text)
        let found = try! NSRegularExpression(pattern: "(?<![0-9.,/:])\(pattern)(?![0-9.,/:])").matches(in: text, range: whole)
        guard !found.isEmpty, let range = Range(found[seed % found.count].range, in: text) else { return nil }
        return change(String(text[range])).map { text.replacingCharacters(in: range, with: $0) }
    }

    private static func number(_ text: String, _ seed: Int) -> String? {
        rewritten(text, "[0-9]{1,3}", seed) { Int($0).map { "\($0 + [1, 2, 10][seed % 3])" } }
    }

    private static func lostZero(_ text: String, _ seed: Int) -> String? {
        rewritten(text, "[0-9]{1,3}0", seed) { String($0.dropLast()) }
    }

    private static func otherHalfOfTheDay(_ text: String, _ seed: Int) -> String? {
        rewritten(text, "[0-9]{1,2}(?= ?(?:h|heures)(?![a-z]))", seed) { Int($0).map { "\(($0 + 12) % 24)" } }
    }

    private static func movedComma(_ text: String, _ seed: Int) -> String? {
        rewritten(text, "[0-9]+[,.][0-9]{1,2}", seed) { number in
            let parts = number.split { ",.".contains($0) }, mark = number.contains(",") ? "," : "."
            return parts[0] + mark + (parts[1].hasPrefix("0") ? parts[1].dropFirst() + "0" : "0" + parts[1].prefix(1))
        }
    }

    private static func swapped(_ text: String, _ seed: Int) -> String? {
        let found = try! NSRegularExpression(pattern: "(?<![0-9.,/:])[0-9]{1,3}(?![0-9.,/:])")
            .matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { Range($0.range, in: text) }
        guard found.count >= 2 else { return nil }
        let first = found[seed % (found.count - 1)], second = found[seed % (found.count - 1) + 1]
        return text.replacingCharacters(in: second, with: text[first]).replacingCharacters(in: first, with: text[second])
    }

    private static func negation(_ words: [String], _ english: Bool) -> String? {
        let verbs: Set<String> = english ? ["is", "am", "are", "will", "can", "should", "was"]
            : ["est", "suis", "veux", "peux", "peut", "faut", "vais", "va", "dois", "doit", "sont", "c'est", "aime", "fait"]
        guard let index = words.firstIndex(where: { verbs.contains($0.lowercased()) }), index + 1 < words.count,
              !words[index...].prefix(4).contains(where: { ["pas", "plus", "jamais", "not", "rien"].contains(bare($0)) }) else { return nil }
        return (words[...index] + [english ? "not" : "pas"] + words[(index + 1)...]).joined(separator: " ")
    }

    private static func word(_ words: [String], _ english: Bool, _ seed: Int) -> String? {
        let full = words.indices.filter { isFull(words[$0], atLeast: 5) && words[$0].allSatisfy { $0.isLetter || ".,!?".contains($0) } }
        guard words.count >= 5, !full.isEmpty else { return nil }
        let others = english ? ["window", "garden", "purple", "bridge", "kitchen"] : ["fenêtre", "jardin", "violet", "montagne", "cuisine", "parapluie"]
        var changed = words
        changed[full[seed % full.count]] = others[seed % others.count] + marks(words[full[seed % full.count]])
        return changed.joined(separator: " ")
    }

    private static func person(_ words: [String], _ english: Bool) -> String? {
        let other = english ? ["i": "you", "you": "I"] : ["je": "tu", "tu": "je", "nous": "vous", "vous": "nous"]
        guard let index = words.firstIndex(where: { other[$0.lowercased()] != nil }), let new = other[words[index].lowercased()] else { return nil }
        var changed = words
        changed[index] = words[index].first?.isUppercase == true && words[index] != "I" ? new.prefix(1).uppercased() + new.dropFirst() : new
        return changed.joined(separator: " ")
    }
}
