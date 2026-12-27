import Testing
@testable import WispadCore

/// « Quand tu parles de toi » : ce qui se rapporte à la personne qui dicte s'accorde au genre choisi. Le reste de la phrase
/// ne bouge jamais.
struct SpeakerAgreementTests {
    private func feminine(_ text: String, _ language: DictationLanguage = .french) -> String {
        SpeakerAgreementRule.apply(text, agreement: .feminine, language: language)
    }

    private func masculine(_ text: String) -> String {
        SpeakerAgreementRule.apply(text, agreement: .masculine, language: .french)
    }

    /// Les deux colonnes disent la même chose : chacune devient l'autre selon le choix, et ne bouge plus ensuite.
    @Test(arguments: [
        // Être.
        ("Je suis allé au marché.", "Je suis allée au marché."),
        ("Je me suis trompé de numéro.", "Je me suis trompée de numéro."),
        ("Ce soir je suis seul.", "Ce soir je suis seule."),
        ("Hier j'étais très fatigué.", "Hier j'étais très fatiguée."),
        ("Je ne suis pas encore arrivé.", "Je ne suis pas encore arrivée."),
        ("j'suis parti tôt", "j'suis partie tôt"),
        ("Je suis né à Lyon.", "Je suis née à Lyon."),
        ("Je suis très professionnel.", "Je suis très professionnelle."),
        ("Si j’étais prévenu, je viendrais.", "Si j’étais prévenue, je viendrais."),
        ("Suis-je obligé de répondre ?", "Suis-je obligée de répondre ?"),
        ("C'est moi qui suis chargé du dossier.", "C'est moi qui suis chargée du dossier."),
        // Prononcés différemment : le choix décide aussi.
        ("Je suis content du résultat.", "Je suis contente du résultat."),
        ("Je suis prêt.", "Je suis prête."),
        ("Je suis heureux d'être là.", "Je suis heureuse d'être là."),
        ("Je suis nouveau ici.", "Je suis nouvelle ici."),
        ("Je suis inquiet pour demain.", "Je suis inquiète pour demain."),
        ("Je suis fou de joie.", "Je suis folle de joie."),
        ("Je suis très sportif.", "Je suis très sportive."),
        ("Je suis développeur.", "Je suis développeuse."),
        ("Je suis mort de rire.", "Je suis morte de rire."),
        // Petits mots entre « je » et le verbe, ou avant l'adjectif.
        ("J'y suis allé hier.", "J'y suis allée hier."),
        ("Je n'y suis pas encore allé.", "Je n'y suis pas encore allée."),
        ("J'en suis sûr.", "J'en suis sûre."),
        ("Je n'en suis pas tout à fait certain.", "Je n'en suis pas tout à fait certaine."),
        ("Je vous en suis reconnaissant.", "Je vous en suis reconnaissante."),
        ("Je suis quand même un peu déçu.", "Je suis quand même un peu déçue."),
        ("Je suis franchement surpris.", "Je suis franchement surprise."),
        // Suites.
        ("Je suis fatigué et énervé.", "Je suis fatiguée et énervée."),
        ("Je suis crevé, stressé et content à la fois.", "Je suis crevée, stressée et contente à la fois."),
        ("Je suis malade et fatigué.", "Je suis malade et fatiguée."),
        ("Je ne suis ni fatigué ni inquiet.", "Je ne suis ni fatiguée ni inquiète."),
        ("Je suis resté tranquille.", "Je suis restée tranquille."),
        ("Je suis rentré épuisé hier.", "Je suis rentrée épuisée hier."),
        ("Je suis tombé amoureux.", "Je suis tombée amoureuse."),
        ("Je me suis senti obligé de venir.", "Je me suis sentie obligée de venir."),
        // Autres verbes.
        ("Je me sens perdu.", "Je me sens perdue."),
        ("J'ai été surpris et déçu.", "J'ai été surprise et déçue."),
        ("Je n'ai jamais été convaincu.", "Je n'ai jamais été convaincue."),
        ("Je reste persuadé que ça marche.", "Je reste persuadée que ça marche."),
        ("J'ai l'air fatigué.", "J'ai l'air fatiguée."),
        ("Me voilà rassuré.", "Me voilà rassurée."),
        // Infinitifs.
        ("Je vais être prêt à midi.", "Je vais être prête à midi."),
        ("Je voudrais en être sûr.", "Je voudrais en être sûre."),
        ("J'ai besoin d'être rassuré.", "J'ai besoin d'être rassurée."),
        ("J'ai l'impression d'être suivi.", "J'ai l'impression d'être suivie."),
        ("Je crois m'être trompé.", "Je crois m'être trompée."),
        ("Je n'aime pas me sentir obligé.", "Je n'aime pas me sentir obligée."),
        ("C'est juste pour être sûr.", "C'est juste pour être sûre."),
        // « m' » complément.
        ("Ça m'a énervé.", "Ça m'a énervée."),
        ("Ils m'ont prévenu hier.", "Ils m'ont prévenue hier."),
        ("Tu m'as vraiment convaincu.", "Tu m'as vraiment convaincue."),
        ("Il m'a appelé ce matin.", "Il m'a appelée ce matin."),
        ("Je crois que ça m'a stressé.", "Je crois que ça m'a stressée."),
        ("Ça m'a rendu fou.", "Ça m'a rendue folle."),
        ("Le bruit me rend fou.", "Le bruit me rend folle."),
        ("Elle m'a laissé seul.", "Elle m'a laissée seule."),
        // « tout seul ».
        ("Je suis tout seul.", "Je suis toute seule."),
        ("Je suis tout ému.", "Je suis tout émue."),
        ("Je l'ai fait tout seul.", "Je l'ai fait toute seule."),
        ("Je vais me débrouiller tout seul.", "Je vais me débrouiller toute seule."),
        // Sans sujet.
        ("Désolé, je suis en retard.", "Désolée, je suis en retard."),
        ("Je ne peux pas venir, désolé.", "Je ne peux pas venir, désolée."),
        ("Ah oui désolé du retard.", "Ah oui désolée du retard."),
        ("Content de te voir.", "Contente de te voir."),
        ("Pas trop sûr que ça marche.", "Pas trop sûre que ça marche."),
        ("Enchanté !", "Enchantée !"),
        ("Encore désolé pour hier.", "Encore désolée pour hier."),
        ("Trop content !", "Trop contente !"),
        ("Fatigué, je préfère rentrer.", "Fatiguée, je préfère rentrer."),
        ("Étant fatigué, je préfère rentrer.", "Étant fatiguée, je préfère rentrer."),
        // Loin du verbe : la phrase entière s'accorde, pas la moitié.
        ("Je suis content d'être arrivé.", "Je suis contente d'être arrivée."),
        ("Je suis ravi d'avoir été invité.", "Je suis ravie d'avoir été invitée."),
        ("Je serai absent lundi et présent mardi.", "Je serai absente lundi et présente mardi."),
        ("Je me sens mal, un peu stressé.", "Je me sens mal, un peu stressée."),
        ("Je suis en train de devenir fou.", "Je suis en train de devenir folle."),
        ("Je suis le seul à être venu.", "Je suis la seule à être venue."),
        ("J'ai été le premier informé.", "J'ai été la première informée."),
        ("Je suis le plus jeune.", "Je suis la plus jeune."),
        ("Je mange seul ce soir.", "Je mange seule ce soir."),
        ("Merci de m'avoir aidé.", "Merci de m'avoir aidée."),
        ("Il m'a mis en copie.", "Il m'a mise en copie."),
        ("Ça me laisse perplexe et inquiet.", "Ça me laisse perplexe et inquiète."),
        // Paroles de la personne.
        ("J'ai dit « je suis prêt ».", "J'ai dit « je suis prête »."),
        ("Je lui ai répondu : je suis occupé.", "Je lui ai répondu : je suis occupée."),
        ("Elle a dit que je suis arrivé.", "Elle a dit que je suis arrivée."),
    ])
    func bothChoicesAgree(man: String, woman: String) {
        #expect(masculine(woman) == man)
        #expect(feminine(man) == woman)
        #expect(masculine(man) == man)
        #expect(feminine(woman) == woman)
    }

