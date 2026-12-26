import Foundation

/// Grammaire écrite bornée : la référence sert uniquement au garde-fou ; la finition des sujets impersonnels
/// est distincte et ne développe jamais les contractions ni le texte protégé.
enum WrittenGrammar {
    /// L'autorisation ne porte que sur la grammaire reconnue : mêmes mots dans le même ordre, à un « ne/n' »
    /// près. Aucun seuil phonétique, nombre, suppression ou diff incomplet ne peut autoriser une information.
    static func matches(reference: String, corrected: String) -> Bool {
        func keys(_ text: String) -> [String]? {
            let ns = text as NSString
            let words = comparisonPattern.matches(in: text, range: NSRange(location: 0, length: ns.length))
                .map { match in
                    let token = ns.substring(with: match.range)
                    return boundaries.contains(token) ? "" : token.folding(options: [.caseInsensitive, .diacriticInsensitive],
                                                                           locale: Locale(identifier: "fr_FR"))
                }
            var result: [String] = []
            for (index, word) in words.enumerated() {
                if word == "ne" || word == "n" {
                    let following = words.dropFirst(index + 1).prefix(8)
                    // « plus » seul reste ambigu ; pas de négation ajoutée ni de particules répétées en crédit libre.
                    guard let partner = following.firstIndex(where: negativePartners.contains),
                          !words[(index + 1)..<partner].contains(where: { $0.isEmpty || $0 == "ne" || $0 == "n" })
                    else { return nil }
                } else if !word.isEmpty { result.append(word) }
            }
            return result
        }
        guard let referenceWords = keys(reference), let correctedWords = keys(corrected) else { return false }
        return referenceWords == correctedWords
    }

