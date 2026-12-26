import Foundation

/// Paragraphes d'une longue dictée que personne ne relit. La coupe se fait entre deux phrases, là où la personne s'est arrêtée
/// plus longtemps que d'habitude ou annonce autre chose (« Sinon… », « Dernière chose… »). Une phrase qui continue la
/// précédente (« C'est… », « Mais… »), une réponse ou une suite attendue garde sa place, et sans indice le texte reste d'un
/// bloc jusqu'à une centaine de mots.
enum SpokenParagraphs {
    static func apply(_ text: String, request: CorrectionRequest) -> String {
        guard ParagraphPolicy.applies(to: request) else { return text }
        let english = CorrectionPrompt.language(for: request) == .english
        let silences = Silences(request.pauses)
        // Une ligne dictée garde sa place ; seul un bloc trop long se découpe.
        return text.components(separatedBy: "\n").map { isListed($0) ? $0 : split($0, silences: silences, english: english) }.joined(separator: "\n")
    }

    private static func split(_ block: String, silences: Silences?, english: Bool) -> String {
        guard SpokenPauses.words(in: block).count >= worthSplitting else { return block }
        let sentences = sentences(in: block)
        guard sentences.count > 1 else { return block }
        let words = sentences.map { SpokenPauses.words(in: $0) }
        let pauses = silences?.after(words) ?? Array(repeating: nil, count: words.count)
        // Coût de couper avant chaque phrase, puis le découpage le moins coûteux.
        let costs = words.indices.map { $0 == 0 ? 0 : cost(before: $0, in: sentences, pauses: pauses, usual: silences?.usual, english: english) }
        var best = [0.0], origin = [0]
        for end in 1...words.count {
            var choice = (cost: Double.infinity, start: 0)
            var length = 0
            for start in stride(from: end - 1, through: 0, by: -1) {
                length += words[start].count
                let total = best[start] + costs[start] + weight(length)
                if total <= choice.cost { choice = (total, start) }
            }
            best.append(choice.cost)
            origin.append(choice.start)
        }
        var cuts = Set<Int>(), end = words.count
        while end > 0 { end = origin[end]; cuts.insert(end) }
        return sentences.indices.map { ($0 == 0 ? "" : cuts.contains($0) ? "\n\n" : " ") + sentences[$0] }.joined()
    }

    // MARK: Coûts

    private static let worthSplitting = 60
    private static let shortest = 25
    private static let longest = 70

    /// Un paragraphe se lit bien entre 25 et 70 mots.
    private static func weight(_ words: Int) -> Double {
        words < shortest ? Double(shortest - words) * 0.06 : max(0, Double(words - longest) * 0.04)
    }

    private static func cost(before index: Int, in sentences: [String], pauses: [Double?], usual: Double?, english: Bool) -> Double {
        let sentence = sentences[index], previous = sentences[index - 1], isLast = index + 2 >= sentences.count
        func opens(_ pattern: NSRegularExpression, _ text: String) -> Bool { pattern.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil }
        func length(_ text: String) -> Int { SpokenPauses.words(in: text).filter { $0.contains { $0.isLetter || $0.isNumber } }.count }
        // Une formule de politesse a sa ligne : « Cordialement, … » à la fin, « Bonjour Madame Roche. » au début.
        if isLast, length(sentence) <= 6, opens(farewells, sentence) { return -3 }
        // « Je vais à la… », « La raison est la suivante. », « Passons aux repas. », « Bon. » : la suite est attendue.
        if previous.hasSuffix(":") || previous.hasSuffix("…") || previous.hasSuffix("...") || opens(announcements, previous) || opens(unfinished, previous) || opens(fillers, previous) { return 5 }
        let subjects = english ? englishSubjects : frenchSubjects, openers = english ? englishOpeners : frenchOpeners
        if opens(subjects, previous), length(previous) <= 6 { return 5 }
        // « Bon. » ouvre ce qui le suit, avec sa pause.
        let isFiller = opens(fillers, sentence), silence = [pauses[index - 1], isFiller && index < pauses.count ? pauses[index] : nil].compactMap { $0 }.max()
        // Une seconde et demie de silence suffit ; à une seconde, il faut un autre indice.
        var bonus = 0.0
        if let silence, let usual, silence >= 0.7, silence >= 1.8 * usual { bonus = min(1.6, 0.7 + 0.6 * (silence - 0.7)) }
        if index == 1, opens(greetings, previous), length(previous) <= 5 { return bonus > 0 ? -3 : 1.2 }
        if opens(subjects, sentence), !opens(consequences, sentence), !opens(alternatives, sentence) { return -0.5 - bonus }
        // Une question attend sa réponse, « C'est… » reprend ce qui précède, « Une page… » suit « Une enquête… » : même une longue
        // réflexion ne les sépare pas.
        if previous.hasSuffix("?") || opens(english ? englishLinks : frenchLinks, sentence) || opens(consequences, sentence) || isItem(index, in: sentences) { return 2.4 - 0.3 * bonus }
        return 1.2 - bonus - (opens(openers, sentence) || opens(alternatives, sentence) ? 0.8 : 0)
    }