    @Test(arguments: [
        // Quelqu'un d'autre.
        "Tu es allé où ?", "Il est parti.", "Tu es prêt ?", "Marc est content.", "Il est désolé.",
        "Je pense que Marc est arrivé.", "Je crois qu'il est fatigué.", "Je lui ai demandé d'être prêt.",
        "Je l'ai laissé tout seul.", "Le programme tourne tout seul.", "Je sais que ça marche tout seul.",
        "Il m'a dit : je suis fatigué.", "Paul m'a répondu « je suis prêt ».",
        // Participe suivi de son complément d'objet, ou invariable.
        "Je me suis lavé les mains.", "Je me suis acheté une voiture.", "Je me suis demandé si c'était utile.",
        "Je me suis rendu compte de l'erreur.", "Il m'a donné la clé.", "Il m'a appelé un taxi.", "Il m'a parlé hier.",
        // Avoir, « suivre », nom, nom propre, pluriel.
        "J'ai mangé.", "Je suis le cours.", "Je suis à côté.", "Je suis Michel.", "Je suis là.", "On est fatigué.",
        "Nous sommes arrivés.", "Je suis un homme.", "Je suis tout ouïe.",
        // Suites qui parlent d'autre chose.
        "Je suis rentrée, café servi à midi.", "Je suis prête, prix vérifié.", "Je garde le texte seul.", "Ça m'a pris deux heures.",
        "Je suis contente du résultat publié et validé.", "Je suis le premier cours du soir.",
    ])
    func feminineLeavesTheRestAlone(input: String) {
        #expect(feminine(input) == input)
    }

