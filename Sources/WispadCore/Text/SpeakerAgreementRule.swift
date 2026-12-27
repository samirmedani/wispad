import Foundation

/// Filet local, après la relecture ou sans elle : accorde au genre choisi ce qui parle de la personne qui dicte. « je suis »,
/// « j'y suis », « je me sens », « j'ai envie d'être », « ça m'a »… et les mots qui suivent, ou « désolée » posé seul.
/// Prudent : un mot inconnu, un autre sujet, des paroles rapportées ou un participe suivi de son complément d'objet
/// (« je me suis lavé les mains ») restent tels quels.
public enum SpeakerAgreementRule {
    public static func apply(_ text: String, agreement: SpeakerAgreement, language: DictationLanguage) -> String {
        guard agreement != .asHeard, !text.isEmpty else { return text }
        let french = language == .french || (language == .auto && TranscriptLanguage.guess(text) == .french)
        guard french else { return text }
        var sentence = Reading(text, agreement)
        for index in sentence.tokens.indices { sentence.read(at: index) }
        return sentence.written
    }
}

private struct Token {
    let range: Range<String.Index>
    /// En minuscules, apostrophe droite comprise : « j' », « qu' ». Un signe seul est son propre texte.
    let text: String
    let isWord: Bool
    let isCapital: Bool
    /// Ouvre une ligne.
    let startsLine: Bool
}

private typealias Words = SpeakerAgreementWords

private struct Reading {
    let source: String
    let agreement: SpeakerAgreement
    let tokens: [Token]
    /// Pour chaque mot, le guillemet encore ouvert avant lui.
    private let quotes: [Int?]
    private var changes: [Int: String] = [:]

    init(_ text: String, _ agreement: SpeakerAgreement) {
        source = text
        self.agreement = agreement
        let tokens = Self.split(text)
        self.tokens = tokens
        var open: Int?
        quotes = tokens.indices.map { index in
            if tokens[index].startsLine { open = nil }
            let before = open
            switch tokens[index].text {
            case "«", "“": open = index
            case "»", "”": open = nil
            case "\"": open = open == nil ? index : nil
            default: break
            }
            return before
        }
    }

    var written: String {
        var result = source
        // De la fin vers le début : les positions des mots déjà lus restent justes.
        for (index, word) in changes.sorted(by: { $0.key > $1.key }) { result.replaceSubrange(tokens[index].range, with: word) }
        return result
    }