    /// « Un portrait… Une enquête… Une page… » : des idées énumérées, avec parfois une précision entre deux.
    private static func isItem(_ index: Int, in sentences: [String]) -> Bool {
        func opens(_ place: Int) -> Bool { place >= 0 && sentences[place].range(of: #"^(?:une?|des|an?)[ \u00A0]"#, options: [.regularExpression, .caseInsensitive]) != nil }
        return opens(index) && (opens(index - 1) || opens(index - 2))
    }

    private static func pattern(_ text: String) -> NSRegularExpression { try! NSRegularExpression(pattern: text, options: .caseInsensitive) }
    private static func opening(_ phrases: String) -> NSRegularExpression { pattern("^(?:" + phrases + #")(?![\p{L}\p{N}])"#) }

    private static let farewells = opening(#"(?:bien )?cordialement|bien à (?:vous|toi)|sincèrement|respectueusement|amicalement|(?:(?:meilleures|sincères|cordiales) )?salutations|(?:(?:kind|best|warm) )?regards|sincerely|yours (?:truly|sincerely)"#)
    private static let greetings = opening("bonjour|bonsoir|salut|coucou|chers?|chères?|hello|hi|hey|dear|good (?:morning|afternoon|evening)")
    private static let fillers = pattern(#"^(?:bon|bien|ok|okay|alors|voilà|bref|donc|enfin|sinon|so|right|well|anyway|alright)(?:,? (?:bon|alors|ok|voilà|then))?[.,]?$"#)
    /// La phrase d'après dit ce que celle-ci annonce.
    private static let announcements = pattern(#"\b(?:suivante?s?|que voici|the following|as follows|passons|parlons|let['’]s (?:move on|talk)[^.]*|voici (?:[^. ]+ ){1,8}[^. ]+|here['’]s (?:[^. ]+ ){1,8}[^. ]+|une (?:seule )?chose à (?:[^. ]+ ){0,3}[^. ]+)\.$"#)
    /// Un point tombé au milieu d'une phrase, pendant une hésitation.
    private static let unfinished = pattern(#"(?<![\p{L}\p{N}'’\-])(?:qui|que|dont|pour|de|du|des|le|la|les|au|aux|à|dans|mon|ma|mes|tes|ses|sa|cette|ces|et|ou|mais|très|serait|est|était|the|an?|to|of|and|or|with|for|is|would be)\.$"#)

    /// Un autre sujet, annoncé.
    private static let frenchSubjects = opening(#"""
        (?:ah |oh )?(?:oui,? )?(?:et |bon,? |alors,? |ok,? )?(?:sinon|par ailleurs|(?:une )?autre (?:chose|point|sujet|question)(?! (?:qu|dont))|(?:une |la |le )?(?:toute )?derni(?:er|ère) (?:petite )?(?:chose|point|sujet|question)(?! (?:qu|dont))|\#
        petite chose|pour finir|pour terminer|pour conclure|en conclusion|(?:le |la )?(?:premier|premi[èe]re|deuxi[èe]me|troisi[èe]me|quatri[èe]me|cinqui[èe]me|seconde?) (?:point|sujet|chose|question)|\#
        premi[èe]rement|deuxi[èe]mement|troisi[èe]mement|(?:question|point|sujet) (?:num[ée]ro )?(?:[0-9]{1,2}|une?|deux|trois|quatre|cinq|six|suivante?)|concernant|en ce qui concerne|quant à|pour ce qui est d[eu']|\#
        à part ça|au fait|à propos d[eu']|au sujet d[eu']|rien à voir|changement de sujet|(?:on |nous )?pass(?:e|ons) (?:maintenant |ensuite )?(?:à|aux?|sur)|tant que j['’]y pense|(?:ah,? )?j['’](?:allais oublier|oubliais))
        """#)
    private static let englishSubjects = opening(#"""
        (?:oh |ah )?(?:and |so,? |okay,? |ok,? )?(?:another (?:thing|point|question)|one (?:more|last|other) (?:thing|point|question)|(?:the )?(?:last|second|third|next|final) (?:thing|point|question)(?! (?:that|i|we|you|he|she|they))|\#
        finally|lastly|secondly|thirdly|(?:question|point) (?:number )?(?:[0-9]{1,2}|one|two|three|four|five)|regarding|concerning|as for|on another note|by the way|in conclusion|to conclude|separately|\#
        apart from that|other than that|moving on|let['’]s move on|speaking of|before i forget|changing the subject)
        """#)
    /// « Sinon, ils donnent la place » : la conséquence de ce qui précède, pas un autre sujet.
    private static let consequences = pattern(#"^sinon,? (?:ils?|elles?|ça|c['’]est|ce sera|faut)\b[^?]*$"#)
    /// « Sinon, on se voit jeudi. » : l'un ou l'autre, il faut un autre indice.
    private static let alternatives = pattern(#"^sinon,? (?:on|je|tu|nous|vous)\b[^?]*$|^sinon,? j['’][^?]*$"#)
    /// Une étape, ou un sujet possible : il faut un autre indice.
    private static let frenchOpeners = opening(#"""
        (?:et |bon,? |alors,? )?(?:ensuite|enfin|d'abord|tout d'abord|au niveau d[eu']|côté|d'ailleurs|bref|voilà|en tout cas|en parallèle|autrement|maintenant|par contre|\#
        l[ea] (?:premi(?:er|[èe]re)|(?:deux|trois|quatr|cinqu)i[èe]me|seconde?|derni(?:er|[èe]re)) (?!est|a|sera|était|fois|serait|c['’])[\p{L}\-]+|l[ea] (?:premi(?:er|[èe]re)|(?:deux|trois|quatr|cinqu)i[èe]me|seconde?|derni(?:er|[èe]re)),? c['’]est|pour l(?:e |a |es |['’])(?!moment|instant|coup|premi[èe]re fois|plaisir|fun)[\p{L} '’\-]{3,30},)
        """#)
    private static let englishOpeners = opening(#"(?:and |so,? |okay,? |ok,? )?(?:next(?! to| door| week| month| year| time| (?:mon|tues|wednes|thurs|fri|satur|sun)day)|also|first|firstly|second|third|anyway|meanwhile|now,|the (?:first|second|third|last) (?!one|is|was|time)[\p{L}\-]+|for the [\p{L} '’\-]{3,30},)"#)
    /// Ces mots reprennent ce qui vient d'être dit.
    private static let frenchLinks = opening(#"""
        ça|cela|ceci|c['’](?:est|était|a)|ce (?:qui|que|sont|sera|serait|seront|n['’](?:est|était))|cet(?:te)?|ces|ils?|elles?|celles?|celui|ceux|et|mais|donc|car|parce|puis|du coup|alors|aussi|là|oui|non|si|sauf|or|y|lui|leurs?|\#
        comme ça|par exemple|en plus|en effet|en fait|en gros|tu (?:vois|sais)|surtout|résultat|pareil|moi aussi|pourtant|cependant|toutefois|néanmoins|du moins|de plus|dans ce cas|dans ces cas|grâce à|ainsi|quand même|\#
        bien sûr|évidemment|heureusement|malheureusement|sans ça|tout (?:ça|cela)|le(?:quel|squels|squelles)|laquelle|l[ea] (?:mien|mienne|tien|tienne|sien|sienne|nôtre|vôtre|même)|voilà (?:pourquoi|comment|ce)|autrement dit|\#
        enfin,? (?:c['’]est|ce|ça|il|elle|bon|bref|presque|sauf|pas|je (?:crois|pense)|si|on)|l[ea] (?:premi(?:er|[èe]re)|(?:deux|trois)i[èe]me|seconde?)(?=,(?! c['’]est)| (?:est|a|sera|était|serait)(?!\p{L}))|pour (?:le moment|l['’]instant)
        """#)
    private static let englishLinks = opening(#"""
        it|it['’]s|this|that|that['’]s|these|those|he|she|they|and|but|so|because|then|which|yes|no|if|there|there['’]s|for example|especially|the (?:first|second|third|other) (?:one|is)|however|though|\#
        still|of course|instead|otherwise|thanks to|in fact|actually|that way|in that case|unfortunately|luckily|fortunately|mine|yours|next to|which one
        """#)

    // MARK: Phrases

    /// « 1. », « - » : une liste a déjà sa forme.
    private static func isListed(_ line: String) -> Bool { line.range(of: #"^\s*(?:[-•*]|[0-9]{1,2}[.)])\s"#, options: .regularExpression) != nil }

    /// Phrases d'un bloc, chacune avec sa ponctuation. « M. Leroy », « etc. » et ce que des guillemets ou des parenthèses entourent n'en ferment pas.
    private static func sentences(in block: String) -> [String] {
        let source = block as NSString
        var sentences: [String] = [], start = 0
        for match in boundary.matches(in: block, range: NSRange(location: 0, length: source.length)) {
            let sentence = source.substring(with: NSRange(location: start, length: match.range.location - start))
            // « 20 %. », « vitamine C. » et « atelier-lune.fr. » finissent une phrase, « M. » et « S. Leroy » non.
            let isAbbreviated = sentence.dropLast().last?.isLetter == true && PauseJoin.closesAbbreviation(sentence)
                && sentence.range(of: #"(?:[\p{L}\p{N}\-]{2,}\.[\p{L}]{2,}|\betc|(?<![\p{L}'’\-])\p{Ll}{3,}[ \u00A0][A-Z])\.$"#, options: .regularExpression) == nil
            guard !isAbbreviated, !isOpen(sentence) else { continue }
            sentences.append(sentence)
            start = NSMaxRange(match.range)
        }
        return sentences + [source.substring(from: start)]
    }

    private static func isOpen(_ sentence: String) -> Bool {
        [("«", "»"), ("“", "”"), ("(", ")")].contains { pair in sentence.components(separatedBy: pair.0).count > sentence.components(separatedBy: pair.1).count }
    }

    private static let boundary = try! NSRegularExpression(pattern: #"(?<=[.?!…])[ \u00A0]+(?=[«“"(]?[ \u00A0]?[\p{Lu}\p{N}])|(?<=[.?!…][»”")])[ \u00A0]+(?=[«“"(]?[ \u00A0]?[\p{Lu}\p{N}])"#)

    // MARK: Silences

    /// Pauses retrouvées dans le texte fini : ses mots ont changé (« euh » retiré, nombres en chiffres), pas leur ordre.
    private struct Silences {
        /// Silence habituel entre deux phrases de cette personne.
        let usual: Double
        private let marks: [Int: Double]
        private let heard: [String]

        init?(_ pauses: SpokenPauses?) {
            guard let pauses, !pauses.marks.isEmpty else { return nil }
            let sorted = pauses.marks.map(\.seconds).sorted()
            usual = min(1.2, max(0.35, sorted[(sorted.count - 1) / 2]))
            marks = Dictionary(pauses.marks.map { ($0.words, $0.seconds) }, uniquingKeysWith: max)
            heard = SpokenPauses.words(in: pauses.heard).map(Self.key)
        }

        /// Silence qui suit chaque phrase ; nil s'il est inconnu.
        func after(_ sentences: [[Substring]]) -> [Double?] {
            let written = sentences.flatMap { $0.map(Self.key) }
            var places = [Int?](repeating: nil, count: written.count), removed = Set<Int>(), inserted = Set<Int>()
            for change in written.difference(from: heard) {
                switch change {
                case .remove(let offset, _, _): removed.insert(offset)
                case .insert(let offset, _, _): inserted.insert(offset)
                }
            }
            var place = 0
            for index in written.indices where !inserted.contains(index) {
                while removed.contains(place) { place += 1 }
                places[index] = place
                place += 1
            }
            var end = 0
            return sentences.map { sentence in
                end += sentence.count
                guard end < written.count else { return nil }
                // Le premier mot de la suite, sinon le dernier de la phrase ; l'un des deux a pu changer.
                let position = places[end] ?? places[end - 1].map { $0 + 1 }
                guard let position else { return nil }
                return marks[position] ?? (1...3).lazy.compactMap { marks[position - $0] }.first
            }
        }

        private static func key(_ word: Substring) -> String { CorrectionLearner.key(String(word)) }
    }
}
