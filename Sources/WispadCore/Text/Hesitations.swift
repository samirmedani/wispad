import Foundation

/// Bruits d'hésitation retirés avec la virgule qui les entourait : « je pense que, euh, on part » → « je pense qu'on part ».
/// Seulement des sons qui ne sont pas des mots : « ben », « bon », « enfin » ou « du coup » restent, la personne les a dits.
enum Hesitations {
    static func remove(_ text: String, english: Bool) -> String {
        let cleaned = WrittenGrammar.transformingUnprotected(text) { traces(in: removed(from: $0, english: english), english: english) }
        return cleaned.contains(where: \.isLetter) ? cleaned : text
    }

    /// Le bruit seul : aucun mot répété, repris ni mal entendu ne change.
    static func removeSounds(_ text: String, english: Bool) -> String {
        let cleaned = WrittenGrammar.transformingUnprotected(text) { removed(from: $0, english: english, keepsWords: true) }
        return cleaned.contains(where: \.isLetter) ? cleaned : text
    }

    private static func removed(from text: String, english: Bool, keepsWords: Bool = false) -> String {
        let source = text as NSString
        let result = NSMutableString(string: text)
        for match in (english ? englishPattern : frenchPattern).matches(in: text, range: NSRange(location: 0, length: source.length)).reversed() {
            var range = match.range
            let found = source.substring(with: range)
            // « Our ERM policy » : un sigle.
            if found.filter(\.isLetter).count > 1, found.filter(\.isLetter).allSatisfy(\.isUppercase) { continue }
            let before = source.substring(to: range.location), previous = before.last { $0.isNewline || !$0.isWhitespace }
            let isOpening = previous.map { $0.isNewline || ".?!…:".contains($0) } ?? true
            // « Bonjour. Euh. Est-ce que… » : la phrase n'avait que lui.
            if isOpening { range.length += source.substring(from: NSMaxRange(range)).prefix { ".?!… \u{00A0}".contains($0) }.utf16.count }
            let after = source.substring(from: NSMaxRange(range))
            var joint: String
            if !keepsWords, !isOpening, let dropped = restarted(before, after, english: english) {
                // « Je pense que euh, je pense que c'est bon » : la phrase est repartie.
                range = NSRange(location: range.location - dropped, length: range.length + dropped)
                joint = range.location == 0 || before.dropLast(dropped).last?.isWhitespace == true ? "" : " "
            } else if isOpening {
                joint = previous.map(\.isNewline) ?? true ? "" : " "
            } else if after.isEmpty || after.first.map({ ",.…\n".contains($0) }) == true {
                joint = ""
            } else if after.first.map({ "?!;:".contains($0) }) == true {
                joint = found.last?.isWhitespace == true ? " " : ""
            } else if endsSentence(found, before: before, next: after, english: english) {
                joint = ". "
            } else {
                // Une virgule d'avant sépare encore deux groupes, sauf quand le premier attend sa suite (« on va, euh, partir »).
                joint = found.first { !$0.isWhitespace } == "," && !expectsMore(before, next: after, english: english) && !opensComplement(before, next: after) ? ", " : " "
            }
            // « six personnes, euh non pour huit » : l'hésitation était la pause d'une reprise (`SpokenRepair`), des virgules la gardent.
            if !isOpening, let mark = retakes.firstMatch(in: after, options: .anchored, range: NSRange(after.startIndex..., in: after)),
               opensGroup((after as NSString).substring(from: NSMaxRange(mark.range))) {
                joint = ", "
                if !(after as NSString).substring(from: NSMaxRange(mark.range)).hasPrefix(",") { result.insert(",", at: NSMaxRange(range) + NSMaxRange(mark.range)) }
            }
            result.replaceCharacters(in: range, with: joint)
            // La phrase s'ouvre maintenant sur le mot suivant.
            if isOpening, let next = after.first, next.isLowercase, found.contains(where: \.isUppercase) || previous.map({ $0.isNewline || ".?!".contains($0) }) == true {
                result.replaceCharacters(in: NSRange(location: range.location + (joint as NSString).length, length: String(next).utf16.count), with: next.uppercased())
            }
        }
        return english && !keepsWords ? stutter(result as String) : result as String
    }

