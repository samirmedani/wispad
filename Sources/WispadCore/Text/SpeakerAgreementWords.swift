import Foundation

/// Mots qui s'accordent avec la personne qui dicte, et ceux qui y ressemblent sans s'accorder. Listes fermées, sauf les
/// participes en -é : un mot absent d'ici ne change jamais.
enum SpeakerAgreementWords {
    enum Form: Equatable {
        /// Le mot, écrit à l'autre genre.
        case changed(String)
        /// Déjà bien accordé, ou identique aux deux genres.
        case right
        case unknown
    }

    static func form(_ word: String, _ agreement: SpeakerAgreement) -> Form {
        switch agreement {
        case .asHeard:
            return .unknown
        case .feminine:
            if feminine[word] != nil { return .changed(feminine[word]!) }
            if masculine[word] != nil || epicene.contains(word) { return .right }
            if word.hasSuffix("é"), !nounsInE.contains(word) { return .changed(word + "e") }
            if word.hasSuffix("ée"), !nounsInEe.contains(word) { return .right }
            if adjectival(word, ["nel", "uel", "iel"]) { return .changed(word + "le") }
            return adjectival(word, ["nelle", "uelle", "ielle"]) ? .right : .unknown
        case .masculine:
            if masculine[word] != nil { return .changed(masculine[word]!) }
            if feminine[word] != nil || epicene.contains(word) { return .right }
            if word.hasSuffix("ée"), !nounsInEe.contains(word) { return .changed(String(word.dropLast())) }
            if word.hasSuffix("é"), !nounsInE.contains(word) { return .right }
            if adjectival(word, ["nelle", "uelle", "ielle"]) { return .changed(String(word.dropLast(2))) }
            return adjectival(word, ["nel", "uel", "iel"]) ? .right : .unknown
        }
    }

    private static func adjectival(_ word: String, _ endings: [String]) -> Bool {
        endings.contains(where: word.hasSuffix) && !nounsInEl.contains(word)
    }

    // MARK: - Paires

    /// Masculin → féminin.
    static let feminine: [String: String] = {
        var pairs: [String: String] = [:]
        for word in words(plusE) { pairs[word] = word + "e" }
        // « bon » → « bonne », « ancien » → « ancienne ».
        for word in words(doubled) { pairs[word] = word + String(word.last!) + "e" }
        // « premier » → « première », « inquiet » → « inquiète ».
        for word in words(graveE) { pairs[word] = String(word.dropLast(2)) + "è" + String(word.last!) + "e" }
        for word in words(xToSe) + words(rToSe) { pairs[word] = String(word.dropLast()) + "se" }
        for word in words(fToVe) { pairs[word] = String(word.dropLast()) + "ve" }
        for word in words(teurToTrice) { pairs[word] = String(word.dropLast(3)) + "rice" }
        let irregularWords = words(irregular)
        for index in stride(from: 0, to: irregularWords.count, by: 2) { pairs[irregularWords[index]] = irregularWords[index + 1] }
        return pairs
    }()

    /// Féminin → masculin.
    static let masculine: [String: String] = Dictionary(feminine.map { ($1, $0) }, uniquingKeysWith: { first, _ in first })

    private static func words(_ list: String) -> [String] { list.split(whereSeparator: \.isWhitespace).map(String.init) }

