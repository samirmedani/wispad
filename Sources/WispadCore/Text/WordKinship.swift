import Foundation

/// Parenté de deux mots : formes d'un même verbe ou d'un même nom, personne, mots qui se contredisent. Une correction accorde
/// et conjugue ; elle ne change ni la personne ni le sens.
enum WordKinship {
    /// Accord ou conjugaison : « envoyer » et « envoyé », « nouveau » et « nouvelle », « peut » et « peuvent ».
    static func sameFamily(_ a: String, _ b: String) -> Bool {
        if a == b { return true }
        if let family = irregular[a], irregular[b]?.isDisjoint(with: family) == false { return true }
        let prefix = a.commonPrefix(with: b)
        guard prefix.count >= 3, let last = prefix.last else { return false }
        func inflects(_ word: String) -> Bool {
            var ending = word.dropFirst(prefix.count)
            // Consonne doublée : « appel(l)e », « stop(p)ed ».
            if ending.first == last { ending = ending.dropFirst() }
            return endings.contains(String(ending))
        }
        return inflects(a) && inflects(b)
    }

    /// Personne grammaticale d'un pronom ou d'un possessif, en français puis en anglais ; nil pour les autres mots.
    static func person(_ word: String) -> Int? { persons[word] }

    /// « avec » et « sans », « possible » et « impossible » : l'un ne corrige pas l'autre.
    static func opposed(_ a: String, _ b: String) -> Bool {
        if opposites[a] == b || opposites[b] == a { return true }
        let (short, long) = a.count < b.count ? (a, b) : (b, a)
        guard short.count >= 4, long.hasSuffix(short) else { return false }
        return ["in", "im", "ir", "il", "un", "de", "des", "mal", "non", "dis"].contains(String(long.dropLast(short.count)))
    }

    private static let endings: Set<String> = Set("""
        s x e es ee ees nt ent r er ez re t te ts tes d de i ie ies ir is it u ue us ues ai as a ais ait aient ant ante ants antes \
        ons ions iez rai ras ra rons rez ront rais rait raient ssent ssez ssons ssait ssant sse \
        l le les ll lle lles il ux aux ne nne nnes se ses f fs ve ves c que ques che ches he hes ce ces au ment ement ed ing y ied ly n ns en
        """.split(separator: " ").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }).union([""])

    private static let irregular: [String: Set<Int>] = {
        let families = """
            va vais vas vont allons allez aller alle allee ira iras irai irons irez iront irait irais aille ailles aillent allait allais allaient
            est es suis sommes etes sont etre ete etait etais etaient etions sera serai seras serons serez seront serait serais seraient soit sois soient soyez
            a ai as avons avez ont avoir eu avait avais avaient avions aura aurai auras aurons aurez auront aurait aurais auraient ait aie aies aient ayez
            fais fait faits faite faites font faisons faire fera ferai feras ferons ferez feront ferait ferais fasse fasses fassent faisait faisais
            peux peut pouvons pouvez peuvent pouvoir pourra pourrai pourras pourrons pourrez pourront pourrait pourrais pourraient pu puisse puissent pouvait pouvais
            veux veut voulons voulez veulent vouloir voudra voudrai voudrais voudrait voudraient veuille veuillez voulu voulait voulais
            dois doit devons devez doivent devoir devra devrai devras devrons devrez devront devrait devrais devraient du due devait devais
            sais sait savons savez savent savoir saura saurai saurez saurait sache sachez su savait savais
            prends prend prenons prenez prennent prendre pris prise prises prenne prennes prenait prendra prendrai prendrait
            viens vient venons venez viennent venir venu venue venus vienne viennes viendra viendrai viendrait viendront venait
            tiens tient tenons tenez tiennent tenir tenu tenue tienne tiendra tenait
            vois voit voyons voyez voient voir vu vue vus voie verra verrai verrons verrez verront verrait voyait
            dis dit disons dites disent dire dise dira dirai dirait disait disais
            mets met mettons mettez mettent mettre mis mise mises mette mettra mettrai mettait
            crois croit croyons croyez croient croire cru croyait croyais
            bois boit buvons buvez boivent boire bu
            recois recoit recevons recevez recoivent recevoir recu recue recus recevra
            faut fallait faudra faudrait fallu faille
            beau bel belle beaux belles
            vieux vieil vieille vieilles
            fou folle fous folles
            oeil yeux
            tout toute tous toutes
            is are was were be been being am
            has have had having
            do does did done doing
            go goes went gone going
            make makes made making
            take takes took taken
            get gets got gotten getting
            say says said
            buy bought
            think thought
            come came coming
            see saw seen
            give gave given giving
            find found
            tell told
            know knew known
            send sent
            leave left leaving
            write wrote written writing
            run ran running
            begin began begun
            bring brought
            keep kept
            meet met
            pay paid
            speak spoke spoken
            feel felt
            hear heard
            hold held
            lose lost
            sell sold
            understand understood
            man men
            woman women
            child children
            foot feet
            person people
            this these
            that those
            """
        var result: [String: Set<Int>] = [:]
        for (index, line) in families.split(separator: "\n").enumerated() {
            for word in line.split(separator: " ") { result[String(word), default: []].insert(index) }
        }
        return result
    }()

    private static let persons: [String: Int] = {
        var result: [String: Int] = [:]
        for (person, words) in [
            1: "je me moi mon ma mes mien mienne i my mine myself",
            2: "tu te toi ton ta tes tien tienne you your yours yourself",
            3: "il elle on lui se soi son sa ses sien sienne ils elles eux leur leurs he him his she her they them their",
            4: "nous notre nos we us our ours",
            5: "vous votre vos",
        ] {
            for word in words.split(separator: " ") { result[String(word)] = person }
        }
        return result
    }()

    private static let opposites = [
        "avec": "sans", "dans": "sans", "sur": "sous", "avant": "apres", "plus": "moins", "oui": "non", "dedans": "dehors",
        "toujours": "jamais", "tout": "rien", "with": "without", "before": "after", "more": "less", "yes": "no", "always": "never",
        "in": "out", "on": "off", "up": "down", "over": "under",
    ]
}
