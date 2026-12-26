import Foundation

/// Ponctuation dite à voix haute, écrite à sa place : « merci virgule à demain » → « merci, à demain ». Un signe dont on parle
/// (« il manque une virgule », « va à la ligne après le titre ») reste un mot, et une commande incertaine aussi.
enum DictatedPunctuation {
    /// `lines` : « à la ligne » et « nouveau paragraphe » coupent le texte (Réglages › Structurer les listes).
    static func apply(_ text: String, english: Bool, lines: Bool) -> String {
        let spoken = SpokenText(text, english: english)
        guard spoken.count > 1, !DictationStructure.mentionsCommands(text) else { return text }
        let hits = commands(in: spoken, english: english, lines: lines)
        return hits.isEmpty ? text : write(hits, in: spoken, english: english)
    }

    private enum Kind { case mark, line, bullet, opening, closing }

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

    private static func commands(in spoken: SpokenText, english: Bool, lines: Bool) -> [Hit] {
        var hits: [Hit] = [], index = 0, named = -1, breaksLines = false
        while index < spoken.count {
            if lines, let length = bullet(at: index, after: hits.last, in: spoken) {
                hits.append(Hit(tokens: index..<(index + length), mark: "- ", kind: .bullet, isSure: true))
                index += length
                continue
            }
            guard let entry = table.first(where: { matches($0.tokens, at: index, in: spoken) }), !isForeign(entry.tokens, english: english) else { index += 1; continue }
            let hit = Hit(tokens: index..<(index + entry.tokens.count), mark: entry.mark, kind: entry.kind, isSure: entry.isSure)
            index = hit.tokens.upperBound
            // « tu mets un point à la ligne » : la phrase parle des deux. « … point d'exclamation à la ligne à très vite » : deux commandes.
            let isChained = hit.kind == .line && hits.last?.tokens.upperBound == hit.tokens.lowerBound
            let isMentioned = hit.tokens.lowerBound == named && spoken.follows(named) || isQuoted(hit, in: spoken) || !isChained && isNamed(hit, in: spoken, english: english)
            if isMentioned { named = index } else if hit.kind != .line || lines { hits.append(hit) } else { breaksLines = true }
        }
        // Une puce seule en tête du texte n'ouvre pas de liste.
        if hits.first?.kind == .bullet, hits.first?.tokens.lowerBound == 0, hits.filter({ $0.kind == .bullet }).count < 2 { hits.removeFirst() }
        hits = pairing(hits, in: spoken)
        let dictates = breaksLines || hits.contains(where: \.isSure)
        for position in hits.indices.reversed() where !hits[position].isSure {
            let next = hits.indices.contains(position + 1) ? hits[position + 1] : nil
            if !isCertain(hits[position], next: next, dictates: dictates, in: spoken) { hits.remove(at: position) }
        }
        return hits.filter { !isAtEdge($0, after: hits, in: spoken) }
    }

    /// « Comma », « period » en français, « point » en anglais : des mots, jamais une ponctuation dite.
    private static func isForeign(_ keys: [String], english: Bool) -> Bool {
        keys.count == 1 && (english ? ["point"] : ["comma", "colon", "period", "semicolon"]).contains(keys[0])
    }