    private static let plusE = """
        parti sorti reparti ressorti fini ravi réussi endormi rendormi guéri épanoui réjoui abruti aigri ahuri assoupi enrichi investi \
        servi trahi choisi saisi nourri grandi vieilli étourdi engourdi établi accueilli senti ressenti menti dormi bouilli averti converti \
        amorti blotti bâti puni banni muni démuni réuni fourni rajeuni ébloui évanoui enfoui affaibli rétabli ramolli démoli poli impoli \
        joli agrandi refroidi anéanti ralenti assorti dégourdi suivi poursuivi envahi repenti aguerri maigri rougi transi \
        perdu venu revenu parvenu devenu redevenu intervenu déçu convaincu vaincu battu abattu tenu retenu connu reconnu méconnu détendu \
        tendu attendu entendu vendu rendu perçu aperçu foutu têtu élu réélu confondu morfondu fondu pendu suspendu descendu redescendu \
        défendu répandu étendu vu revu reçu conçu cru repu corrompu interrompu rompu résolu disparu réapparu apparu secouru accouru exclu \
        inclus reclus confus nu poilu barbu mordu tordu éperdu assidu dépourvu prévenu soutenu maintenu détenu promu ému \
        bienvenu combattu vécu \
        seul sûr mûr content mécontent prêt surpris pris repris compris assis mis remis promis admis soumis épris conquis mort fort \
        grand petit lent présent absent patient impatient conscient inconscient compétent incompétent intelligent prudent imprudent \
        indifférent différent méfiant confiant dépendant indépendant exigeant souffrant partant fainéant méchant tolérant intolérant \
        indulgent bavard débutant étudiant assistant gagnant perdant couvert découvert offert distrait satisfait insatisfait parfait \
        imparfait certain incertain sain humain français anglais japonais chinois bourgeois marocain américain africain mexicain cubain \
        maladroit adroit idiot saoul soûl laid blond brun rond lourd sourd gourmand allemand inscrit séduit réduit conduit détruit \
        instruit cuit atteint contraint restreint éteint mauvais innocent brillant charmant reconnaissant résistant insouciant hésitant \
        croyant pratiquant militant commerçant enseignant dirigeant gérant habitant client président avocat adjoint candidat lauréat \
        salarié marié nuancé intéressant fatigant épatant étonnant important chiant collant vivant \
        voisin cousin orphelin serein plein clair meilleur
        """

    private static let doubled = """
        bon mignon con breton gros gras las épais gentil nul pareil muet coquet sot ancien algérien tunisien italien parisien canadien \
        chrétien musicien technicien pharmacien informaticien électricien mécanicien chirurgien européen coréen brésilien égyptien \
        ukrainien végétarien végétalien lycéen collégien gardien champion patron
        """

    private static let graveE = """
        premier dernier étranger léger fier cher entier régulier irrégulier familier particulier singulier infirmier ouvrier gaucher \
        droitier écolier héritier prisonnier policier cuisinier banquier conseiller romancier boulanger caissier hospitalier \
        inquiet discret indiscret complet incomplet secret
        """

    private static let xToSe = """
        heureux malheureux sérieux curieux nerveux anxieux amoureux paresseux peureux courageux chanceux malchanceux soucieux silencieux \
        ambitieux jaloux fiévreux frileux gracieux furieux précieux dangereux honteux orgueilleux généreux affectueux respectueux \
        irrespectueux joyeux minutieux studieux superstitieux consciencieux religieux boiteux envieux capricieux contagieux bienheureux \
        rancuneux scrupuleux talentueux impétueux audacieux chaleureux malicieux mystérieux
        """

    private static let rToSe = """
        menteur joueur travailleur rêveur bosseur râleur vendeur coiffeur serveur danseur chanteur dormeur moqueur voyageur développeur \
        programmeur glandeur codeur coureur nageur maquilleur footballeur livreur masseur entraîneur chercheur skieur gameur streameur
        """

    private static let fToVe = """
        actif inactif hyperactif attentif inattentif sportif créatif négatif positif pensif impulsif naïf vif passif agressif compétitif \
        réactif productif improductif émotif maladif intuitif admiratif dépressif possessif juif veuf communicatif expressif captif
        """

    private static let teurToTrice = """
        directeur acteur créateur rédacteur traducteur animateur éducateur formateur administrateur conducteur utilisateur fondateur \
        cofondateur collaborateur lecteur observateur organisateur dessinateur instituteur spectateur amateur producteur réalisateur \
        présentateur inspecteur consommateur procrastinateur coordinateur modérateur narrateur
        """