    private static let shape = try! NSRegularExpression(pattern: #"\p{L}+(?:-\p{L}+)*['’]?|[^\p{L}\s]"#)

    private static func split(_ text: String) -> [Token] {
        var end = text.startIndex
        return shape.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { match in
            guard let range = Range(match.range, in: text) else { return nil }
            defer { end = range.upperBound }
            let word = text[range]
            return Token(range: range, text: word.lowercased().replacingOccurrences(of: "’", with: "'"),
                         isWord: word.first?.isLetter == true, isCapital: word.first?.isUppercase == true,
                         startsLine: end == text.startIndex || text[end..<range.lowerBound].contains(where: \.isNewline))
        }
    }

    private func text(_ index: Int) -> String { tokens.indices.contains(index) ? tokens[index].text : "" }
    private func isWord(_ index: Int) -> Bool { tokens.indices.contains(index) && tokens[index].isWord }

    // MARK: - Tournures

    private static let first: Set<String> = ["je", "j'"]
    private static let me: Set<String> = ["me", "m'"]
    private static let clitics: Set<String> = ["ne", "n'", "me", "m'", "y", "en", "lui", "leur", "vous", "te", "t'", "l'", "le"]
    private static let be: Set<String> = ["suis", "étais", "serai", "serais", "fus", "sois"]
    private static let asked: Set<String> = ["suis-je", "étais-je", "serai-je", "serais-je", "chuis", "chui"]
    private static let become: Set<String> = ["reste", "restais", "resterai", "resterais", "deviens", "devenais", "deviendrai", "deviendrais",
                                              "redeviens", "parais", "semble", "tombe"]
    private static let feel: Set<String> = ["sens", "sentais", "sentirai", "sentirais", "trouve", "trouvais", "retrouve", "retrouvais",
                                            "retrouverai", "retrouverais", "crois", "croyais", "vois", "voyais", "considère", "estime"]
    private static let have: Set<String> = ["ai", "avais", "aurai", "aurais", "aie"]
    private static let infinitives: Set<String> = ["être", "devenir", "redevenir", "rester", "tomber", "paraître"]
    /// Après « me » ou « m' », sans autre sujet possible que la personne : « me sentir seule », « ça me rend folle ».
    private static let mine: Set<String> = ["être", "étant", "sentir", "retrouver", "rendre", "rend", "rends", "rendait", "rendra", "rendrait",
                                            "rendent", "laisse", "laisser", "laisses", "laissez", "laissent", "laissait", "voilà", "voici"]
    private static let othersHave: Set<String> = ["a", "as", "avez", "ont", "avait", "avais", "aviez", "avaient", "aura", "auras", "aurez",
                                                  "auront", "aurait", "aurais", "auriez", "auraient", "ait", "aies", "aient",
                                                  "avoir", "ayant"]
    /// Entre « je » et « être », ces mots amènent quelqu'un ou quelque chose d'autre.
    private static let others: Set<String> = ["il", "elle", "on", "ils", "elles", "tu", "nous", "vous", "te", "t'", "lui", "leur", "que", "qu'",
                                              "qui", "quand", "si", "comme", "et", "mais", "ça", "cela", "la", "les", "une", "des", "ma", "mes",
                                              "ta", "tes", "sa", "ses", "notre", "nos", "votre", "vos", "cette", "ces", "le", "l'", "un", "mon"]
    /// « j'ai l'impression d'être seule » parle encore de « je ».
    private static let feelings: Set<String> = ["impression", "sentiment", "sensation", "chance", "habitude", "honneur", "certitude", "flemme",
                                                "droit", "plaisir", "espoir"]
    private static let sorry: Set<String> = ["désolé", "désolée", "navré", "navrée"]
    private static let opening: Set<String> = ["ravi", "ravie", "enchanté", "enchantée", "content", "contente", "heureux", "heureuse", "sûr",
                                               "sûre", "curieux", "curieuse", "déçu", "déçue", "étonné", "étonnée", "reconnaissant",
                                               "reconnaissante", "impatient", "impatiente", "fatigué", "fatiguée", "épuisé", "épuisée",
                                               "stressé", "stressée", "énervé", "énervée", "inquiet", "inquiète"]
    private static let greetings: Set<String> = ["oui", "non", "ah", "oh", "bon", "euh", "et", "mais", "ouais", "ok", "bonjour", "salut",
                                                 "coucou", "merci", "un", "peu", "vraiment"]

    mutating func read(at index: Int) {
        let token = tokens[index]
        guard token.isWord else { return }
        if Self.first.contains(token.text) || (token.text == "qui" && text(index - 1) == "moi") {
            guard isSpeaker(at: index) else { return }
            afterI(index + 1)
        } else if Self.asked.contains(token.text) {
            guard isSpeaker(at: index) else { return }
            agree(from: index + 1)
        } else if Self.me.contains(token.text) {
            guard isSpeaker(at: index) else { return }
            if Self.mine.contains(text(index + 1)) {
                agree(from: index + 2, reflexive: ["être", "étant"].contains(text(index + 1)))
            } else if Self.othersHave.contains(text(index + 1)) {
                afterMeHave(index)
            }
        } else if ["laisse-moi", "laissez-moi"].contains(token.text) {
            guard isSpeaker(at: index) else { return }
            agree(from: index + 1)
        } else if agreement == .masculine, ["nous", "on"].contains(token.text) {
            afterWe(index)
        } else if ["seul", "seule"].contains(token.text) {
            aloneAtTheEnd(index)
        } else if token.text == "étant" {
            beingFirst(index)
        } else if token.text == "pour", text(index + 1) == "être" {
            toBeSure(index)
        } else {
            alone(index)
        }
    }

    /// Ce qui suit « je » (ou « moi qui ») : être, un verbe proche, ou un infinitif plus loin (« je vais être prête »).
    private mutating func afterI(_ start: Int) {
        var index = start, reflexive = false, toSomeone = false
        while Self.clitics.contains(text(index)) {
            if Self.me.contains(text(index)) { reflexive = true }
            if ["lui", "leur", "vous", "te", "t'"].contains(text(index)) { toSomeone = true }
            index += 1
        }
        let verb = text(index)
        if Self.be.contains(verb) { return agree(from: index + 1, reflexive: reflexive) }
        if Self.become.contains(verb), !reflexive { return agree(from: index + 1) }
        if Self.feel.contains(verb), reflexive { return agree(from: index + 1) }
        if Self.have.contains(verb) {
            let next = skipAdverbs(from: index + 1)
            if text(next) == "été" { return agree(from: next + 1) }
            if text(next) == "l'", text(next + 1) == "air" { return agree(from: next + 2) }
        }
        // « je lui ai demandé d'être prête » parle d'elle.
        guard !toSomeone else { return }
        // « je me… » sans verbe connu : l'infinitif qui suit porte son propre « me ».
        for step in index..<(index + 8) {
            let feeling = ["l'", "le", "la"].contains(text(step)) && Self.feelings.contains(text(step + 1))
            guard isWord(step), !tokens[step].isCapital, feeling || !Self.others.contains(text(step)) else { return }
            if Self.infinitives.contains(text(step)) {
                // « m'être » se lit avec son « m' ».
                return Self.me.contains(text(step - 1)) ? () : agree(from: step + 1)
            }
        }
    }

    /// « ça m'a énervée », « ils m'ont prévenue », « ça m'a rendue folle ».
    private mutating func afterMeHave(_ index: Int) {
        let word = skipAdverbs(from: index + 2)
        guard isWord(word), !tokens[word].isCapital else { return }
        let said = text(word)
        let base = Words.masculine[said] ?? (said.hasSuffix("ée") ? String(said.dropLast()) : said)
        // « la lettre qu'il m'a laissée » s'accorde avec la lettre.
        let related = (max(0, index - 5)..<index).reversed().prefix { isWord($0) }.contains { ["que", "qu'", "laquelle", "quelle"].contains(text($0)) }
        // « m'a mise en copie », mais « ça m'a pris deux heures ».
        let placed = ["pris", "mis", "remis"].contains(base) && text(word + 1) == "en" && !Words.determiners.contains(text(word + 2))
        // Un homme n'écrit aucun féminin ici : « m' » est l'objet, ou le participe est invariable.
        let neverFeminine = agreement == .masculine && (base != said || Words.onlyMasculine[said] != nil)
        guard Words.direct.contains(base) || (!related && (["laissé", "rendu", "trouvé"].contains(base) || placed || neverFeminine)) else { return }
        agree(from: index + 2, reflexive: true)
    }

    /// Un groupe où se trouve un homme s'accorde au masculin : « on est arrivées », « nous sommes contentes ».
    private mutating func afterWe(_ index: Int) {
        guard isSpeaker(at: index) else { return }
        var verb = index + 1
        while ["ne", "n'", "nous", "s'", "y", "en"].contains(text(verb)) { verb += 1 }
        let verbs: Set<String> = text(index) == "on" ? ["est", "était", "sera", "serait"] : ["sommes", "étions", "serons", "serions"]
        guard verbs.contains(text(verb)) else { return }
        agree(from: verb + 1, plural: true)
    }

    /// « je l'ai fait toute seule », « je mange seule » : « je » est le sujet le plus proche, et rien d'autre n'est seul.
    private mutating func aloneAtTheEnd(_ index: Int) {
        let start = ["tout", "toute"].contains(text(index - 1)) ? index - 1 : index
        guard changes[index] == nil, !namesNext(index) else { return }
        for step in (max(0, start - 12)..<max(0, start)).reversed() {
            guard isWord(step), !tokens[step].isCapital || Self.first.contains(text(step)) else { return }
            if Self.first.contains(text(step)) {
                guard isSpeaker(at: step) else { return }
                return agree(from: start)
            }
            // « je le fais », « je vais le faire », mais « je garde le texte seul ».
            let object = ["le", "l'"].contains(text(step))
                && (Self.first.union(["ne", "n'"]).contains(text(step - 1)) || ["faire", "refaire", "finir", "gérer"].contains(text(step + 1)))
            if !object, Self.others.subtracting(["ça", "et", "mais"]).contains(text(step)) { return }
            // « je l'ai laissée toute seule » parle d'elle.
            if ["laiss", "trouv", "sent", "imagin", "vu", "voi", "cro", "sais", "savoir"].contains(where: text(step).hasPrefix) { return }
        }
    }

    /// « Étant fatiguée, je rentre ».
    private mutating func beingFirst(_ index: Int) {
        guard index == sentenceStart(of: index), text(index + 1) != "donné", text(index + 1) != "donnée", introducesI(index), isSpeaker(at: index) else { return }
        agree(from: index + 1)
    }

    /// La première virgule de la phrase amène « je ».
    private func introducesI(_ index: Int) -> Bool {
        guard let comma = (index..<sentenceEnd(of: index)).first(where: { text($0) == "," }) else { return false }
        return Self.first.contains(text(comma + 1))
    }

    /// « c'est juste pour être sûre ».
    private mutating func toBeSure(_ index: Int) {
        guard isSpeaker(at: index), ["sûr", "sûre", "certain", "certaine"].contains(text(skipAdverbs(from: index + 2))) else { return }
        let sentence = sentenceStart(of: index)
        let someone: Set<String> = ["elle", "elles", "tu", "te", "t'", "toi", "vous", "lui", "ils", "nous"]
        guard !(sentence..<index).contains(where: { someone.contains(text($0)) || ($0 > sentence && tokens[$0].isCapital) }) else { return }
        agree(from: index + 2)
    }

    /// Un mot posé seul, sans sujet : « Désolée du retard », « Contente de te voir ».
    private mutating func alone(_ index: Int) {
        let sorry = Self.sorry.contains(text(index))
        guard sorry || Self.opening.contains(text(index)), isSpeaker(at: index) else { return }
        let start = sentenceStart(of: index), end = sentenceEnd(of: index)
        // « Oui désolée », « pas trop contente » : rien d'autre avant.
        var before = index - 1
        while before >= start, Words.adverbs.contains(text(before)) || Self.greetings.contains(text(before)) || text(before).hasSuffix("ment") { before -= 1 }
        // Puce ou guillemet en tête de ligne.
        if (start..<max(start, before + 1)).allSatisfy({ ["-", "–", "•", "*", "«", "“", "\""].contains(text($0)) }) { before = start - 1 }
        if sorry {
            // « je ne peux pas venir, désolée », mais « elle était là, désolée ».
            guard before < start || !isWord(before), !(start..<index).contains(where: { ["elle", "elles"].contains(text($0)) }) else { return }
        } else {
            guard before < start, text(end) != "?" else { return }
            // « Contente de son achat, elle repart » : le sujet arrive après.
            if let comma = (index..<end).first(where: { text($0) == "," }), comma + 1 < end,
               ["elle", "ma", "la", "sa", "cette"].contains(text(comma + 1)) || tokens[comma + 1].isCapital { return }
            let links = ["de", "d'", "que", "qu'", "pour"].contains(text(index + 1))
            let whole = !isWord(index + 1) && (text(index + 1) != "," || text(index).hasPrefix("enchanté"))
            guard links || whole || introducesI(index) else { return }
        }
        agree(from: index, single: true)
    }

    // MARK: - Accord

    /// Accorde les mots qui parlent de la personne à partir de `start` : adverbes passés, puis un mot, puis ceux qui lui sont
    /// joints (« fatiguée et énervée », « rentrée épuisée », « contente d'être venue »).
    private mutating func agree(from start: Int, reflexive: Bool = false, plural: Bool = false, single: Bool = false) {
        var index = start, joined = false, linked = false
        while true {
            let first = index
            index = skipAdverbs(from: index)
            // « je ne me sens pas bien, un peu fatiguée ».
            if text(index) == ",", index > first, !joined {
                (joined, linked, index) = (true, false, index + 1)
                continue
            }
            // « en train de devenir folle ».
            if Self.infinitives.contains(text(index)) { index = skipAdverbs(from: index + 1) }
            // « la seule », « la plus contente ».
            var article: Int?
            if ["la", "le"].contains(text(index)), !joined, !plural {
                article = index
                index += ["plus", "moins"].contains(text(index + 1)) ? 2 : 1
                guard index == article! + 2 || Self.ranks.contains(text(index)) else { return }
            }
            var adverb: Int?
            if ["tout", "toute", "toutes"].contains(text(index)) {
                adverb = index
                index += 1
            }
            guard isWord(index), !text(index).hasSuffix("'"), (single && index == start) || !tokens[index].isCapital else { return }
            let word = text(index)
            if joined, Words.alsoNouns.contains(word) || hasObject(after: index) { return }
            // « nulle part », « partie prenante ».
            if ["part", "prenante", "prenant", "intégrante"].contains(text(index + 1)) { return }
            if Words.beforeNoun.contains(word) || linked || article != nil, namesNext(index) { return }
            if agreement == .feminine, reflexive, !joined, !linked,
               Words.invariableReflexive.contains(word) || text(index + 1) == "compte" || hasObject(after: index) { return }
            switch form(word, plural: plural) {
            case .unknown: return
            case .changed(let agreed): write(agreed, at: index)
            case .right: break
            }
            if let adverb { agreeAll(adverb, before: index) }
            if let article { write(agreement == .masculine ? "le" : "la", at: article) }
            // « le premier informé ».
            if article != nil, isWord(index + 1), form(text(index + 1), plural: false) != .unknown {
                (index, linked) = (index + 1, true)
                continue
            }
            guard let next = following(index, plural: plural) else { return }
            (index, joined, linked) = next
        }
    }

    private static let ranks: Set<String> = ["seul", "seule", "premier", "première", "dernier", "dernière", "meilleur", "meilleure"]

    /// Où reprendre après un mot accordé : « contente d'être… », « fatiguée et… », « rentrée… », « absente lundi et… ».
    private func following(_ index: Int, plural: Bool) -> (index: Int, joined: Bool, linked: Bool)? {
        var next = index + 1
        let infinitive = ["d'", "de", "à"].contains(text(next)) ? next + 1 : next
        if Self.infinitives.contains(text(infinitive)) { return (infinitive + 1, false, false) }
        if text(infinitive) == "avoir", text(infinitive + 1) == "été" { return (infinitive + 2, false, false) }
        if text(next) == "," { next += 1 }
        if Words.coordinators.contains(text(next)) { next += 1 }
        if next > index + 1 { return (next, true, false) }
        let word = text(index)
        if Words.linking.contains(plural && word.hasSuffix("s") ? String(word.dropLast()) : word) { return (next, false, true) }
        for step in next..<(next + 5) {
            guard isWord(step), !tokens[step].isCapital, !Self.others.subtracting(["et", "mais"]).contains(text(step)) else { return nil }
            if Words.coordinators.contains(text(step)) {
                let other = skipAdverbs(from: step + 1)
                return isWord(other) && !namesNext(other) ? (step + 1, true, false) : nil
            }
            // « contente de la page relue et validée » : un autre mot s'accorde déjà ici.
            if form(text(step), plural: false) != .unknown { return nil }
        }
        return nil
    }

    /// Le mot suivant est sans doute le nom que cet adjectif décrit : « première année », « grande fan ».
    private func namesNext(_ index: Int) -> Bool {
        let next = text(index + 1)
        guard isWord(index + 1), !Words.followers.contains(next), !Words.adverbs.contains(next), !Words.days.contains(next), !next.hasSuffix("ment") else { return false }
        return form(next, plural: false) == .unknown || Words.alsoNouns.contains(next)
    }

    private func form(_ word: String, plural: Bool) -> Words.Form {
        if agreement == .masculine, let fixed = Words.onlyMasculine[word] { return .changed(fixed) }
        guard plural, word.hasSuffix("s"), Words.feminine[word] == nil else { return Words.form(word, agreement) }
        let single = Words.form(String(word.dropLast()), agreement)
        guard case .changed(let agreed) = single else { return single }
        return .changed(agreed.hasSuffix("s") || agreed.hasSuffix("x") ? agreed : agreed + (agreed.hasSuffix("eau") ? "x" : "s"))
    }

    /// « toute seule » → « tout seul » ; « tout seul » → « toute seule », mais « tout émue ».
    private mutating func agreeAll(_ adverb: Int, before word: Int) {
        guard text(adverb) != "toutes" else { return agreement == .masculine ? write("tous", at: adverb) : () }
        let next = changes[word] ?? text(word)
        let vowel = next.first.map { "aâeéèêiîoôuhy".contains($0) } ?? true
        let agreed = agreement == .masculine || vowel ? "tout" : "toute"
        if agreed != text(adverb) { write(agreed, at: adverb) }
    }

    private mutating func write(_ word: String, at index: Int) {
        changes[index] = tokens[index].isCapital ? word.prefix(1).uppercased() + word.dropFirst() : word
    }

    /// Le participe est suivi de son complément d'objet : « lavé les mains », mais pas « appelée ce matin ».
    private func hasObject(after index: Int) -> Bool {
        guard Words.determiners.contains(text(index + 1)) else { return false }
        return !(index + 2...index + 3).contains { Words.times.contains(text($0)) }
    }

    private func skipAdverbs(from start: Int) -> Int {
        var index = start
        while isWord(index) {
            if let phrase = Words.phrases.first(where: { phrase in phrase.indices.allSatisfy { text(index + $0) == phrase[$0] } }) {
                index += phrase.count
            } else if Words.adverbs.contains(text(index)) || (text(index).hasSuffix("ment") && text(index).count > 6) {
                index += 1
            } else { break }
        }
        return index
    }

    // MARK: - Qui parle

    private static let sentenceEnds: Set<String> = [".", "!", "?", "…"]

    private func sentenceStart(of index: Int) -> Int {
        var start = index
        while start > 0, !tokens[start].startsLine, !Self.sentenceEnds.contains(text(start - 1)) { start -= 1 }
        return start
    }

    private func sentenceEnd(of index: Int) -> Int {
        (index + 1..<max(tokens.count, index + 1)).first { Self.sentenceEnds.contains(text($0)) || tokens[$0].startsLine } ?? tokens.count
    }

    private static let sayings: Set<String> = ["dit", "disait", "répond", "répondu", "répondait", "écrit", "crié", "avoué", "répété", "lancé", "expliqué",
                                               "chuchoté", "murmuré", "hurlé", "dis", "disent", "dire", "ajouté"]

    /// Faux dans des paroles rapportées : « elle m'a dit : je suis fatiguée », ou entre guillemets sans « j'ai dit » devant.
    private func isSpeaker(at index: Int) -> Bool {
        if let speaker = whoSaid(before: index) { return speaker }
        guard let open = quotes[index] else { return true }
        return whoSaid(before: open) ?? false
    }

    /// Vrai si « j'ai dit » précède, faux si c'est quelqu'un d'autre, nil si rien n'annonce des paroles.
    private func whoSaid(before index: Int) -> Bool? {
        var verb = index - 1
        while verb >= 0, [":", ",", "«", "“", "\""].contains(text(verb)) || Words.adverbs.contains(text(verb)) { verb -= 1 }
        guard verb >= 0, Self.sayings.contains(text(verb)) else { return nil }
        for step in (max(0, verb - 5)..<verb).reversed() {
            guard isWord(step) else { break }
            if Self.first.contains(text(step)) { return true }
        }
        return false
    }
}
