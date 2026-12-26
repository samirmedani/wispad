import Foundation

/// Ponctuation dite à voix haute, écrite à sa place : « merci virgule à demain » → « merci, à demain ». Un signe dont on parle
/// (« il manque une virgule », « va à la ligne après le titre ») reste un mot, et une commande incertaine aussi.
enum DictatedPunctuation {
    /// `lines` : « à la ligne » et « nouveau paragraphe » coupent le texte (Réglages › Structurer les listes).
    static func apply(_ text: String, english: Bool, lines: Bool) -> String {
        let spoken = SpokenText(text, english: english)
        guard spoken.count > 1, !DictationStructure.mentionsCommands(text) else { return text }
        let hits = commands(in: spoken, lines: lines)
        return hits.isEmpty ? text : write(hits, in: spoken, english: english)
    }

    private enum Kind { case mark, line, opening, closing }

    private struct Hit {
        var tokens: Range<Int>
        var mark: String
        var kind: Kind
        /// Dite sans ambiguïté : la personne dicte sa ponctuation, et un « point » voisin en est une aussi.
        var isSure: Bool
    }

    // MARK: Reconnaître

    private static let table: [(tokens: [String], mark: String, kind: Kind, isSure: Bool)] = {
        func entries(_ list: [(phrase: String, mark: String)], _ kind: (String) -> Kind) -> [(tokens: [String], mark: String, kind: Kind, isSure: Bool)] {
            // « point final » et « point barre » concluent une phrase sans la ponctuer.
            list.filter { $0.phrase != "point final" }.map {
                (SpokenForm($0.phrase).tokens.map(\.key), $0.mark, kind($0.mark), !unsure.contains($0.phrase))
            }
        }
        // « entre parenthèses … ferme la parenthèse » : sans la fin, les mots restent.
        let halves = [("entre parenthèses", "("), ("entre guillemets", "«")]
        return (entries(halves) { _ in .opening } + entries(SpokenPunctuation.marks) { _ in .mark } + entries(SpokenPunctuation.breaks) { _ in .line }
                + entries(SpokenPunctuation.pairs) { "«“([{".contains($0) ? .opening : .closing })
            .sorted { $0.tokens.count > $1.tokens.count }
    }()
    /// Mots qui veulent dire autre chose bien plus souvent.
    private static let unsure: Set<String> = ["point", "deux points", "trois points", "period", "full stop", "colon"]

    private static func commands(in spoken: SpokenText, lines: Bool) -> [Hit] {
        var hits: [Hit] = [], index = 0, named = -1, breaksLines = false
        while index < spoken.count {
            guard let entry = table.first(where: { matches($0.tokens, at: index, in: spoken) }) else { index += 1; continue }
            let hit = Hit(tokens: index..<(index + entry.tokens.count), mark: entry.mark, kind: entry.kind, isSure: entry.isSure)
            index = hit.tokens.upperBound
            // « tu mets un point à la ligne » : la phrase parle des deux.
            let isMentioned = hit.tokens.lowerBound == named && spoken.follows(named) || isQuoted(hit, in: spoken) || isNamed(hit, in: spoken)
            if isMentioned { named = index } else if hit.kind != .line || lines { hits.append(hit) } else { breaksLines = true }
        }
        hits = pairing(hits)
        let dictates = breaksLines || hits.contains(where: \.isSure)
        for position in hits.indices.reversed() where !hits[position].isSure {
            let next = hits.indices.contains(position + 1) ? hits[position + 1] : nil
            if !isCertain(hits[position], next: next, dictates: dictates, in: spoken) { hits.remove(at: position) }
        }
        return hits.filter { !isAtEdge($0, after: hits, in: spoken) }
    }

    private static func matches(_ keys: [String], at index: Int, in spoken: SpokenText) -> Bool {
        guard index + keys.count <= spoken.count, spoken.tokens[index..<(index + keys.count)].map(\.key) == keys else { return false }
        return keys.count == 1 || ((index + 1)..<(index + keys.count)).allSatisfy(spoken.follows)
    }

    /// « la commande « à la ligne » » : le mot est cité.
    private static func isQuoted(_ hit: Hit, in spoken: SpokenText) -> Bool {
        spoken.gap(hit.tokens.lowerBound).contains { "«“\"".contains($0) } && spoken.gap(hit.tokens.upperBound).contains { "»”\"".contains($0) }
    }