    private static let irregular = """
        fou folle mou molle beau belle nouveau nouvelle vieux vieille roux rousse doux douce faux fausse franc franche blanc blanche \
        frais fraîche grec grecque turc turque favori favorite malin maligne tel telle réel réelle mortel mortelle naturel naturelle \
        surnaturel surnaturelle copain copine époux épouse auteur autrice professeur professeure ingénieur ingénieure chef cheffe
        """

    /// Formes que seul le masculin corrige : au féminin, ces participes restent souvent invariables (« je me suis fait avoir »).
    static let onlyMasculine = ["faite": "fait", "dite": "dit", "permise": "permis", "plue": "plu", "sure": "sûr", "chaude": "chaud", "froide": "froid"]

    /// Identiques aux deux genres : ils n'arrêtent pas une suite (« je suis malade et fatiguée »).
    static let epicene = Set(words("""
        triste malade tranquille calme libre jeune capable incapable responsable coupable stable instable honnête malhonnête sincère timide \
        stupide bête sympa zen cool pauvre riche propre sale sage fidèle faible fragile solide souple solitaire célibataire autonome \
        disponible indisponible joignable injoignable débile dingue minable sensible insensible adorable aimable raisonnable utile inutile \
        habile rapide efficace optimiste pessimiste réaliste perfectionniste égoïste altruiste nostalgique allergique colérique énergique \
        sceptique perplexe unique ridicule humble modeste digne indigne apte inapte ivre sobre mince maigre énorme fan pro accro dispo belge suisse russe
        """))

    // MARK: - Faux amis

    private static let nounsInE = Set(words("été café thé clé côté marché blé pré bébé comité député curé abbé degré qualité santé moitié"))

    private static let nounsInEe = Set(words("""
        idée année lycée musée trophée fée poupée journée soirée matinée pensée armée épée fusée vallée cheminée bouchée gorgée poignée \
        marée traversée randonnée assemblée destinée dictée purée fumée rosée buée gelée mosquée apogée orchidée araignée durée
        """))

    private static let nounsInEl = Set(words("ruelle prunelle sentinelle cannelle tunnel ciel fiel miel duel pluriel matériel logiciel quelle"))

    /// Participes et adjectifs qui sont aussi des noms, des mots de liaison ou des formules : laissés tels quels loin du verbe
    /// (« je suis parti, arrivée prévue à 18 h », « je suis content, chère Anna »).
    static let alsoNouns = Set(words("""
        arrivée entrée montée sortie partie allée venue vue tenue rentrée tournée portée donnée mise prise surprise reprise remise \
        suivie vie conduite chère cher telle tel nulle nul vieille belle bonne certaine petite grande nouvelle première dernière \
        bon beau petit grand vieux nouveau premier dernier certain suivi parti vu revenue revenu reçu tendue étendue employé employée plein pleine clair claire meilleur meilleure chef
        """))

    /// Adjectifs qui se posent souvent devant un nom : « je suis première année » ne parle pas de « première ».
    static let beforeNoun = Set(words("""
        bon bonne petit petite grand grande gros grosse vieux vieille beau belle nouveau nouvelle mauvais mauvaise premier première \
        dernier dernière joli jolie fort forte ancien ancienne meilleur meilleure plein pleine
        """))

    // MARK: - Verbes

    /// Participes suivis d'un mot qui parle encore de la personne : « je suis restée seule », « je suis rentrée fatiguée ».
    static let linking = Set(words("""
        resté devenu redevenu senti retrouvé tombé rentré revenu arrivé parti reparti sorti venu allé né mort trouvé laissé rendu ressorti
        """).flatMap { [$0, feminine[$0] ?? $0 + "e"] })

    /// Verbes pronominaux dont le participe reste au masculin, même pour une femme (« je me suis demandé »).
    static let invariableReflexive = Set(words("""
        demandé parlé répété acheté offert donné procuré imaginé figuré juré promis accordé réservé succédé ressemblé
        """))