    /// Longueur, à la fin de `before`, du morceau que la suite redit : « je pense que » devant « je pense que c'est bon », « le »
    /// devant « la facture ». Un nombre redit compte, « non, euh, non » insiste.
    private static func restarted(_ before: String, _ after: String, english: Bool) -> Int? {
        let clause = clause(before).trimmingCharacters(in: .whitespaces)
        let said = clause.split(whereSeparator: \.isWhitespace).map(String.init), next = after.prefix(80).split(whereSeparator: \.isWhitespace).prefix(6).map(String.init)
        guard let last = said.last, let first = next.first else { return nil }
        /// Place du mot qui ouvre les `count` derniers.
        func length(_ count: Int) -> Int? {
            let words = said.suffix(count).joined(separator: " ")
            return before.trimmingCharacters(in: .whitespaces).hasSuffix(words) ? (before as NSString).length - (before as NSString).range(of: words, options: .backwards).location : nil
        }
        for count in stride(from: min(6, said.count, next.count), to: 0, by: -1) {
            let words = said.suffix(count).map(CorrectionLearner.key)
            guard words == next.prefix(count).map({ CorrectionLearner.key($0) }), !words.contains(where: \.isEmpty),
                  !next.prefix(count).contains(where: { $0.contains { ",.;:?!…".contains($0) } }),
                  !SpokenForm(words.joined(separator: " "), english: english).tokens.contains(where: \.isNumber) else { continue }
            guard count > 1 || !["non", "oui", "no", "yes", "si", "bon", "bien", "ca", "nous", "vous"].contains(words[0]) else { return nil }
            return length(count)
        }
        // « le, euh, la facture » : l'article a changé avec le mot. « J'en veux un, euh, une fois » : « un » tient seul.
        let articles = [CorrectionLearner.key(last), CorrectionLearner.key(first)]
        guard !english, articles[0] != articles[1], articleFamilies.contains(where: { $0.isSuperset(of: articles) }), next.count > 1,
              !(["un", "une"].contains(articles[0]) && said.dropLast().contains { ["en", "jen", "nen"].contains(CorrectionLearner.key($0)) || $0.lowercased().hasSuffix("-en") }),
              !SpokenText.determiners.contains(said.dropLast().last.map(CorrectionLearner.key) ?? "") else { return nil }
        return length(1)
    }
    /// Ce qui précède, depuis la dernière ponctuation.
    private static func clause(_ before: String) -> String {
        before.lastIndex { ".?!…;:,\n".contains($0) }.map { String(before[before.index(after: $0)...]) } ?? before
    }
    static let articleFamilies: [Set<String>] = [["le", "la", "les"], ["un", "une", "des"], ["ce", "cet", "cette", "ces"], ["mon", "ma", "mes"], ["ton", "ta", "tes"], ["son", "sa", "ses"], ["au", "aux"]]

    /// « Je ne sais plus, euh... On verra demain. » : une vraie fin, puis un mot de tous les jours avec sa majuscule.
    private static func endsSentence(_ found: String, before: String, next: String, english: Bool) -> Bool {
        let word = String(next.prefix { $0.isLetter || "'’".contains($0) })
        guard found.contains("…") || found.contains("..."), word.first?.isUppercase == true, word != "I",
              ["plus", "pas", "trop", "tout"].contains(before.split { !$0.isLetter }.last.map { CorrectionLearner.key(String($0)) } ?? "") || !expectsMore(before, next: next, english: english) else { return false }
        return WordLexicon().kind(of: word.split { !$0.isLetter }.last.map { $0.lowercased() } ?? "", english: english) == .common
    }