    @Test(arguments: [
        // Quelqu'un ou quelque chose d'autre.
        "Elle est partie.", "Tu es prête ?", "Tu es contente ?", "Anna est arrivée, je suis content.", "Elle est triste et désolée.",
        "Je pense que ma sœur est fatiguée.", "Je crois qu'elle est prête.", "Je lui ai demandé d'être prête.",
        "J'aide ma fille à être prête.", "Je l'ai laissée toute seule.", "La machine tourne toute seule.",
        "Contente de son achat, elle est repartie.", "Prête à partir ?", "Sûre de toi ?", "C'est une bonne idée.",
        "La lettre qu'elle m'a donnée est perdue.", "La clé que Marc m'a laissée est cassée.", "Je l'ai trouvée fermée.",
        "La page doit être validée.", "J'ai relu la page pour être sûr qu'elle est finie.",
        // Paroles rapportées.
        "Elle m'a dit : je suis fatiguée.", "Anna m'a répondu « je suis prête ».", "Le message « je suis arrivée » est de Julie.",
        // Noms et formules.
        "Je suis nulle part.", "Je suis partie prenante du projet.", "Je suis première année.", "Je suis la formation.",
        "Je suis une personne patiente.", "Je suis rentré, idée du soir.", "Je suis parti, arrivée prévue à 18 h.",
        "Je suis content, chère Anna.", "Je suis fatigué, quelle journée !", "Je suis content, elle aussi.",
        "Je suis en réunion, porte fermée.", "Je suis content et la page est finie.", "Je suis Michelle.", "Je suis sage-femme.",
        "Je suis la seule personne disponible.", "Je veux une seule page.", "Elle disait toujours je suis fatiguée.",
    ])
    func masculineLeavesTheRestAlone(input: String) {
        #expect(masculine(input) == input)
    }

    /// Le masculin suffit là où le féminin hésite : sans objet féminin possible, et pour un groupe où se trouve un homme.
    @Test(arguments: [
        ("Je me suis achetée une voiture.", "Je me suis acheté une voiture."),
        ("Je me suis demandée si c'était utile.", "Je me suis demandé si c'était utile."),
        ("Je me suis faite avoir.", "Je me suis fait avoir."),
        ("Je me suis coupée les cheveux.", "Je me suis coupé les cheveux."),
        ("Ça m'a prise deux heures.", "Ça m'a pris deux heures."),
        ("Merci de m'avoir donnée la clé.", "Merci de m'avoir donné la clé."),
        ("Je suis content de la page relue et validée.", "Je suis content de la page relue et validée."),
        ("On est arrivées à midi.", "On est arrivés à midi."),
        ("On est contente.", "On est content."),
        ("Nous sommes bien rentrées.", "Nous sommes bien rentrés."),
        ("Nous nous sommes trompées.", "Nous nous sommes trompés."),
        ("On était toutes heureuses et fatiguées.", "On était tous heureux et fatigués."),
    ])
    func masculineAlsoFixes(input: String, expected: String) {
        #expect(masculine(input) == expected)
        #expect(masculine(expected) == expected)
    }