    private static let comparisonPattern = try! NSRegularExpression(pattern: #"[-+−]?[0-9]+(?:[.,][0-9]+)?|[\p{L}\p{N}]+|[-+−%=/<>]|[.!?;:\n]"#)
    private static let boundaries: Set<String> = [".", "!", "?", ";", ":", "\n"]
    private static let negativePartners: Set<String> = ["pas", "jamais", "rien", "personne", "aucun", "aucune", "guere", "ni"]

    /// Référence de comparaison seulement, jamais un texte de repli ou un texte à insérer.
    static func reference(_ transcript: String) -> String {
        transformingUnprotected(transcript) { fragment in
            var result = fragment
            for rule in rules {
                result = rule.pattern.stringByReplacingMatches(in: result,
                    range: NSRange(result.startIndex..<result.endIndex, in: result), withTemplate: rule.replacement)
            }
            return result
        }
    }

    /// Élision purement orale, devant une consonne : « m'créer » → « me créer », « j'pense » → « je pense »,
    /// « d'faire » → « de faire », « qu'tu » → « que tu ». Le français écrit n'élide que devant une voyelle ou un h
    /// muet ; ces formes viennent de la transcription mot pour mot de l'oral et gênaient même en ton détendu
    /// (3 novembre 2026). « t' » reste : il peut valoir « tu » ou « te » (« t'sais », « t'dire »), et « t'as »,
    /// « t'es » sont des formes familières écrites. Jamais devant une majuscule (« N'Golo »), ni dans une citation,
    /// du code ou une adresse.
    static func expandOralElisions(_ text: String) -> String {
        transformingUnprotected(text) { fragment in
            let source = fragment as NSString
            let result = NSMutableString(string: fragment)
            for match in oralElisionPattern.matches(in: fragment, range: NSRange(location: 0, length: source.length)).reversed() {
                let letter = source.substring(with: match.range(at: 1))
                guard let full = elidedWords[letter.lowercased()] else { continue }
                let written = letter.first?.isUppercase == true ? full.prefix(1).uppercased() + full.dropFirst() : full
                result.replaceCharacters(in: match.range, with: written + " ")
            }
            return result as String
        }
    }

    private static let elidedWords = ["j": "je", "m": "me", "s": "se", "d": "de", "l": "le", "c": "ce", "n": "ne", "qu": "que"]
    private static let oralElisionPattern = try! NSRegularExpression(
        pattern: #"(?<![\p{L}\p{N}'’])([JjMmSsDdLlCcNn]|[Qq]u)['’](?=[bcdfgjklmnpqrstvwxzç])"#
    )

    /// Formes orales que la transcription écrit mot pour mot et qu'aucun ton n'écrit ainsi : « s'te plaît » →
    /// « s'il te plaît », « s'vous plaît » → « s'il vous plaît », « y'a » → « y a » (« y'avait », « y'en a » aussi).
    /// Mesuré le 3 novembre 2026 : xAI les écrit ainsi, OpenAI en français standard ; c'était l'essentiel de l'écart.
    static func expandOralSpellings(_ text: String) -> String {
        transformingUnprotected(text) { fragment in
            let range = { (s: String) in NSRange(location: 0, length: (s as NSString).length) }
            let pleased = pleasePattern.stringByReplacingMatches(in: fragment, range: range(fragment),
                                                                 withTemplate: "$1$2il $3 plaît")
            return spokenSpellings.reduce(thereIsPattern.stringByReplacingMatches(in: pleased, range: range(pleased), withTemplate: "$1 $2")) { text, form in
                form.pattern.stringByReplacingMatches(in: text, range: range(text), withTemplate: form.written)
            }
        }
    }

    /// « s'cuse » → « excuse », « c'te » → « cette » : l'élision seule écrirait « se cuse », « ce te ».
    private static let spokenSpellings: [(pattern: NSRegularExpression, written: String)] = [
        ("s['’]cus(e|ez)(-moi)?", "excus$1$2"), ("S['’]cus(e|ez)(-moi)?", "Excus$1$2"), ("m['’]sieur", "monsieur"), ("M['’]sieur", "Monsieur"),
        ("d['’]j[àa]", "déjà"), ("D['’]j[àa]", "Déjà"), ("c['’]te", "cette"), ("C['’]te", "Cette"),
        ("([Kk]if) kif", "$1-kif"), ("([Gg]agnant) gagnant", "$1-gagnant"), ("([Dd]onnant) donnant", "$1-donnant"),
    ].map { (try! NSRegularExpression(pattern: #"(?<![\p{L}\p{N}'’\-])"# + $0.0 + #"(?![\p{L}\p{N}'’\-])"#), $0.1) }

    private static let pleasePattern = try! NSRegularExpression(
        pattern: #"(?<![\p{L}\p{N}])([Ss])(['’])(te|vous) pla[iî]t(?![\p{L}\p{N}])"#
    )
    private static let thereIsPattern = try! NSRegularExpression(
        pattern: #"(?<![\p{L}\p{N}'’])([Yy])['’](a|avait|aura|aurait|en)(?![\p{L}\p{N}'’])"#
    )

    /// Mot ou paire de mots dits deux fois de suite (bégaiement, faux départ) : « tu tu peux » → « tu peux »,
    /// « la même la même » → « la même ». Séparés par une virgule, seul un petit mot grammatical hésitant est retiré
    /// (« c'est, c'est une offre », « Il, il coûterait », « en, en local ») : une paire répétée après une virgule est
    /// souvent voulue (« si c'est demain, c'est demain », « je veux, je veux pas »). La première occurrence reste,
    /// casse comprise. Les répétitions voulues restent : verbes pronominaux (« nous nous voyons »), insistance (« non
    /// non », « très très », « vas-y, vas-y », « du tout, du tout »), mise en relief (« ça, ça sent », « elle, elle »),
    /// « c'est qui qui », « faire faire », nombres, nom propre doublé (« Bora Bora »), citations et code. Vérifié sur
    /// 4 116 dictées réelles le 3 novembre 2026.
    static func removeRepeatedWords(_ text: String) -> String {
        transformingUnprotected(text) { fragment in
            var current = fragment
            for pattern in [repeatedPairPattern, repeatedWordPattern] {
                for _ in 0..<4 {
                    let source = current as NSString
                    let result = NSMutableString(string: current)
                    var changed = false
                    for match in pattern.matches(in: current, range: NSRange(location: 0, length: source.length)).reversed() {
                        let first = source.substring(with: match.range(at: 1))
                        let whole = source.substring(with: match.range) as NSString
                        let second = whole.substring(from: whole.length - (first as NSString).length)
                        let words = first.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
                        // « un point un point un » : une adresse IP ou une version.
                        if words.first == "point", words.count == 2, ["un", "one"].contains(words[1]) { continue }
                        if first.contains(where: \.isNumber) || words.contains(where: { intendedRepeats.contains($0) || isSpokenNumber($0) }) { continue }
                        if isIntended(words, hasComma: whole.range(of: ",").location != NSNotFound, before: source.substring(to: match.range.location), after: source.substring(from: NSMaxRange(match.range))) { continue }
                        if whole.range(of: ",").location != NSNotFound {
                            guard pattern === repeatedWordPattern,
                                  let word = words.first, hesitantWords.contains(word.replacingOccurrences(of: "’", with: "'"))
                            else { continue }
                            // « Tout ce que j'ai, j'ai peur de le perdre », « Dis-moi où t'es, t'es en retard ».
                            let before = source.substring(to: match.range.location).lowercased()
                            if [" que ", " où ", " quand ", " comme ", " si "].contains(where: before.hasSuffix), word.count > 2, word.contains(where: { "'’".contains($0) }) { continue }
                        }
                        // Nom propre doublé (« Bora Bora ») : les deux avec une majuscule.
                        if first.first?.isUppercase == true, second.first?.isUppercase == true { continue }
                        result.replaceCharacters(in: match.range, with: first)
                        changed = true
                    }
                    current = result as String
                    if !changed { break }
                }
            }
            return current
        }
    }

    /// Un mot redit parce que la phrase le demande : « ce qui est fait est fait », « le problème qu'on a a déjà été signalé », « ça en
    /// en parlant », « de temps en temps en ville », « baisse d'un ton, ton père dort », « mets-en un, un seul suffit », « pas cher cher ».
    private static func isIntended(_ words: [String], hasComma: Bool, before: String, after: String) -> Bool {
        let clause = before.suffix(60).lowercased().split { ".?!…;:,\n".contains($0) }.last.map(String.init) ?? ""
        let said = clause.split { $0.isWhitespace }.map(String.init), previous = before.last.map { ",.;:?!…\n".contains($0) } == true ? "" : said.last ?? ""
        let next = after.prefix(40).lowercased().split { $0.isWhitespace || ",.;:?!…".contains($0) }.first.map(String.init) ?? ""
        guard let first = words.first else { return false }
        // « J'en ai marre marre marre », « merci merci merci » : trois fois, la personne insiste.
        if !hasComma, words.allSatisfy({ $0 == first }), !hesitantWords.contains(first.replacingOccurrences(of: "’", with: "'")), first.count > 3, words.count == 2 || next == first || previous == first { return true }
        // « Oh la la ».
        if words == ["la"], ["oh", "ho", "oula", "ouh", "ah", "tra", "ô"].contains(previous) { return true }
        // « Score final, un un » : un partout.
        if words == ["un"], !hasComma, next.isEmpty || after.first.map({ ".,;:!?…".contains($0) }) == true || ["à", "au", "et", "mais", "partout", "pour", "contre"].contains(next),
           (before.suffix(80).lowercased().split { ".?!…\n".contains($0) }.last.map(String.init) ?? "").range(of: #"\b(?:score|nul|match|mi-temps|égalité|résultat|partie|fini|gagné|perdu|menait|menaient)\b"#, options: .regularExpression) != nil { return true }
        if words.count == 2 {
            if !hasComma, repeatable.contains(words[1]), ["de", "d'un", "petit", "peu", "côte", "face", "mot", "pas", "jour", "dos", "bout", "tour", "coup"].contains(previous) || first == previous { return true }
            return first == "est" && ["qui", "c'"].contains(previous)
        }
        if !hasComma {
            if ["a", "est", "ont", "as", "sont"].contains(first), said.suffix(3).contains(where: { ["que", "qui", "où", "dont"].contains($0) || $0.hasPrefix("qu'") || $0.hasPrefix("qu’") }) { return true }
            if first == "en", next.hasSuffix("ant") { return true }
            let sentence = before.suffix(80).lowercased()
            if !hesitantWords.contains(first), ["identifiant", "mot de passe", "mots de passe", "password", "login", "s'écrit", "s'appelle"].contains(where: sentence.contains) { return true }
            return previous == "pas" && !hesitantWords.contains(first) && (next.isEmpty || after.first.map { ",.;?!…".contains($0) } == true || next == "mais")
        }
        switch first {
        case "ton", "son", "mes", "ta", "sa": return SpokenText.determiners.contains(CorrectionLearner.key(previous)) || previous.hasPrefix("d'") || previous.hasPrefix("l'")
        case "un", "une": return said.contains { ["en", "j'en", "t'en", "m'en", "n'en", "l'en", "qu'en", "s'en"].contains($0.replacingOccurrences(of: "’", with: "'")) || $0.hasSuffix("-en") }
        case "pour": return ["suis", "est", "es", "sont", "étais", "était", "vote", "voté", "voter", "sommes", "êtes"].contains(previous)
        default: return false
        }
    }
    private static let repeatable: Set<String> = ["à", "en", "sur", "après", "pour", "contre", "par"]

    /// Début de phrase repris après une virgule : « je pense que, je pense que c'est bon » → « je pense que c'est bon », « on devrait,
    /// on devrait partir » → « on devrait partir ». Le premier essai s'arrête sur un mot qui attend sa suite, et la reprise la
    /// donne. « Si c'est demain, c'est demain », « je veux, je veux pas », « quand il faut, il faut » restent.
    static func removeRestarts(_ text: String, english: Bool) -> String {
        return transformingUnprotected(text) { fragment in
            var current = fragment
            for _ in 0..<4 {
                let source = current as NSString, result = NSMutableString(string: current)
                for match in restartPattern.matches(in: current, range: NSRange(location: 0, length: source.length)).reversed() {
                    let phrase = source.substring(with: match.range(at: 1)), next = source.substring(with: match.range(at: 2)).lowercased()
                    let words = phrase.lowercased().split { $0.isWhitespace }.map(String.init)
                    // Sans virgule, « de temps en temps en ville » ne reprend rien : il faut trois mots, et la phrase d'avant finie.
                    let joint = source.substring(with: match.range).dropFirst(phrase.count).prefix { !$0.isLetter && !$0.isNumber }
                    guard joint.contains(where: { ",….".contains($0) }) || words.count > 2,
                          !phrase.contains(where: \.isNumber), !words.contains(where: isSpokenNumber),
                          isRestart(words, next: next, before: source.substring(to: match.range.location).lowercased(), english: english) else { continue }
                    result.replaceCharacters(in: NSRange(location: match.range.location, length: match.range(at: 2).location - match.range.location), with: phrase + " ")
                }
                // « un, une baguette », « le, la facture » : l'article a changé avec le mot.
                if !english {
                    for match in changedArticle.matches(in: result as String, range: NSRange(location: 0, length: result.length)).reversed() {
                        let text = result as NSString, before = text.substring(to: match.range.location)
                        let first = text.substring(with: match.range(at: 1)).lowercased(), second = text.substring(with: match.range(at: 2)).lowercased()
                        let previous = before.suffix(30).split { $0.isWhitespace }.last.map(String.init) ?? "", clause = before.suffix(60).split { ".?!…;:,\n".contains($0) }.last.map(String.init) ?? ""
                        guard first != second, Hesitations.articleFamilies.contains(where: { $0.isSuperset(of: [first, second]) }), !before.trimmingCharacters(in: .whitespaces).hasSuffix(","),
                              !SpokenText.determiners.contains(CorrectionLearner.key(previous)), clause.range(of: #"(?i)(?:^|[ '’\-])en(?![\p{L}])|\barticles?\b|\bmots?\b"#, options: .regularExpression) == nil else { continue }
                        let opens = before.isEmpty || before == "x"
                        result.replaceCharacters(in: NSRange(location: match.range.location, length: match.range(at: 2).location - match.range.location), with: "")
                        if opens { result.replaceCharacters(in: NSRange(location: match.range.location, length: 1), with: second.prefix(1).uppercased()) }
                    }
                }
                guard result as String != current else { break }
                current = result as String
            }
            return current
        }
    }

    private static let changedArticle = try! NSRegularExpression(
        pattern: #"(?<![\p{L}\p{N}'’\-])(le|la|un|une|ce|cet|cette|mon|ma|ton|ta|son|sa),[ ](le|la|les|un|une|des|ce|cet|cette|ces|mon|ma|mes|ton|ta|tes|son|sa|ses)(?=[ ][\p{L}]+(?![\p{L}]*,[ ](?:le|la|les|un|une|des)\b))"#, options: .caseInsensitive)

    private static func isRestart(_ words: [String], next: String, before: String, english: Bool) -> Bool {
        guard let last = words.last?.replacingOccurrences(of: "’", with: "'") else { return false }
        let beforeLast = words.dropLast().last ?? ""
        // « Il y en a un, il y en a un autre » : « un » y est un pronom.
        let isPronoun = ["un", "une"].contains(last) && (["en", "ai", "as", "a"].contains(beforeLast) || words.contains { $0.hasSuffix("en") && $0.count < 5 } || ["autre", "deuxième", "second", "seconde", "troisième"].contains(next))
        if (english ? englishOpen : frenchOpen).contains(last), !isPronoun { return true }
        // « Il y a, il y a un problème », « j'ai pas, j'ai pas eu le temps ».
        if !english, last == "a", beforeLast == "y", SpokenText.determiners.contains(CorrectionLearner.key(next)) || ["beaucoup", "plein", "trop", "déjà", "encore", "personne", "rien"].contains(next) { return true }
        if !english, ["pas", "plus", "jamais"].contains(last), frenchAuxiliaries.contains(beforeLast) || ["j'ai", "t'as", "n'ai", "n'a"].contains(beforeLast),
           next.range(of: #"(?:é|ée|és|ées|i|is|it|u|us|ait)$|^(?:été|eu|pu|su|vu|fait|dit|mis|pris)$"#, options: .regularExpression) != nil, !["plus", "lui", "aussi", "ici", "si"].contains(next) { return true }
        // Un verbe peut finir sa phrase : la reprise doit ouvrir la sienne, et dire la suite.
        let isOpinion = (english ? ["think", "guess", "mean"] : ["pense", "crois", "trouve", "dirais"]).contains(last) && ["que", "qu'", "qu’", "that"].contains { next.hasPrefix($0) }
        let isAuxiliary = (english ? englishAuxiliaries : frenchAuxiliaries).contains(last) && !["y", "en", "ça", "ca", "yes"].contains(beforeLast)
        guard isOpinion || isAuxiliary, !["pas", "plus", "jamais", "rien", "not", "or", "ou", "et", "and"].contains(next) else { return false }
        let previous = before.split { $0.isWhitespace }.last.map(String.init) ?? ""
        // « Ce que je veux, je veux le finir » : derrière « que », seulement si un verbe l'annonce (« je crois que »).
        let isReported = ["que", "that"].contains(previous) && before.split { $0.isWhitespace }.dropLast().last.map { reporting.contains(String($0)) } == true
        return before.count <= 1 || previous.last.map { ",.;:!?…".contains($0) } == true || clauseLinks.contains(previous) || isReported
    }

    private static let restartPattern = try! NSRegularExpression(
        pattern: #"(?<![\p{L}\p{N}'’-])((?:[\p{L}\p{N}'’-]++[ \t]++){1,6}?[\p{L}\p{N}'’-]++)[ \t]*(?:,|\.\.\.|…)?[ \t]+\1[ \t]+([\p{L}\p{N}'’-]+)"#, options: .caseInsensitive)
    private static func set(_ text: String) -> Set<String> { Set(text.split(whereSeparator: \.isWhitespace).map(String.init)) }
    /// Derrière eux, la phrase n'est jamais finie.
    private static let frenchOpen = set("""
        que le la les un une des de du à au aux ce cet cette ces mon ma mes ton ta tes son sa ses notre nos votre vos leur leurs pour par avec dans \
        sur sous sans chez vers et mais ou où si je tu il ils on qui dont très trop me te se ne
        """)
    private static let englishOpen = set("""
        that the a an to of for with at from by my your his her its our their and but or if i we you they he she very
        """)
    private static let frenchAuxiliaries = set("""
        est es suis sommes êtes sont était étais étaient sera serait ai as a ont avons avez avait avais aurait va vas vais vont allait peut peux \
        peuvent pouvait pourrait pourrais doit dois doivent devrait devrais faut fallait faudra faudrait veut veux voulait voudrait voudrais aimerait \
        aimerais j'ai t'as c'est c'était qu'on qu'il qu'elle qu'ils n'est n'a
        """)
    private static let englishAuxiliaries = set("""
        is are was were am be should could would can will must might may have has had need want going it's that's there's i'm i'll i'd i've we're we'll \
        we've you're they're he's she's don't can't
        """)
    /// « Donc on va, on va partir » : un mot de liaison ouvre encore la phrase. « Quand il faut, il faut » n'en a pas.
    private static let clauseLinks = set("""
        et mais donc alors bon ben bah oui non ok okay enfin car coup fait sinon après puis là voilà and but so because well yes no now then
        """)
    private static let reporting = set("pense crois dis dit sais trouve faut faudrait parce think say said know believe hope")

    /// Morceau d'au moins quatre mots redit aussitôt, d'un trait ou après « et » : la personne se reprend, une fois suffit.
    /// Une virgule ou un point peut marquer l'insistance, et un nombre redit compte : ils restent.
    static func removeRetakenPhrases(_ text: String) -> String {
        transformingUnprotected(text) { fragment in
            let source = fragment as NSString
            let result = NSMutableString(string: fragment)
            for match in retakenPhrasePattern.matches(in: fragment, range: NSRange(location: 0, length: source.length)).reversed() {
                let phrase = source.substring(with: match.range(at: 1))
                let words = phrase.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
                if phrase.contains(where: \.isNumber) || words.contains(where: isSpokenNumber) { continue }
                result.replaceCharacters(in: match.range, with: phrase)
            }
            return result as String
        }
    }

    /// Après « et », le morceau redit doit finir la phrase : « la cuisine et la cuisine d'été » compte deux choses.
    private static let retakenPhrasePattern = try! NSRegularExpression(
        pattern: #"(?<![\p{L}\p{N}'’-])((?:[\p{L}\p{N}'’-]++[ \t]++){3,11}[\p{L}\p{N}'’-]++)(?:[ \t]+\1(?![\p{L}\p{N}'’-])|,?[ \t]+(?:et|and)[ \t]+\1(?=[ \t\u00A0\u202F]*(?:[.,;:!?…\n]|$)))"#,
        options: [.caseInsensitive]
    )

    /// « le code est quatre quatre deux » : un nombre dit deux fois compte deux fois. « un un manteau » reste un bégaiement.
    private static func isSpokenNumber(_ word: String) -> Bool {
        let parts = word.split(separator: "-").map { CorrectionLearner.key(String($0)) }
        guard !parts.isEmpty, !["un", "une"].contains(word) else { return false }
        return parts == ["zero"] || SpokenNumbers.parse(parts, from: 0)?.next == parts.count
    }

    private static let repeatedWordPattern = try! NSRegularExpression(
        pattern: #"(?<![\p{L}\p{N}'’-])([\p{L}\p{N}'’-]+)(?:[ \t]*,[ \t]*|[ \t]+)\1(?![\p{L}\p{N}'’-])"#,
        options: [.caseInsensitive]
    )
    private static let repeatedPairPattern = try! NSRegularExpression(
        pattern: #"(?<![\p{L}\p{N}'’-])([\p{L}\p{N}'’-]+[ \t]+[\p{L}\p{N}'’-]+)(?:[ \t]*,[ \t]*|[ \t]+)\1(?![\p{L}\p{N}'’-])"#,
        options: [.caseInsensitive]
    )
    private static let intendedRepeats: Set<String> = [
        "nous", "vous", "elle", "elles", "lui", "eux", "si", "non", "oui", "ouais", "très", "trop", "bien", "bon",
        "vite", "encore", "doucement", "allez", "bye", "ciao", "ah", "ha", "oh", "eh", "hé", "hein", "ok", "okay",
        "hop", "bla", "toc", "tic", "tac", "coucou", "chut", "pareil", "petit", "nan", "ça", "là", "qui", "tout",
        "beaucoup", "moitié", "méga", "super", "hyper", "machin", "truc", "voilà", "vas-y", "cetera", "d'accord", "d’accord",
        "plus", "faire", "gagnant", "perdant", "donnant", "kif",
    ]
    /// Petits mots qu'une hésitation répète avant une virgule (« c'est, c'est », « il, il », « le, le fader »).
    private static let hesitantWords: Set<String> = [
        "je", "tu", "il", "ils", "on", "le", "la", "les", "un", "une", "des", "de", "du", "en", "à", "au", "aux",
        "dans", "pour", "par", "sur", "avec", "et", "mais", "ou", "que", "ce", "cette", "ces", "y", "ne", "se",
        "sa", "son", "ses", "mon", "ma", "mes", "ton", "ta", "tes", "leur", "leurs", "est", "a",
        "c'est", "j'ai", "t'as", "t'es", "qu'il", "qu'on", "l'a", "n'est",
    ]

    /// Finition locale d'une correction déjà retenue : seul le sujet impersonnel certain est ajouté, avec le « ne » d'une
    /// négation dite (« y a pas de souci » → « il n'y a pas de souci »).
    /// Un fragment isolé, une interrogation introduite par « que » ou un sujet déjà présent restent tels quels.
    static func completeImpersonalSubjects(_ text: String) -> String {
        transformingUnprotected(text) { fragment in
            let source = fragment as NSString
            let result = NSMutableString(string: fragment)
            let matches = impersonalPattern.matches(in: fragment, range: NSRange(location: 0, length: source.length))
            for match in matches.reversed() {
                let prefix = source.substring(with: match.range(at: 1))
                let verbRange = match.range(at: 3)
                let verb = source.substring(with: verbRange)
                let afterOffset = NSMaxRange(verbRange)
                let firstAfter = afterOffset < source.length
                    ? source.substring(with: source.rangeOfComposedCharacterSequence(at: afterOffset)).first : nil
                // Ni inversion (« faut-il »), ni préfixe d'un identifiant.
                if let first = firstAfter, !first.isWhitespace, !clauseEnds.contains(first) { continue }
                // « Quand faut y aller, faut y aller » : une expression.
                if source.substring(to: match.range(at: 1).location).suffix(40).range(of: #"(?i)\bquand faut [^.?!,]+$"#, options: .regularExpression) != nil { continue }
                let hasEn = verb.range(of: #"\by\s+en\s+"#, options: [.regularExpression, .caseInsensitive]) != nil
                // « parce que y a », « si faut » : la conjonction attend son sujet.
                let link = conjunctionPattern.firstMatch(in: prefix, range: NSRange(location: 0, length: (prefix as NSString).length))
                // « Dans ce cas Paul y a pas pensé » : quelqu'un a le verbe.
                if match.range(at: 2).location != NSNotFound, source.substring(from: afterOffset).range(of: participle, options: .regularExpression) != nil { continue }
                guard hasEn || link != nil || (firstAfter?.isWhitespace == true
                    && hasImpersonalComplement(in: fragment, source: source, from: afterOffset)) else { continue }
                let isThereIs = verb.lowercased().hasPrefix("y")
                // Les premiers mots suffisent : une longue dictée ne recopie pas toute sa suite à chaque proposition.
                let clause = source.substring(with: NSRange(location: afterOffset, length: min(300, source.length - afterOffset)))
                guard let negated = isNegated(clause: clause, needs: !isThereIs) else { continue }
                if let link {
                    // « qu'il », « s'il ».
                    let vowel = link.range(at: 1), start = match.range(at: 1).location + vowel.location
                    result.replaceCharacters(in: NSRange(location: start, length: NSMaxRange(verbRange) - start), with: "'il " + (negated ? isThereIs ? "n'" : "ne " : "") + verb.lowercased())
                    continue
                }
                let sentenceStart = prefix.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    || prefix.contains(where: { ".!?\n\r".contains($0) })
                let allCaps = verb == verb.uppercased()
                let particle = negated ? (isThereIs ? "n'" : "ne ") : ""
                let subject = (sentenceStart ? "Il " : "il ") + particle
                result.replaceCharacters(in: verbRange, with: allCaps ? subject.uppercased() + verb : subject + verb.lowercased())
            }
            return result as String
        }
    }

    /// La suite du verbe dit-elle une négation ? nil quand « plus » ne le dit pas : « y a plus de travail » vaut « davantage »
    /// ou « plus du tout », et la phrase reste telle quelle. `needs` : après « faut », « plus de lumière » en demande.
    private static func isNegated(clause: String, needs: Bool) -> Bool? {
        let words = clause.prefix { !clauseEnds.contains($0) }.lowercased().split { !$0.isLetter }.prefix(24).map(String.init)
        let rest = words.drop { negationAdverbs.contains($0) }
        guard let first = rest.first else { return false }
        let next = rest.dropFirst().first ?? ""
        // « y a pas mal de monde » : beaucoup.
        if negationWords.contains(first) { return !(first == "pas" && next == "mal") }
        guard first == "plus" else { return false }
        if negationWords.contains(next) || (next == "qu" && rest.dropFirst(2).first == "à") { return true }
        // « plus de monde qu'hier » compare.
        if rest.dropFirst(2).contains(where: { $0 == "que" || $0 == "qu" }) || (needs && ["de", "d"].contains(next)) { return false }
        return nil
    }

    private static let negationWords: Set<String> = ["pas", "jamais", "rien", "aucun", "aucune", "personne", "guère"]
    /// Adverbes qui se glissent entre le verbe et sa négation.
    private static let negationAdverbs: Set<String> = [
        "même", "vraiment", "toujours", "encore", "presque", "quasiment", "pratiquement", "absolument", "strictement", "clairement",
        "franchement", "malheureusement", "sûrement", "quand", "surtout", "donc", "aussi", "déjà",
    ]

    /// Alternative isolée par une pause de la transcription (« … si elle est payée. Ou non. ») : rattachée à la
    /// phrase qui la précède (« … si elle est payée ou non. »). Seulement « ou non » et « ou pas » seuls dans leur
    /// phrase (suivis d'une ponctuation finale ou de la fin du texte), sur la même ligne, après une phrase finie par un
    /// point ou un point d'interrogation ; une question garde son point d'interrogation et son espacement.
    static func joinAlternativeFragments(_ text: String) -> String {
        transformingUnprotected(text) { fragment in
            let source = fragment as NSString
            let result = NSMutableString(string: fragment)
            let matches = alternativePattern.matches(in: fragment, range: NSRange(location: 0, length: source.length))
            for match in matches.reversed() {
                let leading = source.substring(with: match.range(at: 1))
                let previous = source.substring(with: match.range(at: 2))
                let word = source.substring(with: match.range(at: 3))
                let trailing = match.range(at: 4).location == NSNotFound ? "" : source.substring(with: match.range(at: 4))
                let end = match.range(at: 5).location == NSNotFound ? "" : source.substring(with: match.range(at: 5))
                let question = previous == "?" || end == "?"
                let spacing = previous == "?" ? leading : trailing
                let closing = question ? spacing + "?" : end == "!" ? spacing + "!" : "."
                result.replaceCharacters(in: match.range, with: " ou " + word.lowercased() + closing)
            }
            return result as String
        }
    }

    private static let alternativePattern = try! NSRegularExpression(
        pattern: #"(?<=[\p{L}\p{N})»”])(?<!\betc)([ \u00A0\u202F]?)([.?])[ \t\u00A0]+[Oo]u[ \u00A0]+(non|pas|Non|Pas)(?:([ \u00A0\u202F]?)([.?!])(?=[ \t\u00A0]|\n|$)|$)"#)

    /// Exige un complément dans la même proposition ; « faut pas… » ou « y a une… » n'en sont pas.
    private static func hasImpersonalComplement(in text: String, source: NSString, from offset: Int) -> Bool {
        var found = false
        // Lire directement le fragment d'origine et s'arrêter au premier mot utile ou à la frontière : une longue
        // dictée sans ponctuation ne doit pas recopier puis tokeniser tout son suffixe pour chaque proposition.
        complementPattern.enumerateMatches(in: text, range: NSRange(location: offset, length: source.length - offset)) {
            match, _, stop in
            guard let match else { return }
            if match.range(at: 1).location != NSNotFound {
                // CRLF est une frontière comme LF. Une ponctuation suivie d'une marque combinante garde
                // en revanche son caractère complet, au lieu de couper sur l'un de ses points de code.
                let composed = source.substring(with: source.rangeOfComposedCharacterSequence(at: match.range.location))
                if let character = composed.first, clauseEnds.contains(character) { stop.pointee = true }
                return
            }
            let word = source.substring(with: match.range).lowercased()
            if nextClauseWords.contains(word) {
                stop.pointee = true
            } else if !incompleteComplementWords.contains(word) {
                found = true
                stop.pointee = true
            }
        }
        return found
    }

    private static let clauseEnds: Set<Character> = Set(".!?;:,\n\r…")
    private static let complementPattern = try! NSRegularExpression(pattern: #"([.!?;:,\n\r…])|[\p{L}\p{N}]+"#)
    private static let nextClauseWords: Set<String> = ["et", "mais", "car", "donc", "sinon"]
    private static let incompleteComplementWords: Set<String> = [
        "ne", "n", "pas", "plus", "moins", "encore", "toujours", "vraiment", "assez", "bien", "mieux",
        "le", "la", "les", "l", "un", "une", "des", "du", "de", "d", "ce", "cet", "cette", "ces",
        "mon", "ma", "mes", "ton", "ta", "tes", "son", "sa", "ses", "notre", "nos", "votre", "vos", "leur", "leurs",
        "me", "m", "te", "t", "se", "s", "lui", "en", "y", "nous", "vous", "je", "j", "tu", "il", "elle", "ils", "elles",
        "que", "qu", "qui", "si", "à", "au", "aux", "pour", "avec", "sans", "dans", "sur", "sous", "ou", "ni",
    ]
    /// Ce qui précède un « y a » sans sujet : « demain y a pas école », « ce soir y a rien », « à mon avis y a pas de souci ».
    /// « Que » seul en tête est absent : « Que faut préparer ? » n'a pas un sujet omis à compléter ici.
    private static let impersonalPattern = try! NSRegularExpression(
        pattern: #"(^[\t ]*|[.!?;:,\n\r][\t ]*|\b(?:et|mais|car|donc|sinon)[\t ]+"#
            + #"|(?<![\p{L}\p{N}'’\-])(?:demain|hier|aujourd['’]hui|maintenant|là|là-bas|ici|dehors|parfois|souvent|alors|après|avant|bref|puis|enfin|ensuite|peut-être|apparemment|normalement|franchement|malheureusement|heureusement|forcément|finalement|actuellement|voilà|ouais|oui|non|bon|ben|bah|ok|écoute|attention|lundi|mardi|mercredi|jeudi|vendredi|samedi|dimanche)[\t ]+"#
            + #"|(?<![\p{L}\p{N}'’\-])(?:(?:ce|cet|cette|le|la|chaque|tous les|des|du|tout)[\t ]+|l['’])(?:matin|midi|soir|aprèm|après-midi|nuit|week-end|semaine|mois|année|jours?|lundis?|mardis?|mercredis?|jeudis?|vendredis?|samedis?|dimanches?|coup|temps|fois)(?:[\t ]+(?:matin|midi|soir|prochaine?|dernière?|derniers?))?[\t ]+"#
            + #"|(?<=[\p{L}'’][\t ])(?<!\b(?:et|mais|alors|donc)[\t ])que[\t ]+|(?<![\p{L}\p{N}'’\-])(?:lorsque|puisque|quoique|si)[\t ]+|(?<![\p{L}\p{N}'’\-])(?:quand|où|comme)[\t ]+(?=y)"#
            + #"|((?<=^|[.!?;:,\n\r])[\t ]*(?:(?:et|mais|donc|alors|bon|ben|bah|non|oui|ouais)[\t ]+)*(?:chez|dans|sur|sous|à|au|aux|en|avec|depuis|pendant|derrière|devant|pour|par|selon)[\t ]+[\p{L}\p{N}'’\-]+[\t ]+(?:(?!(?:je|tu|ils?|elles?|on|qui|que|ça|ce|nous|vous)[\t ])[\p{L}\p{N}'’\-]+[\t ]+){0,3}?))(faut|fallait|faudra|faudrait|fallut|y[\t ]+(?:en[\t ]+)?(?:a|avait|aura|aurait|ait))\b"#,
        options: .caseInsensitive)

    private static let conjunctionPattern = try! NSRegularExpression(pattern: #"(?:(?<![\p{L}])s|qu)((?:(?<=s)i|(?<=u)e)[\t ]+)$"#, options: .caseInsensitive)
    private static let participle = #"(?i)^[\t ]+(?:(?:pas|jamais|rien|déjà|bien|vraiment|même|encore|toujours|aussi|plus|trop|beaucoup)[\t ]+)*(?:[\p{L}]+(?:é|ée|és|ées)|mis|mise|cru|vu|pris|fait|répondu|droit)(?![\p{L}'’\-])"#

    /// Toutes les retouches partagent les mêmes frontières de citations, de code et d'adresses.
    static func transformingUnprotected(_ transcript: String, transform: (String) -> String) -> String {
        let ns = transcript as NSString
        let protected = protectedPattern.matches(in: transcript, range: NSRange(location: 0, length: ns.length)).map(\.range)
        let result = NSMutableString(string: transcript)
        // Traitement par fragments pour ne jamais développer une citation, du code ou une adresse.
        var start = 0
        var spans: [NSRange] = []
        for range in protected {
            if range.location > start { spans.append(NSRange(location: start, length: range.location - start)) }
            start = NSMaxRange(range)
        }
        if start < ns.length { spans.append(NSRange(location: start, length: ns.length - start)) }
        for range in spans.reversed() {
            // La fin d'une citation n'est pas un début de phrase implicite.
            let fragment = transform((range.location == 0 ? "" : "x") + ns.substring(with: range))
            result.replaceCharacters(in: range, with: range.location == 0 ? fragment : String(fragment.dropFirst()))
        }
        return result as String
    }

    // Les citations non fermées restent protégées jusqu'à la fin. Une apostrophe dans un mot n'est pas une citation.
    private static let protectedPattern = try! NSRegularExpression(
        pattern: #"```[\s\S]*?(?:```|$)|~~~[\s\S]*?(?:~~~|$)|`[^`\n]*(?:`|$)|«[^»]*(?:»|$)|“[^”]*(?:”|$)|‘[^’]*(?:’|$)|(?<![\p{L}\p{N}])'[^']*(?:'|$)|"[^"]*(?:"|$)|https?://\S+|\S+@\S+"#)

    private struct Rule {
        let pattern: NSRegularExpression
        let replacement: String
        init(_ pattern: String, _ replacement: String) {
            self.pattern = try! NSRegularExpression(pattern: pattern, options: .caseInsensitive)
            self.replacement = replacement
        }
    }

    private static let clause = #"(^|[.!?;:,\n]\s*|\b(?:et|mais|car|donc|que|puisque|sinon)\s+)"#
    private static let rules: [Rule] = [
        Rule(#"\bt['’](as|es|avais|auras|aurais|étais|seras|serais)\b"#, "tu $1"),
        Rule(#"\bj['’](sais|suis|peux|veux|dois|vais|crois|pense|vois)\b"#, "je $1"),
        Rule(clause + #"(faut|fallait|faudra|faudrait|fallut)\b"#, "$1il $2"),
        Rule(clause + #"(y\s+(?:en\s+)?(?:a|avait|aura|aurait|ait))\b"#, "$1il $2"),
    ]
}