    // MARK: Ce qu'il en reste

    /// Un « euh » que la transcription a pris pour autre chose : « D'accord. E. Pour la musique… », « Je pense, eux, qu'on devrait »,
    /// ou une virgule seule (« Il faut, que tu m'appelles », « I think, we should go »).
    private static func traces(in text: String, english: Bool) -> String {
        guard !english else {
            // « I think, you know, that… » : une incise.
            return rewrite(englishPause, in: text) { groups, after in
                let clause = after.prefix { !".?!…;:\n".contains($0) }
                return clause.contains(",") && clause.prefix { $0 != "," }.split(separator: " ").count < 3 ? nil : groups[1] + " " + groups[2]
            }
        }
        // « E. Marchand » est une initiale : le mot qui suit doit ouvrir une phrase.
        var text = rewrite(lonelyLetter, in: text) { groups, _ in
            openers.contains(CorrectionLearner.key(groups[2])) ? groups[1] + groups[2].capitalizedStart : nil
        }
        // « Les voisins pensent, eux, que… » : un vrai pluriel. « On a pris un taxi, eux, un bus » : deux groupes.
        text = rewrite(misheardPronoun, in: text) { groups, _ in
            let words = groups[1].split { !$0.isLetter }.map { CorrectionLearner.key(String($0)) }
            guard groups[1].range(of: #"(?i)\b(?:ils|elles|les|des|leurs?|ces|ses|mes|tes|nos|vos)\b"#, options: .regularExpression) == nil,
                  words.count < 2 || !SpokenText.determiners.contains(words[words.count - 2]) else { return nil }
            return groups[1] + " " + groups[2]
        }
        // « Je vais à Lyon pour. Un salon… », « une solution qui. Qui tient » : un point tombé pendant que la personne cherchait ses mots.
        text = rewrite(droppedPeriod, in: text) { groups, _ in
            let word = groups[1].lowercased(), next = groups[2]
            if word == CorrectionLearner.key(next) { return groups[1] }
            guard !["qui", "que", "et", "ou"].contains(word) else { return nil }
            let isCommon = WordLexicon().kind(of: next.split { !$0.isLetter }.last.map { $0.lowercased() } ?? "", english: false) == .common
            return groups[1] + " " + (isCommon ? next.prefix(1).lowercased() + next.dropFirst() : next)
        }
        // « Je pense, que ce soit bien ou non, que… » : une incise.
        return rewrite(frenchPause, in: text) { groups, after in
            // « C'est vrai que c'était possible, qu'il allait voir », « Viens quand tu veux, que je te montre » : une autre proposition.
            guard groups[1].range(of: #"(?i)(?<![\p{L}])(?:que|quand|si|comme|lorsque|puisque|où|dès|ce qui|ce dont)(?![\p{L}])|qu['’]|s['’]il"#, options: .regularExpression) == nil else { return nil }
            let clause = String(after.prefix { !".?!…;:\n".contains($0) })
            return clause.range(of: #"(?i)^[ ]?(?:ce soit|(?:le |la |les )?veuille)|\bveuille\b|, (?:que|qu['’])|^(?:est-ce|[ ]?(?:faire|dire|penser|\p{L}+-(?:tu|je|il|elle|on|vous|nous|ils|elles))\b)"#, options: .regularExpression) != nil ? nil : groups[1] + " " + groups[2]
        }
    }

    private static func rewrite(_ pattern: NSRegularExpression, in text: String, _ write: ([String], String) -> String?) -> String {
        let source = text as NSString, output = NSMutableString(string: text)
        for match in pattern.matches(in: text, range: NSRange(location: 0, length: source.length)).reversed() {
            let groups = (0..<match.numberOfRanges).map { match.range(at: $0).location == NSNotFound ? "" : source.substring(with: match.range(at: $0)) }
            if let written = write(groups, source.substring(from: NSMaxRange(match.range))) { output.replaceCharacters(in: match.range, with: written) }
        }
        return output as String
    }

    /// Le verbe attend « que » : « je pense, euh, qu'on part » perd aussi sa virgule.
    private static func opensComplement(_ before: String, next: String) -> Bool {
        next.range(of: #"(?i)^(?:que |qu['’])(?!ce soit)"#, options: .regularExpression) != nil && before.range(of: "(?i)" + saying + "$", options: .regularExpression) != nil
    }

    private static let saying = #"(?<![\p{L}\p{N}\-])(?:faut|faudra|faudrait|fallait|pense|penses|pensais|crois|croyais|croit|sais|savais|veux|veut|voudrais|voulais|aimerais|dis|dit|disais|espère|trouve|trouves|suppose|imagine|paraît|parait|semble|sûre?|certaine?|dire|savoir|clair|vrai|possible|dommage|normal|évident|impression|besoin|envie|peur)"#
    private static let lonelyLetter = try! NSRegularExpression(pattern: #"((?:^|(?<=[\p{Ll}\p{N}»)%€][.?!…])) ?)E[.,…] (\p{L}+)(?![\p{L}'’\-])"#)
    private static let droppedPeriod = try! NSRegularExpression(
        pattern: #"(?<![\p{L}\p{N}'’\-])(?<!\b(?:suis|es|est|sommes|êtes|sont|fait|faits|faite|faites|étudié|prévu|prévue|vote|voté|là|était|plutôt|tout)[ ])(le|la|les|du|des|de|au|aux|à|dans|mon|ma|mes|tes|ses|sa|cette|ces|pour|qui|que|et|ou)\. (\p{Lu}[\p{L}]*(?:['’][\p{L}]+)?)(?![\p{L}'’])"#)
    private static let misheardPronoun = try! NSRegularExpression(
        pattern: #"((?:^|(?<=[.?!…\n]))[^.?!…,\n]*\b(?:je|j['’]|tu|t['’]|on|il|faut|c['’]est)[^.?!…,\n]*), eux, (que |qu['’]|une? |des |du |le |la |les |l['’])(?![^.?!…\n]*\b(?:ils|elles)\b)"#, options: .caseInsensitive)
    private static let frenchPause = try! NSRegularExpression(pattern: #"((?:^|(?<=[.?!…\n]))[^.?!…\n]*?"# + saying + #"), (que(?= )|qu['’])"#, options: .caseInsensitive)
    private static let englishPause = try! NSRegularExpression(
        pattern: #"((?:^|(?<=[.?!…\n])|(?<=\b(?:and|but|so)|\bbecause))[ ]?(?:I|we) (?:think|believe|hope|suppose)), ((?:we|you|he|she|they|it|I|this|that|there)(?:['’](?:s|re|ll|ve|d|m))? )"#, options: .caseInsensitive)

    // MARK: Bégaiements

    /// « i i think the the light » → « I think the light » : `WrittenGrammar` fait ce ménage en français.
    private static func stutter(_ text: String) -> String {
        let once = rewrite(stutters, in: text) { groups, after in
            // « Option A, a smaller team », « the team I work for, for example », « to, to be honest ».
            if groups[1] == "A", groups[0].hasSuffix("a"), groups[0].contains(",") { return nil }
            if groups[0].contains(","), ["for", "to", "of", "with"].contains(groups[1].lowercased()), after.range(of: standalone, options: .regularExpression) != nil { return nil }
            return groups[1]
        }
        return lonelyI.stringByReplacingMatches(in: once, range: NSRange(once.startIndex..., in: once), withTemplate: "I")
    }

    private static let stutters = try! NSRegularExpression(
        pattern: #"(?<![\p{L}\p{N}'’\-])(i|the|a|an|to|and|we|my|they|he|she|it|but|of|for|with|(?:it|that|he|she|there)['’]s|i['’]m|(?:we|they|you)['’]re)(?:,?[ ]+\1)+(?![\p{L}\p{N}'’\-])"#, options: .caseInsensitive)
    private static let standalone = #"(?i)^ (?:example|instance|now|once|sure|real|starters|the record|the most part|be (?:honest|fair|clear|precise|frank|specific|exact|safe))\b"#
    private static let lonelyI = try! NSRegularExpression(pattern: #"(?<![\p{L}\p{N}.'’\-_/@(])i(?=[ ,'’]|$)"#)

    /// « que on » → « qu'on », « si il » → « s'il » : ce que laisse une hésitation retirée, ici ou par le moteur (« que, on »).
    /// Une virgule qui ouvre une incise reste (« que, à mon avis, on… » n'est pas touché, ni « que, elle, elle vient »).
    static func elide(_ text: String) -> String {
        let source = text as NSString
        let result = NSMutableString(string: text)
        for match in elisionPattern.matches(in: text, range: NSRange(location: 0, length: source.length)).reversed() {
            let word = source.substring(with: match.range(at: 1)), comma = source.substring(with: match.range(at: 2)).contains(",")
            let next = source.substring(with: match.range(at: 3)).lowercased()
            if comma, source.substring(from: NSMaxRange(match.range)).prefix(while: { !".?!…;:\n".contains($0) }).contains(",") { continue }
            if word.lowercased() == "si", !next.hasPrefix("il") { continue }
            // « Si, il est passé » répond, « Quoique, il est tard » nuance : la virgule n'est pas une pause.
            let previous = source.substring(to: match.range.location).suffix(20).split { !$0.isLetter }.last.map { CorrectionLearner.key(String($0)) } ?? ""
            if comma, word.lowercased() == "quoique" || word.lowercased() == "si" && !asking.contains(previous) { continue }
            result.replaceCharacters(in: NSRange(location: match.range(at: 1).location, length: match.range(at: 3).location - match.range(at: 1).location), with: word.dropLast() + "'")
        }
        return result as String
    }

    private static let asking: Set<String> = ["pas", "sais", "sait", "savoir", "demande", "demander", "voir", "vois", "verifie", "verifier", "regarde", "regarder", "dire", "dis", "meme", "comme", "et"]

    /// Le mot d'avant attend sa suite (« on va, euh, partir », « je voudrais, euh, trois baguettes ») : la virgule venait de
    /// l'hésitation. « Des pommes, euh, des poires » en garde une.
    private static func expectsMore(_ before: String, next: String, english: Bool) -> Bool {
        let written = before.suffix(60).split { !$0.isLetter && !$0.isNumber }.suffix(2).map(String.init), words = written.map(CorrectionLearner.key)
        guard let last = words.last else { return false }
        let start = CorrectionLearner.key(String(next.prefix { $0.isLetter || $0.isNumber }))
        // « Je l'aime pas trop, euh, on peut changer ? » : la phrase d'avant est dite.
        if !english, ["trop", "plus"].contains(last), words.count > 1, FidelityGuard.subjectPronouns.contains(start) { return false }
        if SpokenText.determiners.contains(last) || unfinished.contains(last) { return true }
        if (english ? englishTransitive : frenchTransitive).contains(last) { return english ? opensNoun(start, english: true) : true }
        // « mille neuf cent, euh, quatre-vingts » : un seul nombre.
        if let both = SpokenNumbers.parse(words + [start], from: 0), both.next == words.count + 1 { return true }
        let clause = clause(before)
        // « Le dossier, euh, est dans l'armoire » : rien ne sépare un sujet de son verbe.
        if !english, stating.contains(start), !clause.isEmpty, !WordLexicon.hasVerb(clause, english: false), !clause.split(separator: " ").contains(where: { stating.contains(CorrectionLearner.key(String($0))) }),
           let first = clause.split(separator: " ").first, SpokenText.determiners.contains(CorrectionLearner.key(String(first))) { return true }
        // « avec Paul, euh, deux collègues » : une énumération.
        if written.count == 2, written[1].first?.isUppercase == true { return false }
        return opensNoun(start, english: english) && !(words.count == 2 && opensNoun(words[0], english: english))
    }

    private static func opensNoun(_ word: String, english: Bool = false) -> Bool {
        SpokenText.determiners.contains(word) && word != "no" || english && word == "a" || SpokenForm(word).tokens.first?.isNumber == true
    }

    /// Ce qui suit « non » recommence un groupe : « pour huit », « mercredi », « le douze » ; « non négociable » n'est pas une reprise.
    private static func opensGroup(_ text: String) -> Bool {
        let word = text.drop { $0.isWhitespace || $0 == "," }.prefix { $0.isLetter || $0.isNumber }
        let key = CorrectionLearner.key(String(word))
        return word.first?.isUppercase == true || opensNoun(key) || SpokenRepair.opensItem(key)
    }

    private static let retakes = try! NSRegularExpression(pattern: #"(?:non|pardon|enfin|no|sorry)(?=,?[ \u00A0])"#, options: .caseInsensitive)

    private static let unfinished: Set<String> = MeaningGuard.light.subtracting(["moi", "toi", "lui", "eux", "elle", "elles", "nous", "vous", "ca", "cela", "pas", "plus", "la", "y"])
        .union("est sont etait suis es ai a as ont avait va vais vas vont peut peux doit dois faut veut veux tres trop plus is are was were very should could would can will must might may to".split(separator: " ").map(String.init))

    private static func set(_ words: String) -> Set<String> { Set(words.split(whereSeparator: \.isWhitespace).map(String.init)) }
    /// Devant un infinitif ou un nom, ces verbes attendent toujours leur suite.
    private static let frenchTransitive = set("""
        voudrais voudrait voulais voulait aimerais aimerait aimerions veulent devrais devrait devraient doivent faudrait faudra fallait pourrais pourrait pourraient peuvent \
        allais allait allaient viens vient
        """)
    private static let englishTransitive = set("need want have got get take like make see bring buy send add use call find give know wants needs has had")
    /// Un verbe dont le sujet vient d'être dit.
    private static let stating = set("est sont etait etaient sera seront a ont avait va vont fait doit peut arrive coute marche")
    /// Ce qui ouvre une phrase derrière un « euh » pris pour une lettre.
    private static let openers = MeaningGuard.light.union(set("""
        alors donc apres sinon demain hier aujourd ensuite enfin bon ben bah oui non ok okay voila puis la ici il est quand quel quelle pourquoi comment combien \
        peut faut faudrait plus tout tous toute toutes aussi deux trois bref merci bonjour salut si et
        """))

    private static func pattern(_ sounds: String) -> NSRegularExpression {
        try! NSRegularExpression(pattern: #"(?:[ \u00A0]*,)?[ \t\u00A0]*(?<![\p{L}\p{N}'’\-])(?:"# + sounds
            + #")(?![\p{L}\p{N}'’\-])(?:(?:,|\.\.\.|…)?[ \t\u00A0]*(?:"# + sounds + #")(?![\p{L}\p{N}'’\-]))*(?:,|\.\.\.|…)?[ \t\u00A0]*"#, options: .caseInsensitive)
    }
    private static let frenchPattern = pattern("e+u+h+|h+e+u+|hu+m+|h+m{2,}|m{2,}h+|u+h+|u+m+")
    private static let englishPattern = pattern("u+h+(?![ \\-]huh)|u+m+|u+hm+|e+rm+|h+m{2,}")
    private static let elisionPattern = try! NSRegularExpression(
        pattern: #"(?<![\p{L}\p{N}'’\-])(que|jusque|lorsque|puisque|quoique|si)([ \u00A0]*,?[ \u00A0]+)(ils?|elles?|on|une?|en)(?![\p{L}\p{N}])"#, options: .caseInsensitive)
}