    /// « à la ligne, tiret, appeler Paul » : le tiret qui ouvre une ligne est une puce.
    private static func bullet(at index: Int, after last: Hit?, in spoken: SpokenText) -> Int? {
        guard index == 0 || last?.kind == .line && last?.tokens.upperBound == index else { return nil }
        let length = spoken.key(index) == "bullet" && spoken.key(index + 1) == "point" ? 2 : 1
        guard ["tiret", "puce", "dash", "bullet"].contains(spoken.key(index)), index + length < spoken.count,
              !["bas", "is", "est"].contains(spoken.key(index + length)) else { return nil }
        // « Tiret du bas », « tiret du 8 » : une touche. « Tiret, du pain » ouvre un élément.
        let isKey = ["du", "de", "d"].contains(spoken.key(index + length)) && spoken.follows(index + length + 1)
            && (spoken.key(index + length + 1) == "bas" || spoken.tokens[index + length + 1].isNumber)
        return isKey ? nil : length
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
    private static func isNamed(_ hit: Hit, in spoken: SpokenText, english: Bool) -> Bool {
        let first = hit.tokens.lowerBound, end = hit.tokens.upperBound
        let previous = spoken.follows(first) ? spoken.key(first - 1) : "", next = spoken.follows(end) ? spoken.key(end) : ""
        func isDetermined(_ index: Int) -> Bool { SpokenText.determiners.contains(spoken.key(index)) || english && spoken.key(index) == "a" }
        if hit.kind != .line, SpokenText.determiners.contains(previous) || describing.contains(previous) || english && previous == "a" { return !cutsClause(hit, after: previous, before: next, in: spoken) }
        switch hit.kind {
        case .line:
            if beforeLine.contains(previous) || SpokenText.determiners.contains(previous) || FidelityGuard.subjectPronouns.contains(previous) { return true }
            // « le texte passe à la ligne », « quand tu arrives au bout, passe à la ligne ».
            if ["passe", "saute"].contains(spoken.key(first)) {
                if spoken.follows(first), first >= 2, isDetermined(first - 2), !spoken.follows(first - 2) || conjunctions.contains(spoken.key(first - 3)) { return true }
                if sentence(before: first, in: spoken).contains(where: conjunctions.contains), end == spoken.count { return true }
            }
            // « à la ligne B du RER » : une lettre seule est son nom.
            if next.count == 1, spoken.text(end).first?.isUppercase == true, spoken.text(end) != "À", spoken.follows(end + 1), spoken.gap(end + 1) == " " { return true }
            // « à la ligne 42 » est une place, « à la ligne deuxième étape » et « à la ligne cinq œufs » des commandes.
            return afterLine.contains(next) && !opensCommand(end, in: spoken) || !next.isEmpty && next.allSatisfy(\.isNumber) && !countsThings(end, in: spoken)
        case .bullet:
            return false
        case .mark:
            // « deux virgule cinq » est un nombre, « il n'est point venu » une négation.
            if spoken.isDecimal(at: first, english: false) { return true }
            if ["flottante", "flottant", "separated", "delimited"].contains(next) { return true }
            // « le prochain point est lundi », « un vrai point d'interrogation », « a big question mark for us ».
            return qualifying.contains(previous) && isDetermined(first - 2)
        case .opening, .closing:
            // « J'ouvre une parenthèse » : une façon de parler.
            return beforeInfinitive.contains(previous) || ["j", "je", "on", "tu", "i"].contains(previous)
        }
    }

    /// « Je ne sais pas virgule on verra », « pourquoi pas point d'interrogation » : le mot d'avant finit sa phrase, le signe la coupe.
    private static func cutsClause(_ hit: Hit, after previous: String, before next: String, in spoken: SpokenText) -> Bool {
        guard hit.isSure, hit.kind == .mark, ending.contains(previous), hit.tokens.lowerBound >= 2 else { return false }
        if hit.mark == "," { return FidelityGuard.subjectPronouns.contains(next) || ["mais", "donc", "alors", "sinon", "but"].contains(next) }
        return hit.tokens.upperBound == spoken.count && spoken.key(hit.tokens.lowerBound - 2) != "ne"
    }

    /// Mots de la phrase, avant cette place.
    private static func sentence(before index: Int, in spoken: SpokenText) -> [String] {
        var start = index
        while start > 0, !spoken.gap(start).contains(where: { ".?!…\n".contains($0) }) { start -= 1 }
        return (start..<index).map(spoken.key)
    }

    /// « deux points » compte des points quand la phrase en compte d'autres (« trois points, le troisième, cinq points »).
    private static func countsOtherPoints(_ hit: Hit, in spoken: SpokenText) -> Bool {
        let first = hit.tokens.lowerBound, end = hit.tokens.upperBound
        var last = end
        while last < spoken.count, !spoken.gap(last).contains(where: { ".?!…\n".contains($0) }) { last += 1 }
        return ((first - sentence(before: first, in: spoken).count)..<last).contains { index in
            !hit.tokens.contains(index) && spoken.key(index) == "points" && index > 0 && spoken.tokens[index - 1].isNumber && spoken.key(index + 1) != "de"
        }
    }

    /// « à la ligne à la ligne » : la suite est une autre commande.
    private static func opensCommand(_ index: Int, in spoken: SpokenText) -> Bool { table.contains { matches($0.tokens, at: index, in: spoken) } }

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
        if hit.mark == ":", announces(hit, in: spoken) { return true }
        guard !(hit.tokens.count == 1 && spoken.follows(first) && spoken.tokens[first - 1].isNumber), !afterPoint.contains(nextKey) else { return false }
        if hit.tokens.count == 2 {
            // « Il reste deux points à régler », « on a marqué deux points point d'exclamation ».
            if spoken.follows(first), pointVerbs.contains(spoken.key(first - 1)) || ["a", "qui", "que", "sont", "restent"].contains(nextKey) && next?.tokens.lowerBound != end { return false }
            if next?.tokens.lowerBound == end, next?.kind == .mark { return false }
            if sentence(before: first, in: spoken).contains(where: counting.contains) || countsOtherPoints(hit, in: spoken) { return false }
        } else if pointIsSubject(at: first, before: end, in: spoken) { return false }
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

    /// « le prochain point est lundi », « the trial period ends » : un verbe en fait un sujet. « point est-ce que » ouvre une question.
    private static func pointIsSubject(at first: Int, before end: Int, in spoken: SpokenText) -> Bool {
        if spoken.key(first) == "period", spoken.follows(first), periods.contains(spoken.key(first - 1)) { return true }
        guard spoken.follows(end), pointPredicates.contains(spoken.key(end)) else { return false }
        return !(FidelityGuard.subjectPronouns.contains(spoken.key(end + 1)) || ["ce", "it", "this", "that", "there"].contains(spoken.key(end + 1)))
    }

    /// « Voici la liste, deux points, du pain », « Objet deux points relance » : isolé par des pauses, ou derrière un mot qui
    /// l'attend. « On a perdu, deux points, c'est peu » compte des points, « liver, colon, lungs » des organes.
    private static func announces(_ hit: Hit, in spoken: SpokenText) -> Bool {
        let first = hit.tokens.lowerBound, end = hit.tokens.upperBound
        guard first > 0, end < spoken.count else { return false }
        let sentence = sentence(before: first, in: spoken), start = first - sentence.count, before = spoken.gap(first), after = spoken.gap(end)
        guard !sentence.isEmpty, !sentence.contains(where: counting.contains), !(end..<min(spoken.count, end + 3)).contains(where: { counting.contains(spoken.key($0)) }),
              !countsOtherPoints(hit, in: spoken) else { return false }
        let isLabelled = labels.contains(sentence.joined(separator: " ")) || followed.contains(sentence[sentence.count - 1])
        // « Il y a deux choses, deux points, à retenir » : un infinitif les complète.
        if before.contains(where: { ",;:".contains($0) }), after.contains(","), spoken.key(end) != "a" {
            // « trois buts, deux points, un essai » : une énumération de comptes.
            var group = first - 1
            while group > start, !spoken.gap(group).contains(",") { group -= 1 }
            return !(spoken.tokens[group].isNumber && (spoken.tokens[end].isNumber || spoken.key(end) == "1"))
        }
        // « La liste des courses, deux points. Du lait… » : la phrase annonce, le point n'est qu'une pause.
        if before.contains(","), after.contains("."), sentence.contains(where: announcing.contains) { return true }
        if before.contains("."), after.contains(where: { ".,".contains($0) }) { return false }
        guard isLabelled, spoken.follows(first), !afterPoint.contains(spoken.key(end)) else { return false }
        return !["a", "sont", "restent", "is", "are"].contains(spoken.key(end)) && (sentence[sentence.count - 1] == "question" || !["qui", "que"].contains(spoken.key(end)))
    }

    /// Guillemets et parenthèses : ouverts puis fermés, sinon les mots restent.
    private static func pairing(_ hits: [Hit], in spoken: SpokenText) -> [Hit] {
        var kept = hits, opened: Int?
        var lonely = Set<Int>()
        for (index, hit) in hits.enumerated() {
            if hit.kind == .opening {
                if let opened { lonely.insert(opened) }
                opened = index
            } else if hit.kind == .closing {
                if let start = opened, closing[hits[start].mark] == hit.mark {
                    // « Ouvre la parenthèse avant le signe plus et ferme la parenthèse après le deux » : une consigne, pas une incise.
                    if [start, index].allSatisfy({ places.contains(spoken.key(hits[$0].tokens.upperBound)) }) { lonely.formUnion([start, index]) }
                    opened = nil
                } else { lonely.insert(index) }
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
        var output = "", cursor = 0, capital = false, lower = false, opensAfterComma = false
        let lexicon = WordLexicon()
        func copy(to end: Int) {
            guard end > cursor else { return }
            let piece = spoken.substring(cursor, end), word = String(piece.prefix { $0.isLetter || "'’-".contains($0) })
            // « Merci. Virgule. À demain. » : la phrase continue, son mot perd sa majuscule.
            let continues = lower && word != "I" && !word.dropFirst().contains(where: \.isUppercase) && lexicon.kind(of: word, english: english) == .common
            output += capital ? piece.capitalizedStart : continues ? piece.prefix(1).lowercased() + piece.dropFirst() : piece
            capital = false
            lower = false
            cursor = end
        }
        /// Signes gardés d'un intervalle, avec l'espace que le français met devant « ? » ou « : ».
        func signs(_ gap: String, where isKept: (Character) -> Bool) -> String {
            let kept = gap.filter { !$0.isWhitespace && isKept($0) }
            guard !english, let first = kept.first, "?!;:»".contains(first), let place = gap.firstIndex(of: first), place > gap.startIndex,
                  case let space = gap[gap.index(before: place)], space.isWhitespace else { return kept }
            return String(space) + kept
        }
        func trimEnd(_ characters: String) { while let last = output.last, characters.contains(last) { output.removeLast() } }
        var last: Hit?
        for (position, hit) in hits.enumerated() {
            // Entre deux commandes, la virgule de la transcription n'était qu'une pause.
            let isNext = last?.tokens.upperBound == hit.tokens.lowerBound
            let before = isNext ? "" : spoken.gap(hit.tokens.lowerBound), after = spoken.gap(hit.tokens.upperBound)
            defer { last = hit }
            copy(to: spoken.end(hit.tokens.lowerBound - 1))
            let isLast = hit.tokens.upperBound == spoken.count
            switch hit.kind {
            case .mark:
                // La ponctuation que la transcription avait posée autour de la commande s'efface devant elle.
                output += signs(before) { "»”\")]}?!…".contains($0) }
                trimEnd(" \u{00A0}\u{202F},;:.")
                let closes = output.last.map { "?!…".contains($0) } ?? false
                if !closes { output += (!english && "?!;:".contains(hit.mark) ? " " : "") + hit.mark }
                output += after.contains(where: \.isNewline) ? after.filter(\.isNewline) : isLast ? "" : " "
                capital = ".?!…".contains(hit.mark)
                lower = !capital && !after.contains(where: \.isNewline) && (before + after).contains(".")
            case .line:
                output += signs(before) { _ in true }
                // « à la ligne, à la ligne » laisse une ligne vide.
                let isDouble = isNext && last?.kind == .line
                // L'élément d'une liste ne garde pas la virgule de sa pause.
                let opensItem = hits.indices.contains(position + 1) && hits[position + 1].kind == .bullet && hits[position + 1].tokens.lowerBound == hit.tokens.upperBound
                trimEnd(opensItem ? " \n,;" : " \n")
                output += isDouble ? "\n\n" : hit.mark
                capital = true
            case .bullet:
                output += hit.mark
                capital = true
            case .opening:
                opensAfterComma = before.contains(",")
                output += signs(before) { !",; ".contains($0) }
                if let last = output.last, !last.isWhitespace, !"(«“[{".contains(last) { output += " " }
                output += hit.mark + (hit.mark == "«" ? " " : "")
            case .closing:
                trimEnd(" ,")
                output += (hit.mark == "»" ? " " : "") + hit.mark
                // « le document, (facultatif), est joint » : deux pauses, pas une incise.
                let after = opensAfterComma && after.trimmingCharacters(in: .whitespaces) == "," ? " " : after
                output += isLast ? after : after.contains(where: { !$0.isWhitespace }) ? after : " "
                // « « Attention ! » et tout le monde s'arrête » : la phrase continue après la citation.
                capital = false
            }
            cursor = spoken.start(hit.tokens.upperBound)
        }
        copy(to: spoken.source.length)
        // Les éléments d'une liste n'ont pas de point : le dernier non plus.
        let lines = output.components(separatedBy: "\n")
        if last?.kind == .bullet, output.hasSuffix("."), !output.hasSuffix(".."), !lines.dropLast().contains(where: { $0.hasPrefix("- ") && $0.hasSuffix(".") }),
           lines[lines.count - 1].filter({ ".?!".contains($0) }).count == 1 { output.removeLast() }
        return output
    }

    // MARK: Entourage

    private static let closing = ["«": "»", "“": "”", "(": ")", "[": "]", "{": "}"]
    private static func words(_ text: String) -> Set<String> { Set(text.split(whereSeparator: \.isWhitespace).map(String.init)) }
    /// Avant un signe dont on parle : « sans virgule », « mets un gros point », « comme point de départ ».
    private static let describing = words("""
        sans avec par en comme d a pas ne mets mettre mettez met ajoute ajouter ajoutez manque enleve enlever remplace remplacer retire retirer \
        petit petite gros grosse bon bonne premier premiere 1e 2e 3e 4e 5e dernier derniere autre seul seule meme double simple rond mi certain tout \
        mot signe touche bouton separateur caractere symbole key button character symbol separator \
        with without of for in at by from add put use remove missing last first next long short good bad single trailing leading extra oxford decimal
        """)
    /// Derrière un article : « le principal point », « un vrai point d'interrogation ».
    private static let qualifying = words("principal principale grand grande vrai vraie prochain prochaine nouveau nouvelle unique big huge real main key new fair valid final")
    /// Ils finissent aussi une phrase.
    private static let ending = words("pas tout bon bonne seul seule meme certain autre premier premiere dernier derniere good bad last first next single")
    private static let conjunctions = words("quand si lorsque que et mais puis ensuite apres des when if once then and but")
    /// Avant « deux points » qu'on compte : « il reste deux points », « ça vaut deux points ».
    private static let pointVerbs = words("""
        reste restent restait restera a ai as ont avons avez avait avaient aura auront manque manquent fait font vaut valent compte comptent rapporte rapportent coute coutent \
        prend prends pris ajoute aborde aborder abordons voir evoquer traiter soulever regler relever noter apres avant sous sur entre
        """)
    private static let pointPredicates = words("est etait sera sont seront serait etaient concerne porte parait semble devient doit is was ends ended end starts started will has covers lasts expires runs")
    private static let periods = words("trial grace notice waiting time holiday cooling probation payment billing retention class free test reference training transition off")
    private static let places = words("avant apres devant derriere before after")
    private static let beforeLine = words("""
        va vas vais vont aller allez allons reviens revient revenir revenez retourne retourner retournez passe passer passez mets met mettre mettez \
        ecris ecrit ecrire ecrivez saute sauter retour renvoi peche pecher pechait pecheur paye payer paie pige pas jamais sans un et ou jusque \
        attention correspond correspondent correspondance conforme fidele adhere adherer touche toucher garde acces face oppose contraire abonne abonnee abonnes \
        start starts add insert create a on in to
        """)
    private static let afterLine = words("""
        de du des suivante precedente pres numero qui que ou est etait sera sont a entre apres avant pour of in for is was that which between after \
        before number item items cook cooks manager managers character characters editoriale politique directrice telephonique budgetaire fibre
        """)
    /// « à la ligne 5 mets une virgule » : un ordre, pas un pluriel.
    private static let imperatives = words("mets remets fais refais prends ecris reecris lis relis dis vois ouvres vas viens is was has does")
    private static let counting = words("""
        gagne gagner perd perdu perdre marque marquer marques mene menent score match equipe victoire defaite nul classement championnat but buts essai essais \
        rebond rebonds panier paniers penalty bonus malus avance retard bareme copie permis couture suture won lost lead points \
        stomach liver lung lungs kidney kidneys breast prostate rectum intestine intestines cancer bowel pancreas surgery
        """)
    /// Un mot qui n'attend que ses deux points, seul en tête de phrase…
    private static let labels = words("""
        objet sujet titre exemple resume conclusion remarque rappel ps question reponse nom prenom prix lieu date heure adresse telephone horaires duree statut priorite urgent important \
        subject title note reminder summary example warning todo name price place time address status answer
        """).union(followed).union(["a faire", "ordre du jour", "mot de passe", "par exemple", "en resume"])
    private static let announcing = words("liste programme voici suivant suivante suivants suivantes ingredients taches etapes courses list following here agenda")
    /// … ou après d'autres mots (« la liste suivante deux points »).
    private static let followed = words("suivant suivante suivants suivantes following")
    private static let beforeInfinitive = words("faut falloir pour dois doit devez peux peut pouvez vais va oublie veux d to")
    private static let afterPoint = words("""
        de du des d com fr org net io app dev ai eu be ch ts tsx js jsx swift json md html css py txt pdf csv barre final mort faible fort commun \
        important essentiel cle positif negatif culminant zero numero of and sur
        """)
}