    /// La phrase parle du signe au lieu de le dicter.
    private static func isNamed(_ hit: Hit, in spoken: SpokenText) -> Bool {
        let first = hit.tokens.lowerBound, end = hit.tokens.upperBound
        let previous = spoken.follows(first) ? spoken.key(first - 1) : "", next = spoken.follows(end) ? spoken.key(end) : ""
        if hit.kind != .line, SpokenText.determiners.contains(previous) || describing.contains(previous) { return true }
        switch hit.kind {
        case .line:
            if beforeLine.contains(previous) || SpokenText.determiners.contains(previous) || FidelityGuard.subjectPronouns.contains(previous) { return true }
            // « à la ligne 42 » est une place, « à la ligne deuxième étape » et « à la ligne cinq œufs » des commandes.
            return afterLine.contains(next) || !next.isEmpty && next.allSatisfy(\.isNumber) && !countsThings(end, in: spoken)
        case .mark:
            // « deux virgule cinq » est un nombre, « il n'est point venu » une négation.
            if spoken.isDecimal(at: first, english: false) { return true }
            return next == "flottante" || next == "flottant"
        case .opening, .closing:
            return beforeInfinitive.contains(previous)
        }
    }

    /// Un nombre suivi d'une unité ou d'un nom au pluriel : « cinq œufs », « 200 g », « une baguette ».
    private static func countsThings(_ index: Int, in spoken: SpokenText) -> Bool {
        guard spoken.follows(index + 1) else { return false }
        let noun = spoken.key(index + 1), isPlural = "sx".contains(noun.last ?? " ") && noun.count > 3 || ["people", "children", "more"].contains(noun)
        if MeaningGuard.units.contains(noun) { return true }
        if !spoken.tokens[index].isNumber {
            // « à la ligne un remplace le titre » : un ordre a son complément, un nom le sien (« un kilo de tomates »).
            let after = spoken.follows(index + 2) ? spoken.key(index + 2) : ""
            return !MeaningGuard.light.contains(noun) && (spoken.text(index).lowercased() != "un" || after == "de" || !SpokenText.determiners.contains(after))
        }
        return isPlural && (Int(spoken.key(index)) ?? 100) < 20 && !MeaningGuard.light.contains(noun) && !imperatives.contains(noun)
    }

    /// « Point », « deux points », « period » : seulement là où rien d'autre n'a de sens.
    private static func isCertain(_ hit: Hit, next: Hit?, dictates: Bool, in spoken: SpokenText) -> Bool {
        let first = hit.tokens.lowerBound, end = hit.tokens.upperBound
        let nextKey = spoken.follows(end) ? spoken.key(end) : ""
        guard !(hit.tokens.count == 1 && spoken.follows(first) && spoken.tokens[first - 1].isNumber), !afterPoint.contains(nextKey) else { return false }
        // « Il n'en veut point. »
        if spoken.key(first) == "point", spoken.substring(spoken.end(max(-1, first - 6)), spoken.start(first)).range(of: #"\b[nN](?:e\s|['’])"#, options: .regularExpression) != nil {
            return false
        }
        if let next, next.tokens.lowerBound == end { return true }
        if dictates { return hit.mark != "…" || nextKey.isEmpty }
        // Seule commande de la dictée : en fin de texte, loin d'un article (« c'est un très bon point »).
        guard end == spoken.count, hit.mark == ".", spoken.follows(first) else { return false }
        return !((max(0, first - 4)..<first).contains { SpokenText.determiners.contains(spoken.key($0)) })
    }

    /// Guillemets et parenthèses : ouverts puis fermés, sinon les mots restent.
    private static func pairing(_ hits: [Hit]) -> [Hit] {
        var kept = hits, opened: Int?
        var lonely = Set<Int>()
        for (index, hit) in hits.enumerated() {
            if hit.kind == .opening {
                if let opened { lonely.insert(opened) }
                opened = index
            } else if hit.kind == .closing {
                if let start = opened, closing[hits[start].mark] == hit.mark { opened = nil } else { lonely.insert(index) }
            }
        }
        if let opened { lonely.insert(opened) }
        for index in lonely.sorted().reversed() { kept.remove(at: index) }
        return kept
    }

