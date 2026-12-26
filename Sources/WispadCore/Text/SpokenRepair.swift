import Foundation

/// Autocorrection dite à voix haute : « on se voit mardi, non, mercredi » → « on se voit mercredi ». Seulement entre deux jours,
/// deux heures, deux nombres ou deux noms du dictionnaire, autour d'une marque claire ; dans le doute, rien ne change.
enum SpokenRepair {
    static func apply(_ text: String, dictionary: [String], english: Bool) -> String {
        // Les noms ne servent qu'autour d'une marque.
        lazy var names = dictionary.map { SpokenForm($0).tokens.map(\.key) }.filter { !$0.isEmpty }
        var current = text
        // « Mardi, non, mercredi, non, jeudi » : la reprise suivante part du résultat. Chaque tour retire une marque au moins.
        while true {
            let edits = repairs(in: SpokenText(current, english: english)) { names }
            guard !edits.isEmpty else { return current }
            let output = NSMutableString(string: current)
            for edit in edits.reversed() { output.replaceCharacters(in: edit.range, with: edit.text) }
            current = output as String
        }
    }

    /// Mot qui peut ouvrir un morceau repris, nombre mis à part.
    static func opensItem(_ key: String) -> Bool { days.contains(key) || prefixes.contains(key) || ["midi", "minuit", "noon", "midnight"].contains(key) }

    private enum Kind { case day, hour, number, code, name, score }

    private struct Item {
        var kind: Kind
        var tokens: Range<Int>
        /// Mots qui suivent un nombre : « 20 euros », « douze chaises ».
        var noun: Range<Int>
        /// « mardi matin », « 8 heures du matin ».
        var hasTail = false
    }

    private struct Edit {
        var range: NSRange
        var text: String
    }

    /// Reprises qui ne se touchent pas, dans l'ordre du texte.
    private static func repairs(in spoken: SpokenText, names: () -> [[String]]) -> [Edit] {
        var edits: [Edit] = [], index = 0
        while index + 1 < spoken.count {
            index += 1
            guard let marker = marker(at: index, in: spoken) else { continue }
            // « Tu veux que je vienne lundi, ou plutôt mardi ? » : la question propose les deux.
            if ["ou", "or"].contains(spoken.key(index)), asks(from: index, in: spoken) { continue }
            // « 3 à 1, pardon, 3 à 2 » : le score entier, sinon son dernier nombre.
            for old in items(endingAt: index, in: spoken, names: names()) where !isListed(old, in: spoken) && !isNegated(old, in: spoken) {
                var start = old.tokens.lowerBound, next = marker.end
                // « de huit heures, pardon, de neuf heures » : la préposition reprise part avec l'ancien morceau.
                if spoken.follows(start), prefixes.contains(spoken.key(start - 1)), spoken.key(next) == spoken.key(start - 1), spoken.follows(next + 1) {
                    start -= 1
                    next += 1
                }
                guard next < spoken.count, let new = items(at: next, in: spoken, names: names()).first(where: { $0.kind == old.kind }), !opensClause(new.tokens.upperBound, in: spoken),
                      let edit = replacing(old, from: start, by: new, keeping: marker.end, isWeak: marker.isWeak, in: spoken),
                      edit.range.location >= edits.last.map({ NSMaxRange($0.range) }) ?? 0 else { continue }
                edits.append(edit)
                // Une marque juste après reprend le nouveau morceau : au tour suivant.
                index = new.tokens.upperBound
                break
            }
        }
        return edits
    }

    private static func asks(from index: Int, in spoken: SpokenText) -> Bool {
        (index + 1...spoken.count).map(spoken.gap).first { $0.contains { ".?!…\n".contains($0) } }?.contains("?") == true
    }

    /// « Demain, désolée, aujourd'hui je suis débordée », « Monday, sorry, Tuesday doesn't work » : une autre phrase, pas une reprise.
    private static func opensClause(_ index: Int, in spoken: SpokenText) -> Bool {
        spoken.follows(index) && (FidelityGuard.subjectPronouns.contains(spoken.key(index)) || clauses.contains(spoken.key(index)))
    }
    private static let clauses: Set<String> = ["ce", "ca", "is", "does", "do", "will", "works", "would", "was", "it", "that"]