    @Test func linesAndCapitalsAreKept() {
        #expect(masculine("Désolée du retard.\n- Je suis prête\n- Contente de venir") == "Désolé du retard.\n- Je suis prêt\n- Content de venir")
        #expect(masculine("Elle a écrit « coucou\nje suis prête") == "Elle a écrit « coucou\nje suis prêt")
        #expect(masculine("Je suis sure de moi, chuis prête.") == "Je suis sûr de moi, chuis prêt.")
        #expect(masculine("") == "" && masculine("…") == "…" && masculine("je") == "je" && masculine("Je suis") == "Je suis")
    }

    @Test func asHeardAndEnglishChangeNothing() {
        #expect(SpeakerAgreementRule.apply("Je suis allée.", agreement: .asHeard, language: .french) == "Je suis allée.")
        #expect(feminine("I am tired.", .english) == "I am tired.")
        #expect(feminine("Je suis allé.", .english) == "Je suis allé.")
        #expect(feminine("Bon, je suis allé au cinéma avec Paul.", .auto) == "Bon, je suis allée au cinéma avec Paul.")
    }

    /// Chaque paire se défait comme elle se fait, et aucun mot n'est à la fois masculin et féminin.
    @Test func pairsAreSound() {
        let pairs = SpeakerAgreementWords.feminine
        for (man, woman) in pairs {
            #expect(man != woman && SpeakerAgreementWords.masculine[woman] == man, "\(man) / \(woman)")
            #expect(pairs[woman] == nil, "\(woman) est aussi un masculin")
        }
        #expect(pairs["premier"] == "première" && pairs["inquiet"] == "inquiète" && pairs["ancien"] == "ancienne" && pairs["gros"] == "grosse")
        #expect(pairs["jaloux"] == "jalouse" && pairs["naïf"] == "naïve" && pairs["joueur"] == "joueuse" && pairs["lecteur"] == "lectrice")
    }

    @Test func promptAsksForTheChosenAgreementInFrenchOnly() {
        var request = CorrectionRequest(transcript: "je suis allé au marché")
        #expect(!CorrectionPrompt.system(for: request).contains("la personne qui dicte est un"))
        request.speakerAgreement = .feminine
        #expect(CorrectionPrompt.system(for: request).contains("la personne qui dicte est une femme"))
        request.speakerAgreement = .masculine
        #expect(CorrectionPrompt.system(for: request).contains("la personne qui dicte est un homme"))
        request.language = .english
        request.transcript = "I went to the market"
        #expect(!CorrectionPrompt.system(for: request).contains("la personne qui dicte est"))
        request.language = .french
        request.commandSelection = "Texte sélectionné"
        #expect(!CorrectionPrompt.system(for: request).contains("la personne qui dicte est"))
    }

    /// Le garde-fou de la relecture laisse passer l'accord fait par l'IA : il ne le prend pas pour un autre mot.
    @Test(arguments: [
        ("je suis contente et je suis sûre que ça va marcher demain matin", "Je suis content et je suis sûr que ça va marcher demain matin."),
        ("ça m'a énervée mais je suis restée calme toute la journée", "Ça m'a énervé, mais je suis resté calme toute la journée."),
        ("j'y suis allée toute seule parce que j'étais inquiète", "J'y suis allé tout seul parce que j'étais inquiet."),
    ])
    func theGuardAcceptsTheAgreement(said: String, corrected: String) {
        var request = CorrectionRequest(transcript: said, language: .french)
        request.speakerAgreement = .masculine
        #expect(TextCleaner.faithful(corrected, transcript: said, request: request) == corrected)
    }
}