    /// Verbes dont « m' » est toujours l'objet direct : « ça m'a énervée », « ils m'ont prévenue ».
    static let direct = Set(words("""
        énervé agacé fatigué épuisé saoulé soûlé gavé stressé angoissé inquiété rassuré motivé démotivé découragé encouragé choqué touché \
        blessé vexé marqué bouleversé ému surpris déçu convaincu persuadé séduit conquis appelé rappelé contacté recontacté prévenu averti \
        informé alerté invité convoqué embauché recruté viré licencié renvoyé engagé promu nommé élu choisi sélectionné retenu recalé aidé \
        soutenu accompagné suivi guidé conseillé dépanné sauvé soigné guéri opéré hospitalisé amené emmené ramené raccompagné déposé \
        accueilli reçu hébergé logé abandonné quitté trompé largué trahi menacé agressé insulté frappé giflé mordu renversé bousculé \
        arrêté contrôlé jugé condamné accusé critiqué félicité remercié salué embrassé réveillé dérangé interrompu bloqué débloqué ignoré \
        oublié reconnu aperçu croisé rencontré rattrapé dépassé attendu entendu écouté compris regardé observé filmé suspendu banni \
        inscrit mentionné interrogé questionné formé élevé éduqué adopté attiré intéressé passionné captivé amusé ennuyé dégoûté \
        traumatisé perturbé déstabilisé déconcentré distrait occupé débordé submergé envahi habitué forcé obligé contraint poussé \
        incité empêché libéré vu cru ébloui impressionné étonné épaté gêné
        """))

    // MARK: - Petits mots

    static let adverbs = Set(words("""
        pas plus moins jamais très trop si tellement déjà bien mal encore toujours aussi assez super hyper ultra archi presque juste enfin \
        peut-être même moi-même vite tôt tard souvent parfois surtout plutôt donc alors ni ou là ici hier demain tant autant limite beaucoup longtemps debout exprès
        """))
    static let phrases: [[String]] = [
        ["un", "peu"], ["tout", "à", "fait"], ["quand", "même"], ["du", "coup"], ["en", "fait"], ["pour", "l'", "instant"],
        ["à", "la", "fois"], ["en", "plus"], ["de", "plus", "en", "plus"], ["pas", "mal"], ["d'", "ailleurs"], ["du", "tout"],
        ["aujourd'", "hui"], ["ce", "soir"], ["ce", "matin"], ["tout", "de", "même"], ["en", "ce", "moment"],
        ["tout", "le", "temps"], ["tous", "les", "jours"], ["depuis", "hier"], ["comme", "d'", "habitude"], ["en", "général"], ["en", "vrai"],
        ["un", "petit", "peu"], ["à", "peu", "près"], ["à", "moitié"], ["sans", "doute"], ["pour", "le", "moment"], ["en", "train", "de"],
        ["en", "train", "d'"], ["le", "plus", "souvent"], ["hier", "soir"], ["hier", "matin"],
    ]
    static let coordinators: Set<String> = ["et", "ou", "mais", "ni", "puis", "voire"]
    static let determiners = Set(words("""
        le la les l' un une des du mon ma mes ton ta tes son sa ses notre nos votre vos leur leurs ce cet cette ces deux trois quatre \
        plusieurs quelques ça tout
        """))
    /// Après un déterminant, une date et non un objet : « il m'a appelée ce matin ».
    static let times = days.union(words("nuit semaine mois année an jour week-end veille lendemain fois heures jours minutes semaines"))
    /// Une date posée sans déterminant : « absente lundi ».
    static let days = Set(words("lundi mardi mercredi jeudi vendredi samedi dimanche matin midi soir après-midi"))
    /// Petits mots qui peuvent suivre un adjectif qui parle de la personne : après « grande », tout autre mot est son nom.
    static let followers = Set(words("""
        et ou mais ni puis de d' du des à au aux en y pour par sur sous dans avec sans que qu' qui quand si comme car donc alors ce cette \
        le la les l' un une chez depuis pendant avant après contre entre vers ici là hier demain aujourd' maintenant aussi déjà encore \
        pourtant parce lors selon malgré dès jusqu' où
        """))
}