    /// Du début de l'ancien morceau à la fin du nouveau ; nil quand les deux ne se répondent pas.
    private static func replacing(_ old: Item, from start: Int, by new: Item, keeping kept: Int, isWeak: Bool, in spoken: SpokenText) -> Edit? {
        let isCapital = spoken.text(start).first?.isUppercase == true && old.kind != .name && old.kind != .day || spoken.start(start) == 0
        func edit(_ text: String, to end: Int) -> Edit {
            Edit(range: NSRange(location: spoken.start(start), length: end - spoken.start(start)), text: isCapital ? text.capitalizedStart : text)
        }
        let end = spoken.end(new.tokens.upperBound - 1), taken = edit(spoken.substring(spoken.start(kept), end), to: end)
        let closes = !spoken.follows(new.tokens.upperBound)
        switch old.kind {
        case .day, .hour:
            // « mardi matin, non, mercredi » : le matin reste-t-il ?
            return old.hasTail && !new.hasTail ? nil : taken
        case .name, .code, .score:
            return taken
        case .number:
            let number = new.tokens.lowerBound
            if old.noun.isEmpty {
                // « à l'étape trois, enfin, quatre jours plus tard » : « enfin » seul demande un nombre seul.
                return isWeak && !closesAfterNumber(number, in: spoken) ? nil : taken
            }
            if old.noun.count <= new.noun.count, old.noun.map(spoken.key) == new.noun.prefix(old.noun.count).map(spoken.key) { return taken }
            guard closesAfterNumber(number, in: spoken), closes || new.noun.isEmpty else { return nil }
            // « douze chaises, non, quatorze » → « quatorze chaises ».
            return edit(spoken.substring(spoken.start(kept), spoken.end(number)) + spoken.substring(spoken.end(old.tokens.lowerBound), spoken.end(old.noun.upperBound - 1)),
                        to: spoken.end(number))
        }
    }

    private static func closesAfterNumber(_ index: Int, in spoken: SpokenText) -> Bool { !spoken.follows(index + 1) }

    // MARK: Marque

    /// Fin de la marque qui commence à `index`. « Non » et « enfin » seuls ont aussi un autre sens : une virgule les entoure.
    private static func marker(at index: Int, in spoken: SpokenText) -> (end: Int, isWeak: Bool)? {
        let gap = spoken.gap(index)
        // Le point de « 9 a.m. » n'arrête pas la phrase.
        guard isPause(["am", "pm"].contains(spoken.key(index - 1)) ? String(gap.drop { $0 == "." }) : gap) else { return nil }
        var end = index, words: [String] = []
        while end < spoken.count {
            guard let phrase = phrases.first(where: { phrase in
                end + phrase.count <= spoken.count && spoken.tokens[end..<(end + phrase.count)].map(\.key) == phrase
                    && ((end + 1)..<(end + phrase.count)).allSatisfy(spoken.follows)
            }), end == index || spoken.follows(end) || isPause(spoken.gap(end)) else { break }
            words += phrase
            end += phrase.count
        }
        guard end > index, end < spoken.count, !words.allSatisfy(openers.contains) else { return nil }
        let isSingle = words.count == 1 && weak.contains(words[0])
        guard isPause(spoken.gap(end)) || (!isSingle && spoken.follows(end)) else { return nil }
        return (end, words == ["enfin"] || words == ["actually"])
    }

    /// Une virgule, un tiret ou des points de suspension : la même phrase continue.
    private static func isPause(_ gap: String) -> Bool {
        gap.contains { ",…–—".contains($0) } && !gap.contains { ".?!;:\n«»“”\"()".contains($0) }
    }

    private static let phrases: [[String]] = [
        "je veux dire", "je voulais dire", "ou plutot", "excuse moi", "excusez moi", "i mean", "or rather", "make that",
        "non", "pardon", "enfin", "desole", "desolee", "ah", "oh", "attends", "plutot", "no", "sorry", "wait", "actually",
    ].map { $0.split(separator: " ").map(String.init) }
    private static let weak: Set<String> = ["non", "enfin", "no", "actually", "wait", "attends"]
    /// Ouvrent une marque sans en être une.
    private static let openers: Set<String> = ["ah", "oh", "plutot"]

    // MARK: Morceaux

    /// Le plus long morceau qui finit là : « 8h15 », pas « 15 » ; un score a aussi son dernier nombre.
    private static func items(endingAt end: Int, in spoken: SpokenText, names: [[String]]) -> [Item] {
        var start = end - 1, found: [Item] = []
        while start > 0, end - start < 10, spoken.follows(start) { start -= 1 }
        for index in start..<end {
            guard let item = items(at: index, in: spoken, names: names, before: end).first(where: { $0.tokens.upperBound == end }) else { continue }
            // « deux trois personnes, non, quatre » : on ne sait pas ce qui est repris.
            if spoken.tokens[index].isNumber, spoken.follows(index), spoken.tokens[index - 1].isNumber { return found }
            found.append(item)
            if item.kind != .score { return found }
        }
        return found
    }