    /// Au bord du texte, un retour à la ligne ne sépare rien ; à la fin, il compte s'il suit une ponctuation (« … point à la ligne »).
    private static func isAtEdge(_ hit: Hit, after hits: [Hit], in spoken: SpokenText) -> Bool {
        if hit.tokens.lowerBound == 0 { return hit.kind != .opening }
        guard hit.kind == .line, hit.tokens.upperBound == spoken.count else { return false }
        return spoken.follows(hit.tokens.lowerBound) && !hits.contains { $0.tokens.upperBound == hit.tokens.lowerBound }
    }

    // MARK: Écrire

    private static func write(_ hits: [Hit], in spoken: SpokenText, english: Bool) -> String {
        var output = "", cursor = 0, capital = false
        func copy(to end: Int) {
            guard end > cursor else { return }
            let piece = spoken.substring(cursor, end)
            output += capital ? piece.capitalizedStart : piece
            capital = false
            cursor = end
        }
        func trimEnd(_ characters: String) { while let last = output.last, characters.contains(last) { output.removeLast() } }
        for hit in hits {
            let before = spoken.gap(hit.tokens.lowerBound), after = spoken.gap(hit.tokens.upperBound)
            copy(to: spoken.end(hit.tokens.lowerBound - 1))
            let isLast = hit.tokens.upperBound == spoken.count
            switch hit.kind {
            case .mark:
                // La ponctuation que la transcription avait posée autour de la commande s'efface devant elle.
                output += before.filter { "»”\")]}?!…".contains($0) }
                trimEnd(" \u{00A0}\u{202F},;:.")
                let closes = output.last.map { "?!…".contains($0) } ?? false
                if !closes { output += (!english && "?!;:".contains(hit.mark) ? " " : "") + hit.mark }
                output += after.contains(where: \.isNewline) ? after.filter(\.isNewline) : isLast ? "" : " "
                capital = ".?!…".contains(hit.mark)
            case .line:
                output += before.filter { !$0.isWhitespace }
                trimEnd(" \n")
                output += hit.mark
                capital = true
            case .opening:
                output += before.filter { !",; ".contains($0) }
                if let last = output.last, !last.isWhitespace, !"(«“[{".contains(last) { output += " " }
                output += hit.mark + (hit.mark == "«" ? " " : "")
            case .closing:
                trimEnd(" ,")
                output += (hit.mark == "»" ? " " : "") + hit.mark
                output += isLast ? after : after.contains(where: { !$0.isWhitespace }) ? after : " "
            }
            cursor = spoken.start(hit.tokens.upperBound)
        }
        copy(to: spoken.source.length)
        return output
    }

    // MARK: Entourage

    private static let closing = ["«": "»", "“": "”", "(": ")", "[": "]", "{": "}"]
    private static func words(_ text: String) -> Set<String> { Set(text.split(whereSeparator: \.isWhitespace).map(String.init)) }
    /// Avant un signe dont on parle : « sans virgule », « mets un gros point », « comme point de départ ».
    private static let describing = words("""
        sans avec par en comme d a pas ne mets mettre mettez met ajoute ajouter ajoutez manque enleve enlever remplace remplacer retire retirer \
        petit petite gros grosse bon bonne premier premiere 1e 2e 3e 4e 5e dernier derniere autre seul seule meme double simple rond mi certain tout \
        mot signe with without of for in at by from add put use remove missing last first next long short good bad single
        """)
    private static let beforeLine = words("""
        va vas vais vont aller allez allons reviens revient revenir revenez retourne retourner retournez passe passer passez mets met mettre mettez \
        ecris ecrit ecrire ecrivez saute sauter retour renvoi peche pecher pechait pecheur paye payer paie pige pas jamais sans un et ou jusque \
        start starts add insert create a on in to
        """)
    private static let afterLine = words("""
        de du des suivante precedente pres numero qui que ou est etait sera sont a entre apres avant pour of in for is was that which between after \
        before number item
        """)
    /// « à la ligne 5 mets une virgule » : un ordre, pas un pluriel.
    private static let imperatives = words("mets remets fais refais prends ecris reecris lis relis dis vois ouvres vas viens is was has does")
    private static let beforeInfinitive = words("faut falloir pour dois doit devez peux peut pouvez vais va oublie veux d to")
    private static let afterPoint = words("""
        de du des d com fr org net io app dev ai eu be ch ts tsx js jsx swift json md html css py txt pdf csv barre final mort faible fort commun \
        important essentiel cle positif negatif culminant zero numero of and sur
        """)
}
