import Foundation

/// Le « ne » que l'oral avale : « je sais pas » → « je ne sais pas ». La négation a été dite (« pas », « jamais », « rien »…) ;
/// seule sa moitié muette s'ajoute, jamais une négation. « Plus » reste ambigu (« j'en veux plus ») et ne compte pas ; « que »
/// ne compte qu'après « avoir » ou « il reste » (« j'ai que dix minutes »).
/// Tons Naturel et Soigné ; le ton Détendu garde l'oral.
enum WrittenNegation {
    static func complete(_ text: String) -> String {
        guard text.range(of: trigger, options: [.regularExpression, .caseInsensitive]) != nil else { return text }
        return WrittenGrammar.transformingUnprotected(text) { fragment in
            rules.reduce(fragment) { text, rule in rule.apply(text) }
        }
    }

    /// « t'as » → « tu as », « gonna » → « going to » : le ton Soigné développe les contractions familières.
    static func expandFamiliar(_ text: String, english: Bool) -> String {
        WrittenGrammar.transformingUnprotected(text) { fragment in
            guard english else {
                return familiarYou.stringByReplacingMatches(in: fragment, range: NSRange(fragment.startIndex..., in: fragment), withTemplate: "$1u $2")
            }
            return familiarEnglish.reduce(fragment) { text, form in
                form.pattern.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: form.written)
            }
        }
    }

    private static let trigger = #"\b(?:pas|jamais|rien|personne|aucune?|guère|ni|qu(?:e|['’]))\b"#

    // MARK: Motifs

    private static let start = #"(?<![\p{L}\p{N}\-])"#
    private static let gap = #"[ \u00A0]+"#
    /// Compléments placés avant le verbe : « me le », « m'en », « y ».
    private static let clitics = #"(?:(?:me|te|se|nous|vous|le|la|les|lui|leur|y|en)[ \u00A0]+|[mtsl]['’](?:(?:en|y)[ \u00A0]+)?)*"#
    private static let adverbs = #"(?:[ \u00A0]+(?:même|vraiment|toujours|encore|presque|quasiment|pratiquement|absolument|strictement|clairement|franchement|sûrement|forcément|certainement|malheureusement|surtout|donc|aussi|déjà|peut-être|quand même|du tout|trop))*"#
    private static let pair = "(?:" + adverbs + gap + #"(?:(?:pas(?!"# + gap + "(?:mal|à" + gap + #"pas)(?![\p{L}]))|jamais|rien|personne|guère)(?![\p{L}\p{N}'’\-])|aucune?(?![\p{L}])|ni"# + gap
        + #")|[ \u00A0]+à[ \u00A0]+(?:rien|personne)(?![\p{L}\p{N}]))"#
    /// « j'ai vu personne », « on a reçu aucun mail » : le participe passe avant la négation.
    private static let farPair = #"[ \u00A0]+[\p{L}]+(?:é|i|u|is|it|rt)(?:e|s|es)?[ \u00A0]+(?:personne|aucune?)(?![\p{L}])"#
    /// « que dix minutes », « que des miettes », « que ça » : ce qui reste, pas une phrase (« j'ai que tu ne viens pas » n'existe pas).
    private static let only = gap + "(?:qu['’](?:une?|elles?|eux)(?![\\p{L}'’])|que" + gap + #"(?:[0-9]|(?:des?|du|une?|ça|cela|moi|toi|lui|elles?|eux|deux|trois|quatre|cinq|six|sept|huit|neuf|dix|quinze|vingt|trente|quarante|cinquante|soixante|cent|mille)(?![\p{L}'’])))"#
    private static let auxiliaries = "ai|as|a|avons|avez|ont|avais|avait|avions|aviez|avaient|aurai|auras|aura|aurez|auront|aurais|aurait|suis|es|est|sommes|êtes|sont|étais|était|étaient"

    /// Verbes qu'on ne confond pas avec un nom, derrière un sujet qui en est un (« le serveur répond pas »).
    private static let plainVerbs = """
        est|sont|était|étaient|sera|seront|serait|seraient|a|ont|avait|avaient|aura|auront|aurait|auraient|va|vont|allait|ira|peut|peuvent|pouvait|pourra|pourront|pourrait|veut|\
        veulent|voulait|voudra|doit|doivent|devait|devra|devrait|fait|font|faisait|fera|sait|savent|savait|vient|viennent|tient|suffit|existe|existent|fonctionne|fonctionnent|\
        fonctionnait|répond|répondent|répondait|marchent|marchait|passent|correspond|correspondent|dépend|dépendent|comprend|comprennent|prend|prennent|permet|permettent|met|mettent|\
        viendra|viendront|fera|feront|dira|diront|verra|verront|restera|resteront|passera|passeront|marchera|marcheront|répondra|répondront|arrivera|arriveront|changera|\
        changeront|servira|suffira|tiendra|saura|sauront|dit|disent|voit|voient|veille|apparaît|apparaissent|affiche|affichent|démarre|démarrent|réagit|arrive|arrivent|bougent|changent|servent|sert|plaît|aime|aiment
        """
    private static let orders = """
        oublie|oubliez|hésite|hésitez|touche|touchez|bouge|bougez|fais|faites|dis|dites|va|allez|attends|attendez|regarde|regardez|change|changez|lâche|lâchez|écoute|écoutez|mets|mettez|\
        prends|prenez|parle|parlez|réponds|répondez|envoie|envoyez|supprime|supprimez|ajoute|ajoutez|modifie|modifiez|utilise|utilisez|laisse|laissez|perds|perdez|cherche|cherchez|sois|soyez|\
        aie|ayez|force|forcez|panique|paniquez|stresse|stressez|abandonne|abandonnez|rate|ratez|tarde|tardez|traîne|traînez|viens|venez|pars|partez|ferme|fermez|ouvre|ouvrez|lance|lancez|\
        relance|relancez|publie|publiez|garde|gardez|écris|écrivez|crée|créez|appelle|appelez|rappelle|rappelez|achète|achetez|paie|payez|signe|signez|jette|jetez|mélange|mélangez
        """
    /// Ce qui n'est pas un verbe juste après un sujet : négation déjà écrite, adverbe, mot-outil.
    private static let notVerbs = #"(?!(?:ne|pas|plus|jamais|rien|personne|aucune?|aussi|non|même|toujours|encore|vraiment|et|ou|mais|qui|que|si|de|du|des|à|au|aux|en|dans|sur|avec|pour|par|sans|demain|hier|ici|là|maintenant|aujourd|bien|mieux|très|trop|donc|alors|enfin|bref|lundi|mardi|mercredi|jeudi|vendredi|samedi|dimanche|matin|soir|midi)(?![\p{L}]))"#

    // MARK: Règles

    private struct Rule: Sendable {
        let pattern: NSRegularExpression
        /// Groupe 1 : ce qui précède la place du « ne » ; groupe 2 : ce qui le suit.
        let head: @Sendable (String) -> String

        init(_ pattern: String, head: @escaping @Sendable (String) -> String = { $0 }) {
            self.pattern = try! NSRegularExpression(pattern: pattern, options: .caseInsensitive)
            self.head = head
        }

        func apply(_ text: String) -> String {
            let source = text as NSString
            let result = NSMutableString(string: text)
            for match in pattern.matches(in: text, range: NSRange(location: 0, length: source.length)).reversed() {
                let head = source.substring(with: match.range(at: 1)), rest = source.substring(with: match.range(at: 2))
                let opens = head.isEmpty && rest.first?.isUppercase == true
                let lowered = opens ? rest.prefix(1).lowercased() + rest.dropFirst() : rest
                let particle = WrittenNegation.elides(before: lowered) ? "n'" : "ne "
                result.replaceCharacters(in: NSUnionRange(match.range(at: 1), match.range(at: 2)),
                                         with: self.head(head) + (opens ? particle.capitalizedStart : particle) + lowered)
            }
            return result as String
        }
    }

    /// Aucun sujet ni « ne » juste avant : « tu t'en souviens », « ne nous avez ».
    private static let noSubject = #"(?<!(?<![\p{L}])(?:je|tu|il|on|ne|ça|qui)[ \u00A0])(?<!(?:elle|nous|vous|ils)[ \u00A0])"#
    private static let clauseStart = #"(?<=^|[.?!…,;:\n])([ \u00A0]*(?:(?:et|mais|donc|alors|surtout|bon)[ \u00A0]+)*)"#
    private static let rules: [Rule] = [
        // « oublie pas », « t'inquiète pas », « vous inquiétez pas ».
        Rule(clauseStart + "((?:" + orders + "|t['’]inquiètes?|t['’]en" + gap + "fais|vous" + gap + "inquiétez|vous" + gap + "en" + gap + "faites)" + pair + ")"),
        // « j'ai pas », « j'y vais pas ».
        Rule(start + "(j['’])((?:(?:en|y)" + gap + #")?[\p{L}]+(?:"# + pair + "|" + farPair + "))") { $0.first == "J" ? "Je " : "je " },
        // « t'as pas » ; « t'inquiète pas » est un ordre.
        Rule(start + noSubject + "(t['’])((?:(?:en|y)" + gap + #")?(?!en"# + gap + "fais)(?:as|es|[\\p{L}]+[sx])(?:" + pair + "|" + farPair + "))") {
            $0.first == "T" ? "Tu " : "tu "
        },
        // « c'est pas ».
        Rule(start + noSubject + "(c['’])((?:est|était|étaient|en" + gap + "est)(?:" + pair + "))") { $0.first == "C" ? "Ce " : "ce " },
        Rule(start + "(ce" + gap + ")((?:sera|seront|serait|seraient|sont|fut|doit|peut|va)" + pair + ")"),
        // « je sais pas », « on s'est pas vus », « ça sert à rien », « ceux qui ont pas ».
        Rule(start + "((?:je|tu|ils?|on|qui)" + gap + ")(" + clitics + notVerbs + #"[\p{Ll}]+"# + pair + ")"),
        Rule(start + "(?<!(?:avec|pour|chez|sans|entre|contre|comme)[ \\u00A0])(?<!(?:de|par|sur)[ \\u00A0])((?:elles?|ça|cela)" + gap + ")(" + clitics + notVerbs + #"[\p{Ll}]+"# + pair + ")"),
        Rule(start + "((?:je|tu|ils?|elles?|on|qui)" + gap + ")(" + clitics + "(?:" + auxiliaries + ")" + farPair + ")"),
        Rule(start + noSubject + "(nous" + gap + ")(" + clitics + #"(?:[\p{Ll}]+ons|sommes)(?:"# + pair + "|" + farPair + "))"),
        Rule(start + noSubject + "(vous" + gap + ")(" + clitics + #"(?:[\p{Ll}]+ez|êtes|faites|dites)(?:"# + pair + "|" + farPair + "))"),
        // « j'ai que dix minutes », « il y a que toi », « il reste que des miettes ».
        Rule(start + "(j['’])((?:en" + gap + ")?(?:ai|avais|aurai)" + only + ")") { $0.first == "J" ? "Je " : "je " },
        Rule(start + noSubject + "(t['’])((?:en" + gap + ")?(?:as|avais|auras)" + only + ")") { $0.first == "T" ? "Tu " : "tu " },
        Rule(start + "((?:tu|ils?|elles?|on|nous|vous)" + gap + ")((?:y" + gap + ")?(?:en" + gap + ")?(?:as?|avons|avez|ont|avais|avait|avaient|aura|auront|(?:(?:me|te|lui|nous|vous|leur)" + gap + ")?rest(?:e|ait|era))" + only + ")"),
        // « le serveur répond pas », « personne est venu ».
        Rule(#"(?<![\p{L}\p{N}'’\-])((?!(?:ne|n|y|en|que|un|une|le|la|les|ce|cet|cette|des|du|au|aux|mon|ma|ton|ta|son|sa|me|te|se|lui|leur|je|tu|ils?|elles?|on|nous|vous|si|ou|où|quand|comme|pas|plus|de|à|"# + auxiliaries + #"|été|avoir|être)"#
             + gap + #")[\p{L}\p{N}]+"# + gap + ")((?:[mts]['’]|(?:me|te|se|nous|vous|lui|leur|en|y)" + gap + ")?(?:" + plainVerbs + ")(?:" + pair + "))"),
        Rule(#"(?<=^|[.?!…,;:\n])([ \u00A0]*(?:(?:et|mais|que|car)[ \u00A0]+)?(?:personne|rien)[ \u00A0]+)((?:(?:me|te|se|nous|vous|lui|leur|en|y)[ \u00A0]+|[mts]['’])?(?:"# + plainVerbs + #")(?![\p{L}'’\-]))"#),
        // « pour pas oublier », « de rien dire ».
        Rule(start + "((?:de|pour)" + gap + ")((?:pas|jamais|rien)" + gap + clitics + #"(?!(?:cher|hier|fier|léger|premier|dernier|entier|régulier|particulier|noir|soir)(?![\p{L}]))[\p{Ll}]{2,}(?:er|ir|re)(?![\p{L}]))"#),
    ]

    private static let familiarYou = try! NSRegularExpression(
        pattern: start + noSubject + #"([Tt])['’](as|es|avais|étais|auras|aurais|seras|serais|en"# + gap + #"as)(?![\p{L}\p{N}'’\-])"#)
    private static let familiarEnglish: [(pattern: NSRegularExpression, written: String)] = [
        ("gonna", "going to"), ("wanna", "want to"), ("kinda", "kind of"), ("sorta", "sort of"), ("dunno", "don't know"), ("lemme", "let me"), ("gimme", "give me"),
    ].map { (try! NSRegularExpression(pattern: #"\b"# + $0.0 + #"\b"#), $0.1) }

    /// « ne » s'élide devant une voyelle et un h muet : « n'habite », mais « ne hurle ».
    private static func elides(before word: String) -> Bool {
        let folded = CorrectionLearner.key(String(word.prefix { $0.isLetter || $0 == "'" || $0 == "’" }))
        guard let first = folded.first else { return false }
        if first == "h" { return !aspirated.contains { folded.hasPrefix($0) } }
        return "aeiouyœæ".contains(first) && !folded.hasPrefix("oui")
    }
    private static let aspirated = ["hai", "hal", "han", "har", "hau", "heurt", "hiss", "hoch", "hurl", "hach", "huss"]
}