    private static func items(at start: Int, in spoken: SpokenText, names: [[String]], before limit: Int? = nil) -> [Item] {
        guard start < spoken.count else { return [] }
        let limit = limit ?? spoken.count
        var found: [Item] = []
        /// Jeton qui suit dans la même coulée.
        func key(_ index: Int) -> String { index < limit && spoken.follows(index) ? spoken.key(index) : "" }
        func add(_ kind: Kind, to end: Int, noun: Range<Int>? = nil, hasTail: Bool = false) {
            found.append(Item(kind: kind, tokens: start..<end, noun: noun ?? end..<end, hasTail: hasTail))
        }
        for name in names where start + name.count <= limit && spoken.tokens[start..<(start + name.count)].map(\.key) == name
            && ((start + 1)..<(start + name.count)).allSatisfy(spoken.follows) { add(.name, to: start + name.count) }
        let first = spoken.key(start)
        let dayEnd = days.contains(first) ? start + 1 : [["aujourd", "hui"], ["apres", "demain"]].contains([first, key(start + 1)]) ? start + 2 : nil
        if let dayEnd {
            var end = dayEnd
            if parts.contains(key(end)) { end += 1 } else if key(end) == "apres", key(end + 1) == "midi" { end += 2 }
            add(.day, to: end, hasTail: end > dayEnd)
        }
        // « ce soir, non, demain soir ».
        if ["ce", "cet", "cette"].contains(first), ["matin", "soir", "midi", "nuit", "semaine"].contains(key(start + 1)) { add(.day, to: start + 2) }
        if ["midi", "minuit", "noon", "midnight"].contains(first) { add(.hour, to: start + 1) }
        if spoken.tokens[start].isNumber || first == "1", ["a", "to"].contains(key(start + 1)), start + 2 < limit, spoken.follows(start + 2), spoken.tokens[start + 2].isNumber || spoken.key(start + 2) == "1",
           start + 3 >= limit || !spoken.follows(start + 3) { add(.score, to: start + 3) }
        guard spoken.tokens[start].isNumber else { return found }
        // « quatre deux sept, non pardon, quatre deux neuf un » : un code se reprend en entier.
        var run = start + 1
        while run < limit, spoken.follows(run), spoken.tokens[run].isNumber || spoken.key(run) == "1" { run += 1 }
        if run - start > 1 { add(.code, to: run); return found }
        if ["h", "am", "pm"].contains(key(start + 1)) {
            var end = start + 2
            if end < limit, spoken.follows(end), spoken.tokens[end].isNumber { end += 1 }
            if ["am", "pm"].contains(key(end)) { end += 1 }
            let hourEnd = end
            if ["du", "de"].contains(key(end)), let last = [end + 1, end + 2].first(where: { parts.contains(key($0)) || key($0) == "midi" }) { end = last + 1 }
            add(.hour, to: end, hasTail: end > hourEnd)
            return found
        }
        // Le nombre seul, puis avec un ou deux mots de nom.
        for size in 0...2 {
            let end = start + 1 + size
            guard end <= limit, size == 0 || !key(end - 1).isEmpty && !spoken.tokens[end - 1].isNumber && !joints.contains(key(end - 1)) else { break }
            found.insert(Item(kind: .number, tokens: start..<end, noun: (start + 1)..<end), at: 0)
        }
        return found
    }

    /// « lundi, mardi, non, mercredi », « lundi ou mardi, non, mercredi » : on ne sait pas ce qui est repris.
    private static func isListed(_ item: Item, in spoken: SpokenText) -> Bool {
        let start = item.tokens.lowerBound
        guard start > 0 else { return false }
        let previous = prefixes.contains(spoken.key(start - 1)) && spoken.follows(start) ? start - 1 : start
        guard previous > 0 else { return false }
        if joints.contains(spoken.key(previous - 1)) { return true }
        guard !spoken.follows(previous), isPause(spoken.gap(previous)) else { return false }
        return days.contains(spoken.key(previous - 1)) && item.kind == .day || spoken.tokens[previous - 1].isNumber && item.kind == .number
    }

    /// « Pas mardi, non, mercredi » : la négation ne porte plus sur la reprise.
    private static func isNegated(_ item: Item, in spoken: SpokenText) -> Bool {
        var index = item.tokens.lowerBound
        while index > 0, item.tokens.lowerBound - index < 6, spoken.follows(index) {
            index -= 1
            if negations.contains(spoken.key(index)) { return true }
        }
        return false
    }

    private static let days: Set<String> = [
        "lundi", "mardi", "mercredi", "jeudi", "vendredi", "samedi", "dimanche", "demain", "hier",
        "monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday", "tomorrow", "today", "yesterday",
    ]
    private static let parts: Set<String> = ["matin", "midi", "soir", "prochain", "dernier", "morning", "afternoon", "evening", "night"]
    private static let prefixes: Set<String> = [
        "a", "au", "aux", "le", "la", "les", "de", "du", "des", "pour", "chez", "vers", "avec", "avant", "apres", "dans", "depuis", "on", "at", "the",
        "to", "for", "by", "from", "with", "until", "in",
    ]
    private static let joints: Set<String> = ["et", "ou", "and", "or", "ni", "pas", "a", "au", "to", "sur"]
    private static let negations: Set<String> = ["pas", "jamais", "ni", "plus", "sans", "not", "never", "nor", "without"]
}
