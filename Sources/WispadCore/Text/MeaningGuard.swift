import Foundation

/// Contrôle du sens d'une correction, après les réparations de mots de `FidelityGuard` : rien de dit ne manque, aucun nombre
/// n'a changé, aucune négation n'est ajoutée, et un mot remplacé sonne comme le mot dit ou vient d'ailleurs (autre écoute,
/// dictionnaire). Ce qui y manque reprend les mots dits, à leur place. Au-delà d'un tiers du texte à reprendre, ce n'est
/// plus une correction : la transcription entière vaut mieux.
struct MeaningGuard {
    /// Texte réparé, ou nil quand la transcription doit rester.
    static func repair(transcript: String, corrected: String, hearings: [String] = [], dictionary: [String] = [],
                       english: Bool = false, keepRegister: Bool = true) -> String? {
        guard transcript != corrected else { return corrected }
        func repaired(_ text: String) -> String? {
            MeaningGuard(transcript: transcript, corrected: text, hearings: hearings, dictionary: dictionary, english: english, keepRegister: keepRegister).repaired()
        }
        let first = repaired(corrected)
        guard let text = first, text != corrected else { return first }
        // Une réparation qui en appelle une autre a mal recollé les mots : la transcription vaut mieux.
        return repaired(text) == text ? text : nil
    }

    /// Écart entre les deux textes : jetons dits sans équivalent écrit, jetons écrits sans équivalent dit.
    private struct Gap: Equatable {
        var said: Range<Int>
        var wrote: Range<Int>
        /// Reste d'un passage récrit : l'ancien contrôle des petits mots retirés ne le voit pas.
        var rewritten = false
    }

    private struct Edit {
        var range: NSRange
        var text: String
    }

    private let said: SpokenForm, wrote: SpokenForm, hearings: [SpokenForm]
    private let saidText: NSString, wroteText: NSString
    private let english: Bool, keepRegister: Bool
    private let saidCount: [String: Int], wroteCount: [String: Int]
    /// Mots entendus par une autre écoute du même audio.
    private let heardKeys: Set<String>
    private let terms: Terms

    /// Clés du dictionnaire personnel et du vocabulaire technique, calculées seulement si un mot reste inexpliqué.
    private final class Terms {
        let dictionary: [String]
        lazy var personal: Set<String> = Set(dictionary.flatMap { term in
            [CorrectionLearner.key(term)] + SpokenForm(term).tokens.map(\.key).filter { $0.count >= 3 }
        }).subtracting([""])
        /// Noms faits de plusieurs mots, par leurs lettres : « opencodex ».
        private lazy var compounds: [String: CompoundName] = Dictionary(dictionary.compactMap { term in
            CompoundName(term).map { (CorrectionLearner.key(term), $0) }
        }, uniquingKeysWith: { first, _ in first })
        private var others: [String: Bool] = [:]
        init(_ dictionary: [String]) { self.dictionary = dictionary }

        /// Un nom entendu qui n'est pas ce terme, même s'ils partagent un mot : « Open Code » et « OpenCodex ».
        func isAnotherName(_ heard: String, than written: String) -> Bool {
            guard let name = compounds[written] else { return false }
            if let known = others[heard + " " + written] { return known }
            let isAnother = name.isAnother(heard, inContext: true)
            others[heard + " " + written] = isAnother
            return isAnother
        }
    }

    private init(transcript: String, corrected: String, hearings: [String], dictionary: [String], english: Bool, keepRegister: Bool) {
        said = SpokenForm(transcript, english: english, asSaid: true)
        wrote = SpokenForm(corrected, english: english, asSaid: true)
        self.hearings = hearings.filter { !$0.isEmpty }.map { SpokenForm($0, english: english, asSaid: true) }
        saidText = transcript as NSString
        wroteText = corrected as NSString
        self.english = english
        self.keepRegister = keepRegister
        saidCount = Dictionary(said.tokens.map { ($0.key, 1) }, uniquingKeysWith: +)
        wroteCount = Dictionary(wrote.tokens.map { ($0.key, 1) }, uniquingKeysWith: +)
        heardKeys = Set(self.hearings.flatMap { $0.tokens.map(\.key) })
        terms = Terms(dictionary)
    }

    // MARK: Réparation

    private func repaired() -> String? {
        // Dictée sans mot (« … ») : rien à comparer.
        guard !said.tokens.isEmpty else { return wroteText as String }
        let gaps = differences()
        guard !gaps.isEmpty || !wrote.particles.isEmpty else { return wroteText as String }
        guard !swapsNumbers() else { return nil }
        let numbers = spokenNumbers()
        var faults: [Gap] = [], edits: [Edit] = [], weight = 0
        for gap in gaps {
            let foreign = gap.wrote.filter { isForeign($0, in: gap, numbers: numbers) }
            if foreign.isEmpty {
                let lost = lostWords(gap)
                guard !lost.isEmpty || changesPerson(gap) else { continue }
                if !changesPerson(gap) {
                    let edge = gap.said.lowerBound == 0 || gap.said.upperBound == said.tokens.count
                    // Un à trois mots retirés à l'intérieur : `restoringShortInternalWords` les juge déjà, sauf un nombre.
                    let number = lost.contains { said.tokens[$0].isNumber }
                    guard edge || gap.rewritten || gap.said.count >= 4 || number || touchesRewriting(gap) || answersQuestion(gap) else { continue }
                    if isRetaken(gap, lost: lost, gaps: gaps) { continue }
                    // Un code ou un numéro amputé ne se recolle pas morceau par morceau.
                    if lost.contains(where: isInCode) { return nil }
                    if isRepeated(gap, lost: lost) { continue }
                    // « quatre vis, non, six vis » écrit « 4 vis » : la reprise a été comprise à l'envers.
                    if number, gap.said.contains(where: { Self.cueWords.contains(said.tokens[$0].key) }) { return nil }
                }
            } else if foreign.contains(where: { wroteText.substring(with: wrote.tokens[$0].range).contains(",") }) {
                // « 2,05 millions » pour « deux millions cinq cent mille » : l'accord de la suite (« d'euros ») en dépend.
                return nil
            } else if let phrase = withNoun(gap) {
                faults.append(phrase)
                weight += phrase.said.count
                continue
            } else if let swapped = swappedNumbers(foreign, in: gap) {
                edits += swapped
                weight += swapped.count
                continue
            } else if foreign.contains(where: { glue($0) == "," || glue($0 + 1) == "," }) {
                // « 3,05 € » pour « trois euros cinquante », « 2,5 L » pour « un litre et demi » : un montant se reprend d'un bloc.
                return nil
            } else if isSurplus(foreign, in: gap) || retakesNumber(gap, gaps: gaps) {
                faults += foreign.map { Gap(said: gap.said.upperBound..<gap.said.upperBound, wrote: $0..<($0 + 1), rewritten: true) }
                weight += foreign.count
                continue
            } else if let verb = negatedVerb(gap) {
                faults.append(verb)
                weight += foreign.count
                continue
            }
            let kept = withNoun(gap) ?? withUnit(Gap(said: trimmed(gap), wrote: withoutNextOpening(gap, foreign), rewritten: gap.rewritten))
            guard !kept.said.isEmpty || !foreign.isEmpty else { continue }
            faults.append(kept)
            weight += max(kept.said.count, foreign.count)
        }
        guard weight * 3 <= said.tokens.count else { return nil }
        for fault in merged(faults, gaps: gaps) {
            guard let edit = edit(for: fault) else { return nil }
            edits.removeAll { NSIntersectionRange($0.range, edit.range).length > 0 }
            edits.append(edit)
        }
        edits += unspokenNegations(removing: faults, edits: edits)
        guard !edits.isEmpty else { return wroteText as String }
        let result = NSMutableString(string: wroteText)
        for edit in edits.sorted(by: { ($0.range.location, $0.range.length) > ($1.range.location, $1.range.length) }) {
            result.replaceCharacters(in: edit.range, with: edit.text)
        }
        return result as String
    }

    /// Le mot voisin est écrit autrement (« sept heures » → « 7h ») : le contrôle mot à mot ne voit pas qu'il manque « du soir ».
    private func touchesRewriting(_ gap: Gap) -> Bool {
        [(gap.said.lowerBound - 1, gap.wrote.lowerBound - 1), (gap.said.upperBound, gap.wrote.upperBound)].contains { heard, written in
            said.tokens.indices.contains(heard) && wrote.tokens.indices.contains(written)
                && CorrectionLearner.key(saidText.substring(with: said.tokens[heard].range)) != CorrectionLearner.key(wroteText.substring(with: wrote.tokens[written].range))
        }
    }

    // MARK: Écarts

    private func differences() -> [Gap] {
        var removed = Set<Int>(), inserted = Set<Int>()
        // « 2,05 » n'est pas « 2,5 » : le zéro écrit ou dit devant un chiffre se compare aussi.
        func keys(_ form: SpokenForm) -> [String] { form.tokens.map { $0.digits.count > 1 && $0.digits.hasPrefix("0") ? $0.digits : $0.key } }
        for change in keys(wrote).difference(from: keys(said)) {
            switch change {
            case .remove(let offset, _, _): removed.insert(offset)
            case .insert(let offset, _, _): inserted.insert(offset)
            }
        }
        var gaps: [Gap] = [], i = 0, j = 0
        while i < said.tokens.count || j < wrote.tokens.count {
            let start = (i, j)
            while removed.contains(i) { i += 1 }
            while inserted.contains(j) { j += 1 }
            if start != (i, j) { gaps.append(Gap(said: start.0..<i, wrote: start.1..<j)) } else { i += 1; j += 1 }
        }
        return slid(gaps).flatMap(refined)
    }

    /// Entre des mots répétés, un trou peut glisser : il se place de préférence sur une phrase entière, sinon au plus tôt
    /// (« je viens, je viens demain » perd le premier « je viens »).
    private func slid(_ gaps: [Gap]) -> [Gap] {
        var gaps = gaps
        for index in gaps.indices where gaps[index].said.isEmpty != gaps[index].wrote.isEmpty {
            let removal = gaps[index].wrote.isEmpty
            let form = removal ? said : wrote, range = removal ? gaps[index].said : gaps[index].wrote
            let floor = index == 0 ? 0 : (removal ? gaps[index - 1].said : gaps[index - 1].wrote).upperBound
            let ceiling = index + 1 == gaps.count ? form.tokens.count : (removal ? gaps[index + 1].said : gaps[index + 1].wrote).lowerBound
            var offsets = [0], shift = 0
            while range.lowerBound + shift > floor,
                  form.tokens[range.lowerBound + shift - 1].key == form.tokens[range.upperBound + shift - 1].key {
                shift -= 1
                offsets.append(shift)
            }
            shift = 0
            while range.upperBound + shift < ceiling,
                  form.tokens[range.lowerBound + shift].key == form.tokens[range.upperBound + shift].key {
                shift += 1
                offsets.append(shift)
            }
            func cost(_ offset: Int) -> Int {
                form.opensSentence(range.lowerBound + offset) ? (form.opensSentence(range.upperBound + offset) ? 0 : 1) : 2
            }
            /// « On ferme ? On ferme. » écrit « On ferme ? » a perdu la seconde phrase : la ponctuation gardée le dit.
            func misplaced(_ offset: Int) -> Int {
                guard removal, answersQuestion(Gap(said: (range.lowerBound + offset)..<(range.upperBound + offset), wrote: 0..<0)) else { return 0 }
                let written = gaps[index].wrote.lowerBound + offset
                return [(range.lowerBound + offset, written), (range.upperBound + offset + range.count, written + range.count)].contains { heard, kept in
                    (1...said.tokens.count).contains(heard) && (1...max(1, wrote.tokens.count)).contains(kept) && !wrote.tokens.isEmpty
                        && asks(before: heard, in: said, saidText) != asks(before: kept, in: wrote, wroteText)
                } ? 1 : 0
            }
            guard let best = offsets.min(by: { (cost($0), misplaced($0), $0) < (cost($1), misplaced($1), $1) }), best != 0 else { continue }
            func moved(_ range: Range<Int>) -> Range<Int> { (range.lowerBound + best)..<(range.upperBound + best) }
            gaps[index].said = moved(gaps[index].said)
            gaps[index].wrote = moved(gaps[index].wrote)
        }
        return gaps
    }

    /// Dans un passage récrit, relie chaque mot écrit au mot dit qu'il corrige ; reste ce que rien n'explique.
    private func refined(_ gap: Gap) -> [Gap] {
        let n = gap.said.count, m = gap.wrote.count
        guard n > 0, m > 0, n * m <= 1_600 else { return [gap] }
        var sounds: [Range<Int>: String] = [:], writtenSounds: [Range<Int>: String] = [:]
        // Jetons reliés au mieux à partir de chaque couple de positions.
        var best = Array(repeating: Array(repeating: 0, count: m + 1), count: n + 1)
        var link = Array(repeating: Array(repeating: (0, 0), count: m + 1), count: n + 1)
        for i in stride(from: n - 1, through: 0, by: -1) {
            for j in stride(from: m - 1, through: 0, by: -1) {
                best[i][j] = max(best[i + 1][j], best[i][j + 1])
                // Code dicté chiffre à chiffre, écrit d'un bloc.
                let digits = said.tokens[(gap.said.lowerBound + i)..<gap.said.upperBound].prefix(while: \.isNumber).count
                let codes = digits > 4 && wrote.tokens[gap.wrote.lowerBound + j].digits.count > 4 ? (5...min(digits, 14)).map { ($0, 1) } : []
                for (p, q) in Self.blocks + codes where i + p <= n && j + q <= m && p + q + best[i + p][j + q] > best[i][j] {
                    let heard = (gap.said.lowerBound + i)..<(gap.said.lowerBound + i + p)
                    let written = (gap.wrote.lowerBound + j)..<(gap.wrote.lowerBound + j + q)
                    guard alike(heard, written, &sounds, &writtenSounds) else { continue }
                    best[i][j] = p + q + best[i + p][j + q]
                    link[i][j] = (p, q)
                }
            }
        }
        var gaps: [Gap] = [], i = 0, j = 0, start = (0, 0)
        func close() {
            guard start != (i, j) else { return }
            let base = (gap.said.lowerBound, gap.wrote.lowerBound)
            gaps.append(Gap(said: (base.0 + start.0)..<(base.0 + i), wrote: (base.1 + start.1)..<(base.1 + j), rewritten: true))
        }
        while i < n || j < m {
            if i < n, j < m, link[i][j].0 > 0 {
                close()
                (i, j) = (i + link[i][j].0, j + link[i][j].1)
                start = (i, j)
            } else if j == m || (i < n && best[i + 1][j] >= best[i][j + 1]) {
                i += 1
            } else {
                j += 1
            }
        }
        close()
        return gaps
    }

    private static let blocks = [(1, 1), (1, 2), (2, 1), (1, 3), (3, 1), (2, 2), (2, 3), (3, 2), (1, 4), (4, 1), (3, 3)]

    // MARK: Mots qui se valent

    /// Les mots écrits corrigent les mots dits : même son, presque la même écriture, accord ou conjugaison, terme connu qui
    /// ressemble, ou mots entendus par une autre écoute. Jamais une autre personne, une négation de plus ni un contraire.
    private func alike(_ heard: Range<Int>, _ written: Range<Int>,
                       _ sounds: inout [Range<Int>: String], _ writtenSounds: inout [Range<Int>: String]) -> Bool {
        let a = said.tokens[heard], b = wrote.tokens[written]
        // « 2 mois et 1/2 » → « deux mois et demi », « 3/4 du gâteau » → « trois quarts du gâteau ».
        if heard.count <= 2, written.count == 1, let last = a.last, last.numerator > 0, let whole = Int(last.digits),
           Self.clockWords[b[written.lowerBound].key]?.contains(whole) == true { return true }
        if a.contains(where: \.isNumber) || b.contains(where: \.isNumber) || Self.clockWords[a.last?.key ?? ""] != nil {
            if sameNumbers(heard, written) { return true }
            if b.contains(where: \.isNumber) {
                return written.allSatisfy { index in
                    let token = wrote.tokens[index]
                    return token.isNumber ? writtenValues(index).contains(where: heardElsewhere) : heardKeys.contains(token.key) || Self.isLight(token.key)
                }
            }
        }
        let first = a.map(\.key).joined(), second = b.map(\.key).joined()
        if first == second { return true }
        if terms.isAnotherName(first, than: second) { return b.allSatisfy { heardKeys.contains($0.key) } }
        // Le « no » d'une reprise n'est pas un « not » mal entendu.
        if heard.count == 1, Self.cueWords.contains(first), Self.negations.contains(second) { return false }
        if heard.count == 1, written.count == 1, isFrenchified(first, written.lowerBound) { return heardKeys.contains(second) }
        // « un café » écrit « deux cafés » : l'article répond au nombre, il ne se fond pas dans le nom.
        if heard.count > 1, a.first?.key == "1", written.lowerBound > 0, wrote.tokens[written.lowerBound - 1].isNumber { return false }
        let words = (Self.words(said, saidText, heard), Self.words(wrote, wroteText, written))
        func sound(_ cache: inout [Range<Int>: String], _ range: Range<Int>, _ words: [String]) -> String {
            if let known = cache[range] { return known }
            let key = PhoneticKey.key(words)
            cache[range] = key
            return key
        }
        let x = sound(&sounds, heard, words.0), y = sound(&writtenSounds, written, words.1)
        let distance = CorrectionLearner.levenshtein(x, y), length = max(x.count, y.count)
        if !x.isEmpty, !y.isEmpty, distance * 5 <= length { return true }
        if written.count == 1, heard.count > 1, PhoneticKey.spells(words.1, words.0) { return true }
        let spelling = 1 - Double(CorrectionLearner.levenshtein(first, second)) / Double(max(first.count, second.count))
        let close = !x.isEmpty && !y.isEmpty && distance * 4 <= length
        let near = close || (!x.isEmpty && !y.isEmpty && distance == 1 && (length >= 3 || x.first == y.first) && spelling >= 0.5)
        // Un « pas » entendu « par » se corrige ; ailleurs, une négation ne vient que d'une écoute.
        let negated = (a.contains { Self.negations.contains($0.key) }, b.contains { Self.negations.contains($0.key) })
        if negated.0 != negated.1 { return heard.count == 1 && written.count == 1 && near }
        if b.contains(where: { heardKeys.contains($0.key) }),
           b.allSatisfy({ heardKeys.contains($0.key) || Self.isLight($0.key) }) { return true }
        if changesPerson(heard, written) { return false }
        guard heard.count == 1, written.count == 1 else { return close || spelling >= 0.8 || isTerm(second, for: first, spelling, sounds: (x, y)) || spellsTerm(second, a) }
        if Self.englishLetters[first] == second || Self.englishLetters[second] == first { return true }
        if WordKinship.opposed(first, second) { return false }
        // Deux petits mots ne se comparent qu'à la personne et au sens : l'accord les change (« le » → « la »).
        if Self.isLight(first), Self.isLight(second) { return false }
        // Un mot coupé réduit à sa première lettre.
        if first.count == 1, !Self.isLight(first), second.hasPrefix(first) { return true }
        // Abréviation après un nombre (« 3 M€ », « 2 j ») ou d'un titre.
        if second.count <= 3, first.hasPrefix(second), written.lowerBound > 0, wrote.tokens[written.lowerBound - 1].isNumber { return true }
        if Self.abbreviations[second] == first || Self.abbreviations[first] == second { return true }
        if near || spelling >= 0.75 || WordKinship.sameFamily(first, second) { return true }
        // Mot mal entendu ; un nom n'en remplace un autre que s'il sonne presque pareil.
        if first.first == second.first, spelling >= 0.6,
           !(isCapitalized(said, saidText, heard) && isCapitalized(wrote, wroteText, written)) { return true }
        if !keepRegister, FidelityGuard.registerWords[first] != nil || Self.familiar.contains(first) { return !Self.isLight(second) }
        return isTerm(second, for: first, spelling, sounds: (x, y))
    }

    /// « j'ai push » écrit « j'ai pushé » : un verbe anglais dit tel quel ne prend pas de terminaison française, sauf si le
    /// français a adopté le mot (« testé », « installé ») ; « fix » n'est pas « fixé ».
    private func isFrenchified(_ heard: String, _ index: Int) -> Bool {
        let written = wrote.tokens[index].key, stem = heard.hasSuffix("e") ? heard.dropLast() : heard[...]
        guard !english, stem.count >= 3, written != heard, written != heard + "s", written.hasPrefix(stem),
              Self.verbEndings.contains(String(written.dropFirst(stem.count))) else { return false }
        if heard == "fix" { return true }
        let lexicon = WordLexicon()
        return lexicon.kind(of: wroteText.substring(with: wrote.tokens[index].range), english: false) == .unknown
            && lexicon.kind(of: heard, english: true) != .unknown
    }

    /// Terme choisi par la personne, écrit pour un mot qui n'en est pas un autre et qui lui ressemble, à l'œil ou à l'oreille :
    /// « kouenne » → « Qwen », mais « FreeJS » n'est pas « Firecrawl », ni « update » « MAJ ». Ou vocabulaire technique qui ressemble.
    private func isTerm(_ written: String, for heard: String, _ spelling: Double, sounds: (heard: String, written: String)) -> Bool {
        if terms.personal.contains(written), !terms.personal.contains(heard) {
            let length = max(sounds.heard.count, sounds.written.count)
            if spelling >= 0.45 { return true }
            let loose = (Self.loose(heard), Self.loose(written))
            if CorrectionLearner.levenshtein(loose.0, loose.1) * 2 <= max(loose.0.count, loose.1.count) { return true }
            return min(sounds.heard.count, sounds.written.count) >= 2 && CorrectionLearner.levenshtein(sounds.heard, sounds.written) * 2 <= length
        }
        return spelling >= 0.45 && FidelityGuard.technicalKeys.contains(written)
    }

    /// Écritures d'un même son ramenées à une seule : « kouenne » et « Qwen » donnent « kwen ».
    private static func loose(_ key: String) -> String {
        var text = key
        for (from, to) in [("qu", "k"), ("q", "k"), ("ch", "S"), ("c", "k"), ("ou", "w"), ("oo", "w"), ("ph", "f"), ("y", "i")] {
            text = text.replacingOccurrences(of: from, with: to)
        }
        text = text.reduce(into: "") { if $0.last != $1 { $0.append($1) } }
        return text.count > 3 && text.hasSuffix("e") ? String(text.dropLast()) : text
    }

    /// Sigle du dictionnaire dit lettre à lettre, à l'anglaise ou à la française : « ci air aime » → « CRM ».
    private func spellsTerm(_ written: String, _ heard: ArraySlice<SpokenForm.Token>) -> Bool {
        terms.personal.contains(written) && heard.count == written.count && heard.allSatisfy { $0.key.count <= 4 }
    }

    private func isCapitalized(_ form: SpokenForm, _ text: NSString, _ range: Range<Int>) -> Bool {
        !form.opensSentence(range.lowerBound) && text.substring(with: form.tokens[range.lowerBound].range).first?.isUppercase == true
    }

    /// Texte d'origine de jetons, pour l'oreille : « t'as », avec ses accents ; une élision seule se lit entière.
    private static func words(_ form: SpokenForm, _ text: NSString, _ range: Range<Int>) -> [String] {
        let first = form.tokens[range.lowerBound]
        let raw = text.substring(with: form.tokens[range].map(\.range).reduce(first.range, NSUnionRange))
        if range.count == 1, first.key.count > raw.count, raw.count <= 2 { return [first.key] }
        return raw.split(whereSeparator: \.isWhitespace).map(String.init)
    }

    private func changesPerson(_ heard: Range<Int>, _ written: Range<Int>) -> Bool {
        // Un sujet se compare aux sujets, un complément ou un possessif aux autres ; puis tous ensemble (« ta » → « je »).
        [true, false, nil].contains { subject in
            func persons(_ tokens: ArraySlice<SpokenForm.Token>) -> Set<Int> {
                Set(tokens.filter { subject == nil || FidelityGuard.subjectPronouns.contains($0.key) == subject }.compactMap { WordKinship.person($0.key) })
            }
            let before = persons(said.tokens[heard]), after = persons(wrote.tokens[written])
            guard !before.isEmpty, !after.isEmpty, before.isDisjoint(with: after) else { return false }
            // « on » et « nous » : même groupe, registre plus soigné.
            return keepRegister || !(before == [3] && after == [4] && said.tokens[heard].contains { $0.key == "on" })
        }
    }

    private func changesPerson(_ gap: Gap) -> Bool {
        if changesPerson(gap.said, gap.wrote) { return true }
        return gap.said.contains { heard in
            gap.wrote.contains { WordKinship.opposed(said.tokens[heard].key, wrote.tokens[$0].key) }
        }
    }

    // MARK: Mots écrits que personne n'a dits

    private func isForeign(_ index: Int, in gap: Gap, numbers: Set<String>) -> Bool {
        let token = wrote.tokens[index]
        if token.isNumber { return !isSpoken(index, in: gap, numbers: numbers) }
        if Self.negations.contains(token.key) { return !heardKeys.contains(token.key) && !isMoved(token.key) }
        if Self.isLight(token.key) || Self.silent.contains(token.key) || heardKeys.contains(token.key) || isMoved(token.key) { return false }
        // « quatre mètres sur trois » → « 4 x 3 m ».
        if token.key == "x", index > 0, index + 1 < wrote.tokens.count, wrote.tokens[index - 1].isNumber, wrote.tokens[index + 1].isNumber,
           gap.said.contains(where: { ["sur", "par", "fois", "by", "times"].contains(said.tokens[$0].key) }) { return false }
        // « john at example dot com » → « john@example.com ».
        if token.key == "arobase", saidCount["at"] != nil { return false }
        // « du onze » → « novembre » : le mois d'un nombre dit.
        if let month = DateTimeWriter.monthsByName[token.key], said.tokens.contains(where: { $0.digits == "\(month)" }) { return false }
        // « 12 € » pour « douze » : l'unité d'un nombre dit.
        guard index > 0, wrote.tokens[index - 1].isNumber, Self.units.contains(token.key) else { return true }
        return gap.wrote.contains(index - 1) && isForeign(index - 1, in: gap, numbers: numbers)
    }

    /// Mots ajoutés en plus de ceux qui rendent la parole : « c'est tes clés » → « ce sont pas tes clés » ne perd que son « pas ».
    private func isSurplus(_ foreign: [Int], in gap: Gap) -> Bool {
        guard !gap.said.isEmpty, !changesPerson(gap), lostWords(gap).isEmpty else { return false }
        return gap.wrote.count > foreign.count || gap.said.allSatisfy { wroteCount[said.tokens[$0].key, default: 0] >= saidCount[said.tokens[$0].key, default: 0] }
    }

    /// « quatre cents dollars, non, cinq cents » écrit « pas 500 $ » : le nombre abandonné ne revient pas à la place du mot en trop.
    private func retakesNumber(_ gap: Gap, gaps: [Gap]) -> Bool {
        guard let cue = gap.said.first(where: { Self.cueWords.contains(said.tokens[$0].key) }), cue > gap.said.lowerBound,
              gap.wrote.upperBound < wrote.tokens.count, wrote.tokens[gap.wrote.upperBound].isNumber else { return false }
        return (gap.said.lowerBound..<cue).allSatisfy { said.tokens[$0].isNumber || Self.isLight(said.tokens[$0].key) || isUnit($0) }
            && isRetaken(gap, lost: lostWords(gap), gaps: gaps)
    }

    /// « un chat » écrit « 2 chats » : le nom accordé au mauvais nombre revient avec lui.
    private func withNoun(_ gap: Gap) -> Gap? {
        let heard = gap.said.upperBound, written = gap.wrote.upperBound
        guard !gap.said.isEmpty, let last = gap.wrote.last, !wrote.tokens[last].writtenDigits.isEmpty, heard < said.tokens.count, written < wrote.tokens.count else { return nil }
        let a = said.tokens[heard], b = wrote.tokens[written]
        let first = saidText.substring(with: a.range).lowercased(), second = wroteText.substring(with: b.range).lowercased()
        func singular(_ word: String) -> Substring { word.last.map { "sx".contains($0) } == true ? word.dropLast() : word[...] }
        // « 5 km » pour « trois kilomètres » : seul le nombre est à reprendre.
        guard !a.isNumber, !b.isNumber, !a.afterBreak, !b.afterBreak, first != second,
              a.key == b.key ? singular(first) == singular(second) : WordKinship.sameFamily(a.key, b.key) else { return nil }
        return Gap(said: gap.said.lowerBound..<(heard + 1), wrote: gap.wrote.lowerBound..<(written + 1), rewritten: true)
    }

    /// « 10 h » pour « huit heures, je veux dire neuf heures » : un nombre repris en lettres emporte son unité écrite en abrégé.
    private func withUnit(_ gap: Gap) -> Gap {
        let heard = gap.said.upperBound, written = gap.wrote.upperBound
        guard let last = gap.said.last, said.tokens[last].isNumber, !gap.wrote.isEmpty, heard < said.tokens.count, written < wrote.tokens.count,
              said.tokens[heard].key == wrote.tokens[written].key, !said.tokens[heard].afterBreak,
              saidText.substring(with: said.tokens[last].range).first?.isLetter == true,
              saidText.substring(with: said.tokens[heard].range).lowercased() != wroteText.substring(with: wrote.tokens[written].range).lowercased() else { return gap }
        return Gap(said: gap.said.lowerBound..<(heard + 1), wrote: gap.wrote.lowerBound..<(written + 1), rewritten: true)
    }

    /// « Faut patienter. Y a… » écrit « Il faut tenir. Il y a… » : le petit mot ajouté en tête de la phrase suivante reste. Le « h »
    /// de « 12 h Martine », pour « midi », aussi.
    private func withoutNextOpening(_ gap: Gap, _ foreign: [Int]) -> Range<Int> {
        if gap.said.isEmpty, gap.wrote.lowerBound > 0, wrote.tokens[gap.wrote.lowerBound - 1].isNumber,
           let start = gap.wrote.first(where: { !Self.silent.contains(wrote.tokens[$0].key) }) { return start..<gap.wrote.upperBound }
        guard let last = foreign.last, gap.wrote.upperBound < wrote.tokens.count, said.opensSentence(gap.said.upperBound),
              let next = gap.wrote.first(where: { $0 > last && wrote.opensSentence($0) }) else { return gap.wrote }
        return gap.wrote.lowerBound..<next
    }

    /// « includes » → « does not include » : sans sa négation, le verbe reprend sa forme dite.
    private func negatedVerb(_ gap: Gap) -> Gap? {
        guard gap.said.isEmpty, gap.wrote.count == 2, gap.said.upperBound < said.tokens.count, gap.wrote.upperBound < wrote.tokens.count,
              ["do", "does", "did"].contains(wrote.tokens[gap.wrote.lowerBound].key),
              WordKinship.sameFamily(said.tokens[gap.said.upperBound].key, wrote.tokens[gap.wrote.upperBound].key) else { return nil }
        return Gap(said: gap.said.lowerBound..<(gap.said.upperBound + 1), wrote: gap.wrote.lowerBound..<(gap.wrote.upperBound + 1), rewritten: true)
    }

    /// Mot déplacé (« 12,50 € » pour « douze euros cinquante ») : pas écrit plus souvent qu'il n'a été dit.
    private func isMoved(_ key: String) -> Bool {
        (saidCount[key] ?? 0) > 0 && wroteCount[key, default: 0] <= saidCount[key, default: 0]
    }

    // MARK: Mots dits qui ne sont plus écrits

    private func lostWords(_ gap: Gap) -> [Int] {
        guard !gap.said.isEmpty else { return [] }
        let neutral = neutralWords(gap), reach = gap.said.count + 4
        func numbers(within reach: Int) -> Set<String> {
            let near = max(0, gap.wrote.lowerBound - reach)..<min(wrote.tokens.count, gap.wrote.upperBound + reach)
            return Set(near.flatMap { index in
                wrote.tokens[index].isNumber ? writtenValues(index) : DateTimeWriter.monthsByName[wrote.tokens[index].key].map { ["\($0)"] } ?? []
            })
        }
        // Un mois ne s'écrit en chiffres que dans sa date.
        let around = numbers(within: reach), inDate = numbers(within: 2)
        // « 2 mois et 1/2 » : le « 2 » des mois n'écrit pas la moitié, mais « avril » écrit le « 4 » de « le 3/4 ».
        func isHalved(_ token: SpokenForm.Token) -> Bool {
            token.numerator > 0 && !wrote.tokens[max(0, gap.wrote.lowerBound - 2)..<min(wrote.tokens.count, gap.wrote.upperBound + 2)]
                .contains { DateTimeWriter.monthsByName[$0.key].map { "\($0)" } == token.key }
        }
        return gap.said.enumerated().compactMap { offset, index in
            let token = said.tokens[index]
            if neutral[offset] || Self.isLight(token.key) && !isUnit(index) || wroteCount[token.key, default: 0] >= saidCount[token.key, default: 0] { return nil }
            // « douze douze » dans un numéro : l'autre « 12 » n'écrit pas celui-ci.
            if isInCode(index) { return index }
            // Une consonne seule est une amorce de mot.
            if token.range.length == 1, let letter = token.key.first, letter.isLetter, !"aeiouy".contains(letter) { return nil }
            // Nombre, mois ou moment écrit sous une autre forme : « octobre » → « 10 », « cinq cent mille » → « 2,5 millions ».
            let isMonth = DateTimeWriter.monthsByName[token.key] != nil, values = Self.values(of: index, in: said)
            return values.subtracting(isHalved(token) ? [token.key] : []).isDisjoint(with: isMonth ? inDate : around) ? index : nil
        }
    }

    /// « trois mètres » : un nombre perd son sens sans son unité, même quand elle porte la clé d'un petit mot (« m' »).
    private func isUnit(_ index: Int) -> Bool {
        let token = said.tokens[index], end = NSMaxRange(token.range)
        guard index > 0, !said.tokens[index - 1].writtenDigits.isEmpty, !token.afterBreak, Self.units.contains(token.key) else { return false }
        return end >= saidText.length || !"'’".contains(saidText.substring(with: NSRange(location: end, length: 1)))
    }

    /// Mots d'un écart qui n'ont pas à être écrits : marqueurs de l'oral, ponctuation dite et bien écrite, liaisons d'une liste.
    private func neutralWords(_ gap: Gap) -> [Bool] {
        let keys = gap.said.map { said.tokens[$0].key }
        let near = vicinity(gap)
        var neutral = Array(repeating: false, count: keys.count)
        func drop(_ phrase: [String], if condition: () -> Bool = { true }) {
            guard !phrase.isEmpty, phrase.count <= keys.count else { return }
            for start in 0...(keys.count - phrase.count) where keys[start..<(start + phrase.count)].elementsEqual(phrase) && condition() {
                for index in start..<(start + phrase.count) { neutral[index] = true }
            }
        }
        for index in OralMarkers.indices(in: said.tokens.map(\.key), range: gap.said, breakBefore: { said.tokens[$0].afterBreak }) {
            neutral[index - gap.said.lowerBound] = true
        }
        for command in SpokenPunctuation.spoken {
            drop(command.tokens) { (command.isPaired ? wroteText as String : near).contains(where: command.marks.contains) }
        }
        if hasList {
            for link in Self.listLinks { drop(link) }
            for index in spokenMarkers where gap.said.contains(index) { neutral[index - gap.said.lowerBound] = true }
        }
        // « huit heures du soir » → « 20 h » ou « 8 PM » ; « 8 h » seul perd le soir.
        for part in Self.dayParts { drop(part) { followsHour(gap) && (!Self.afternoon.contains(part) || writesAfternoon(near: gap)) } }
        // « neuf heures trente minutes » → « 9 h 30 », « five minutes past nine » → « 9:05 » ; « vingt minutes » garde son unité.
        for index in gap.said where said.tokens[index].key == "min" {
            neutral[index - gap.said.lowerBound] = said.tokens[max(0, index - 4)..<index].contains { $0.key == "h" }
                || index + 1 < said.tokens.count && ["past", "to", "after", "before"].contains(said.tokens[index + 1].key)
        }
        // « half past seven » → « 7:30 », mais « past seven shops » garde son mot.
        for index in gap.said where index > 0 && said.tokens[index].key == "past" && index + 1 < said.tokens.count && said.tokens[index + 1].isNumber {
            let before = said.tokens[index - 1]
            neutral[index - gap.said.lowerBound] = before.isNumber || ["half", "quarter", "min"].contains(before.key)
        }
        if near.contains(where: { $0.unicodeScalars.contains { $0.properties.isEmojiPresentation } }) { return keys.map { _ in true } }
        return neutral
    }

    /// Mots à remettre, sans les marqueurs ni les répétitions qui les bordent : « prêts genre lundi » ne rend que « lundi ».
    private func trimmed(_ gap: Gap) -> Range<Int> {
        let neutral = neutralWords(gap), tokens = said.tokens
        func isDoubled(_ index: Int, by other: Int) -> Bool {
            tokens.indices.contains(other) && tokens[other].key == tokens[index].key && !isInCode(index)
        }
        var range = gap.said
        while let first = range.first, neutral[first - gap.said.lowerBound] || isDoubled(first, by: first - 1) { range.removeFirst() }
        while let last = range.last, neutral[last - gap.said.lowerBound] || isDoubled(last, by: last + 1) { range.removeLast() }
        return range
    }

    /// Texte écrit autour d'un écart, mots voisins compris.
    private func vicinity(_ gap: Gap) -> String {
        let start = gap.wrote.lowerBound > 0 ? wrote.words[wrote.tokens[gap.wrote.lowerBound - 1].words.lowerBound].range.location : 0
        let end = gap.wrote.upperBound < wrote.tokens.count
            ? NSMaxRange(wrote.words[wrote.tokens[gap.wrote.upperBound].words.upperBound].range) : wroteText.length
        return wroteText.substring(with: NSRange(location: start, length: max(0, end - start)))
    }

    private func followsHour(_ gap: Gap) -> Bool {
        said.tokens[max(0, gap.said.lowerBound - 4)..<gap.said.upperBound].contains { $0.key == "h" || $0.isNumber }
    }

    private func writesAfternoon(near gap: Gap) -> Bool {
        wrote.tokens[max(0, gap.wrote.lowerBound - 4)..<min(wrote.tokens.count, gap.wrote.upperBound + 2)].contains { token in
            token.key == "pm" || Int(token.digits).map { (12...24).contains($0) } == true
        }
    }

    private var hasList: Bool {
        (wroteText as String).split(separator: "\n").filter { line in
            let line = line.drop(while: \.isWhitespace)
            return line.hasPrefix("- ") || line.hasPrefix("• ") || line.hasPrefix("* ")
                || (line.first?.isNumber == true && line.drop(while: \.isNumber).first.map { ".)".contains($0) } == true)
        }.count >= 2
    }

    /// Numéros dits d'une liste (« 1. Vérifier les freins. 2. Gonfler… », « un, …, deux, … ») : la mise en lignes les rend.
    private var spokenMarkers: [Int] {
        // Un « 1. » qui ouvre le texte n'est déjà plus un jeton.
        let opened = saidText.range(of: #"^\s*1[.)]\s"#, options: .regularExpression).location == NSNotFound ? 0 : 1
        var found: [Int] = []
        for index in said.tokens.indices.dropLast() where said.tokens[index].writtenDigits == "\(opened + found.count + 1)" && said.tokens[index + 1].afterBreak {
            // « …, et trois, … »
            let start = index > 0 && ["et", "and"].contains(said.tokens[index - 1].key) ? index - 1 : index
            if start == 0 || said.tokens[start].afterBreak { found.append(index) }
        }
        return opened + found.count >= 2 ? found : []
    }

    /// La personne s'est reprise : « mardi, non, mercredi » n'écrit que « mercredi ». La marque suit ce qui est abandonné, et
    /// la suite est écrite ; ou elle ouvre le trou et ce qu'elle annonce est écrit juste avant (« trois enfants, enfin quatre »).
    private func isRetaken(_ gap: Gap, lost: [Int], gaps: [Gap]) -> Bool {
        let tokens = said.tokens, keys = tokens.map(\.key)
        // « D'abord…, et enfin… » : la fin d'une énumération, pas une reprise.
        let enumerates = keys.contains { ["abord", "ensuite", "puis"].contains($0) }
        func cue(_ index: Int) -> Int? {
            if keys[index] == "enfin", enumerates || (index > 0 && keys[index - 1] == "et") { return nil }
            guard let phrase = Self.cues.first(where: { index + $0.count <= keys.count && keys[index..<(index + $0.count)].elementsEqual($0) }) else { return nil }
            // « Attends-moi » demande d'attendre, « attends, mercredi » se reprend.
            if ["attends", "wait"].contains(phrase[0]), index + 1 < keys.count,
               ["moi", "nous", "le", "la", "les", "que", "de", "for", "me", "until"].contains(keys[index + 1]) { return nil }
            return phrase.count
        }
        let unwritten = { (index: Int) in gaps.contains { $0.said.contains(index) } }
        for index in gap.said.lowerBound..<min(tokens.count, gap.said.upperBound + 6) {
            // « … en panne. Ça sera jeudi, enfin non, vendredi » : la phrase d'avant n'est pas reprise.
            if index > gap.said.upperBound, (gap.said.upperBound..<index).contains(where: said.opensSentence) { break }
            guard let length = cue(index), unwritten(index) else { continue }
            let after = (index + length)..<max(index + length, gap.said.upperBound)
            // « … oublie tout ça, écris juste merci » : tout ce qui précède est annulé.
            if Self.cancellations.contains(tokens[index].key), after.count <= 6, index + length < tokens.count { return true }
            guard after.allSatisfy({ isLeftOver($0) }), lost.allSatisfy({ $0 >= retakenStart(index) }) else { continue }
            // Rien avant la marque dans ce trou : ce qu'elle annonce doit être écrit.
            if index == gap.said.lowerBound { return after.contains { !Self.isLight(tokens[$0].key) } }
            return (index + length) < tokens.count
        }
        return false
    }

    /// Début de ce qu'une marque de reprise peut annuler : sa phrase. Quand elle l'ouvre (« … mardi. Non, mercredi »), celles d'avant,
    /// sur huit mots au moins ; « En fait, … » n'y annule qu'une phrase qui se redit (« Il arrive lundi. En fait il arrive mardi. »).
    private func retakenStart(_ cue: Int) -> Int {
        let tokens = said.tokens
        func opening(_ index: Int) -> Int { (0...index).last(where: said.opensSentence) ?? 0 }
        var start = opening(cue)
        guard start > 0, (start..<cue).allSatisfy({ Self.cueWords.contains(tokens[$0].key) || OralMarkers.words.contains(tokens[$0].key) }) else { return start }
        let isDenied = cue + 1 < tokens.count && ["non", "no"].contains(tokens[cue + 1].key)
        if !isDenied, ["en", "enfin", "plutot", "actually", "rather"].contains(tokens[cue].key) {
            let next = tokens[cue...].prefix(12).map(\.key).filter { !Self.isLight($0) && !Self.cueWords.contains($0) && !Self.negations.contains($0) }
            guard tokens[opening(start - 1)..<start].contains(where: { next.contains($0.key) }) else { return start }
        }
        while start > 0, cue - start < 8 { start = opening(start - 1) }
        return start
    }

    /// Mot sans poids après une marque de reprise : petit mot, marqueur, autre marque, ou mot écrit ailleurs.
    private func isLeftOver(_ index: Int) -> Bool {
        let key = said.tokens[index].key
        return Self.isLight(key) || Self.cueWords.contains(key) || OralMarkers.words.contains(key) || ["oui", "yes"].contains(key)
            || wroteCount[key] != nil
    }

    /// Redite ou faux départ : ce qui manque est écrit juste à côté, ou la phrase recommence par les mêmes mots (« je voulais
    /// te dire, je voulais te demander »).
    private func isRepeated(_ gap: Gap, lost: [Int]) -> Bool {
        if answersQuestion(gap) { return false }
        let tokens = said.tokens
        if !said.opensSentence(gap.said.upperBound) {
            let restart = zip(gap.said, gap.said.upperBound..<tokens.count).prefix { tokens[$0].key == tokens[$1].key }.count
            if restart >= 2 { return true }
        }
        if lost.contains(where: { tokens[$0].numerator > 0 }) { return false }
        let reach = gap.said.count + 3
        let window = max(0, gap.wrote.lowerBound - reach)..<min(wrote.tokens.count, gap.wrote.upperBound + reach)
        return lost.allSatisfy { index in window.contains { WordKinship.sameFamily(tokens[index].key, wrote.tokens[$0].key) } }
    }

    /// « On ferme ? On ferme. » : la même phrase, une fois demandée, une fois affirmée. Ce n'est pas une redite.
    private func answersQuestion(_ gap: Gap) -> Bool {
        let count = gap.said.count, start = gap.said.lowerBound, end = gap.said.upperBound
        guard count > 0, said.opensSentence(start), end == said.tokens.count || said.opensSentence(end) else { return false }
        return [start - count, end].contains { twin in
            twin >= 0 && twin + count <= said.tokens.count && said.opensSentence(twin)
                && (0..<count).allSatisfy { said.tokens[twin + $0].key == said.tokens[start + $0].key }
                && asks(before: twin + count, in: said, saidText) != asks(before: end, in: said, saidText)
        }
    }

    /// Un point d'interrogation suit le mot qui précède `index`.
    private func asks(before index: Int, in form: SpokenForm, _ text: NSString) -> Bool {
        let from = NSMaxRange(form.tokens[index - 1].range)
        let to = index < form.tokens.count ? form.tokens[index].range.location : text.length
        return to > from && text.substring(with: NSRange(location: from, length: to - from)).contains("?")
    }

    // MARK: Nombres

    /// Au moins trois nombres dits à la suite : un code, un numéro, où un nombre dit deux fois compte deux fois.
    private func isInCode(_ index: Int) -> Bool {
        guard said.tokens[index].isNumber else { return false }
        var start = index, end = index + 1
        while start > 0, said.tokens[start - 1].isNumber, !said.tokens[start].afterBreak { start -= 1 }
        while end < said.tokens.count, said.tokens[end].isNumber, !said.tokens[end].afterBreak { end += 1 }
        return end - start >= 3
    }

    /// Nombres qu'une écriture fidèle peut contenir, d'après toutes les écoutes.
    private func spokenNumbers() -> Set<String> {
        guard wrote.tokens.contains(where: \.isNumber) else { return [] }
        return ([said] + hearings).reduce(into: []) { result, form in
            // « de » peut être un « deux » mal entendu, mais seulement là où il a été dit.
            for index in form.tokens.indices where form.tokens[index].isNumber || Self.homophones[form.tokens[index].key] == nil {
                result.formUnion(Self.values(of: index, in: form))
            }
        }
    }

    /// Valeurs qu'un jeton dit peut prendre une fois écrit : « novembre » → 11, « et quart » → 15, « moins dix » → 50. Celles qui ne
    /// valent qu'à une place portent sa marque : « ,5 » une décimale, « /26 » l'année d'une date, « h2 » une heure AM ou PM. « Vingt »
    /// n'est donc jamais « 2 », même si « trois kilos deux cents » donne « 3,2 kg ».
    private static func values(of index: Int, in form: SpokenForm) -> Set<String> {
        let token = form.tokens[index], previous = index > 0 ? form.tokens[index - 1].key : ""
        if let month = DateTimeWriter.monthsByName[token.key] { return ["\(month)"] }
        if let known = clockWords[token.key] {
            // Le « 2 » de « demi » ne s'écrit que sous une barre : « un litre et demi » n'est pas « 2,5 L ».
            return Set(known.flatMap { $0 < 5 && fractionWords.contains(token.key) ? ["/\($0)"] : ["\($0)", decimal("\($0)")] })
        }
        let digits = token.digits.isEmpty ? token.key : token.digits
        guard let value = Int(digits) else {
            if let value = romanValue(token.key) { return ["\(value)"] }
            return homophones[token.key].map { ["\($0)"] } ?? []
        }
        // « trois heures 1/4 » → « 3 h 15 », « 3/4 de litre » → « 0,75 L ».
        if let ratio = form.fraction(at: index) {
            return ["\(value)", "\(60 * ratio.numerator / ratio.denominator)", decimal("\(100 * ratio.numerator / ratio.denominator)")]
        }
        // « trois euros cinq » → « 3,05 € », « un mètre cinq » → « 1,05 m », mais « soixante-huit kilos cinq » → « 68,5 kg ».
        let isHundredth = value < 10 && ["euro", "dollar", "sterling", "m"].contains(previous)
        var values: Set<String> = ["\(value)", decimal(isHundredth ? "0\(value)" : digits)]
        if (1_900...2_099).contains(value) { values.insert("/" + DictationDateFormat.twoDigits(value % 100)) }
        // « trois novembre vingt-six » → « 03/11/2026 ».
        if (10...99).contains(value), index > 0, DateTimeWriter.monthsByName[previous] != nil || form.tokens[index - 1].isNumber {
            values.formUnion(["\(1_900 + value)", "\(2_000 + value)"])
        }
        if value < 60, ["moins", "to"].contains(previous) { values.insert("\(60 - value)") }
        let hours = value <= 24 ? hours(value, at: index, in: form) : []
        if !hours.isEmpty { values.remove("\(value)") }
        return values.union(hours)
    }

    /// Une heure dite, et ses autres écritures : « neuf heures moins le quart » → 8, « huit heures » près de « ce soir » → 20. « Trois
    /// heures de l'après-midi » ne vaut que 15 ou 3 PM ; sans moment du jour, « trois heures » reste 3. Vide pour un autre nombre.
    private static func hours(_ value: Int, at index: Int, in form: SpokenForm) -> Set<String> {
        let after = form.tokens[(index + 1)..<min(form.tokens.count, index + 9)].map(\.key), before = form.tokens[max(0, index - 6)..<index].map(\.key)
        let isTold = (before + after).contains(where: dayWords.contains)
        guard isTold || after.prefix(2).contains(where: ["h", "am", "pm"].contains) else { return [] }
        let isEarlier = after.dropFirst().first == "moins" || before.last == "to" && before.count > 1
        let rest = after.drop { $0 == "h" || $0.allSatisfy(\.isNumber) }
        let isAfternoon = value < 12 && afternoon.contains { rest.starts(with: $0) }
        var values = Set<String>()
        for hour in isEarlier ? [value, (value + 23) % 24] : [value] {
            values.insert("h\(hour % 12)")
            if !isAfternoon { values.insert("\(hour)") }
            if isTold { values.insert("\((hour + 12) % 24)") }
            if isTold, hour >= 12 { values.insert("\(hour == 12 ? 12 : hour - 12)") }
        }
        return value == 24 || value == 12 && after.first == "am" ? values.union(["0"]) : values
    }

    /// Chiffres d'une décimale : les zéros de fin ne s'y disent pas.
    private static func decimal(_ digits: String) -> String { "," + digits.reversed().drop { $0 == "0" }.reversed() }

    /// Valeurs d'un nombre écrit, avec la marque de sa place (`values(of:in:)`).
    private func writtenValues(_ index: Int) -> [String] {
        let token = wrote.tokens[index], value = SpokenForm.unpadded(token.digits), mark = glue(index)
        let after = wrote.tokens[(index + 1)..<min(wrote.tokens.count, index + 9)].map(\.key)
        // « 2,50 », mais pas le milieu de « 3.5.1 » ou de « 06.12.34 ».
        if [",", "."].contains(mark), glue(index - 1).isEmpty, glue(index + 1).isEmpty { return [Self.decimal(token.digits)] }
        var values = [value]
        if token.digits.count == 2 && ["-", "."].contains(mark) || mark == "/" { values.append("/" + token.digits) }
        if let hour = Int(value), hour <= 12, after.contains("am") || after.contains(where: Self.dayWords.contains) { values.append("h\(hour % 12)") }
        return values
    }

    /// Signe seul entre un nombre écrit et celui d'avant : « , » dans « 2,50 », « / » dans « 03/11 ».
    private func glue(_ index: Int) -> String {
        guard index > 0, index < wrote.tokens.count, wrote.tokens[index].isNumber, wrote.tokens[index - 1].isNumber || wrote.tokens[index - 1].key == "1",
              NSMaxRange(wrote.tokens[index - 1].range) == wrote.tokens[index].range.location - 1 else { return "" }
        let mark = wroteText.substring(with: NSRange(location: wrote.tokens[index].range.location - 1, length: 1))
        return mark.contains(where: \.isWhitespace) ? "" : mark
    }

    private func isSpoken(_ index: Int, in gap: Gap, numbers: Set<String>) -> Bool {
        // « 9h00 », « 3,00 € » : un zéro qui ne se dit pas.
        if Int(wrote.tokens[index].digits) == 0, index > 0, glue(index) != "" || wrote.tokens[index - 1].key == "h" { return true }
        // « 0,5 L » pour « 1/2 litre » : seule la décimale se dit.
        if Int(wrote.tokens[index].digits) == 0, [",", "."].contains(glue(index + 1)) {
            let near = gap.said.lowerBound..<min(said.tokens.count, gap.said.upperBound + 1), decimals = writtenValues(index + 1)
            if near.contains(where: { place in
                (said.fraction(at: place) != nil || Self.fractionWords.contains(said.tokens[place].key)) && !Self.values(of: place, in: said).isDisjoint(with: decimals)
            }) { return true }
        }
        let near = gap.said.reduce(into: numbers) { $0.formUnion(Self.values(of: $1, in: said)) }
        guard let value = writtenValues(index).first(where: near.contains) else {
            // Numéro ou code regroupé autrement : « 06 12 34 » pour « 0612 34 ».
            return regrouped(gap.said, gap.wrote) || regrouped(afterCue(gap.said), gap.wrote)
        }
        // Dit, mais ailleurs : seulement si aucun autre nombre n'était dit ici, ou après une reprise.
        let here = gap.said.filter { !said.tokens[$0].writtenDigits.isEmpty }
        guard !here.isEmpty, heardElsewhere(value) == false else { return true }
        if gap.said.contains(where: { Self.values(of: $0, in: said).contains(value) }) { return true }
        let local = max(0, gap.said.lowerBound - 3)..<min(said.tokens.count, gap.said.upperBound + 4)
        return local.contains { Self.cueWords.contains(said.tokens[$0].key) }
    }

    /// Ce qui suit la dernière marque de reprise d'un passage : « quatre deux sept, non pardon, quatre deux neuf un ».
    private func afterCue(_ range: Range<Int>) -> Range<Int> {
        guard let cue = range.last(where: { Self.cueWords.contains(said.tokens[$0].key) }), cue + 1 < range.upperBound else { return range }
        return (cue + 1)..<range.upperBound
    }

    private func heardElsewhere(_ value: String) -> Bool {
        hearings.contains { form in form.tokens.indices.contains { form.tokens[$0].isNumber && Self.values(of: $0, in: form).contains(value) } }
    }

    private func regrouped(_ heard: Range<Int>, _ written: Range<Int>) -> Bool {
        // « un » compte ici comme un chiffre : « quatre deux neuf un ».
        func digits(_ tokens: ArraySlice<SpokenForm.Token>) -> String {
            tokens.map { $0.digits.isEmpty && $0.key == "1" ? "1" : $0.digits }.joined()
        }
        let a = digits(said.tokens[heard]), b = digits(wrote.tokens[written])
        // « 2,05 » n'est pas « deux virgule cinq ».
        return !a.isEmpty && (a == b || SpokenForm.unpadded(a) == SpokenForm.unpadded(b) && written.first.map(glue) != ",")
    }

    /// Deux nombres dits une fois chacun, écrits dans l'autre ordre : « du quatorze au seize » → « du 16 au 14 ». « Dix heures dix »
    /// et « ten past nine » → « 9:10 » n'en sont pas.
    private func swapsNumbers() -> Bool {
        func places(_ form: SpokenForm) -> [String: Int] {
            let numbers = form.tokens.indices.filter { form.tokens[$0].isNumber && !form.tokens[$0].key.hasSuffix("e") }
            let counts = Dictionary(grouping: numbers) { form.tokens[$0].key }
            return counts.compactMapValues { $0.count == 1 ? $0[0] : nil }
        }
        let spoken = places(said), written = places(wrote).filter { spoken[$0.key] != nil }.sorted { $0.value < $1.value }.map(\.key)
        return zip(written, written.dropFirst()).contains { first, second in
            guard let a = spoken[first], let b = spoken[second], a > b else { return false }
            let between = said.tokens[(b + 1)..<a].map(\.key)
            guard !between.contains(where: { ["past", "after", "of"].contains($0) || Self.cueWords.contains($0) }) else { return false }
            return !hearings.contains { form in
                let heard = places(form)
                return heard[first].flatMap { x in heard[second].map { x < $0 } } ?? false
            }
        }
    }

    private func sameNumbers(_ heard: Range<Int>, _ written: Range<Int>) -> Bool {
        let a = said.tokens[heard], b = wrote.tokens[written]
        if a.contains(where: \.isNumber), b.contains(where: \.isNumber), regrouped(heard, written),
           (a + b).allSatisfy({ $0.isNumber || Self.isLight($0.key) || $0.key == "virgule" || $0.key == "point" }) { return true }
        guard written.count == 1, let token = b.first else { return false }
        let number = SpokenForm.unpadded(token.digits)
        if !token.isNumber {
            // « Louis quatorze » → « Louis XIV », « vingtième siècle » → « XXe siècle ».
            guard a.count == 1, let heard = a.first, let value = Self.homophones[token.key] ?? Self.romanValue(wroteText.substring(with: token.range))
            else { return false }
            return heard.digits == "\(value)"
        }
        guard a.dropLast().allSatisfy({ Self.isLight($0.key) || $0.key == "moins" }) else { return false }
        let values = Self.values(of: heard.upperBound - 1, in: said)
        if a.contains(where: { $0.key == "moins" }) { return Int(number).map { values.contains("\($0)") || values.contains("\(60 - $0)") } ?? false }
        return a.count == 1 && !values.isDisjoint(with: writtenValues(written.lowerBound))
    }

    /// Nombres remplacés un pour un : chacun reprend la valeur dite, sans toucher à ce qui l'entoure (« 15h30 » → « 14h30 »).
    private func swappedNumbers(_ foreign: [Int], in gap: Gap) -> [Edit]? {
        guard foreign.allSatisfy({ wrote.tokens[$0].isNumber }) else { return nil }
        func value(_ index: Int) -> String? {
            let token = said.tokens[index]
            if token.isNumber {
                // « deux heures de l'après-midi », moment non écrit : « 14 h ».
                let following = said.tokens[index..<min(said.tokens.count, index + 7)].map(\.key)
                if let hour = Int(token.digits), hour < 12, following.contains("h"),
                   following.contains(where: { Self.dayWords.contains($0) && wroteCount[$0] == nil }) { return "\(hour + 12)" }
                return token.digits
            }
            // « une heure » : un nombre, quand la correction en écrit un autre.
            return token.key == "1" ? "1" : (Self.clockWords[token.key]?.first ?? DateTimeWriter.monthsByName[token.key]).map(String.init)
        }
        let heard = gap.said.filter { value($0) != nil }, written = gap.wrote.filter { wrote.tokens[$0].isNumber }
        // « 3/4 de litre » ne se reprend pas chiffre à chiffre dans « 0,5 L ».
        guard heard.count == written.count, !heard.contains(where: { said.fraction(at: $0) != nil }) || written.contains(where: { glue($0) == "/" }) else { return nil }
        return zip(heard, written).filter { foreign.contains($0.1) }.map { heard, written in
            let token = wrote.tokens[written], spoken = said.tokens[heard]
            let current = wroteText.substring(with: token.range)
            // Chiffres ou lettres : l'écriture choisie par la correction reste.
            guard current.first?.isNumber == true, spoken.isNumber || !sameNext(heard, written) else {
                let word = saidText.substring(with: spoken.range)
                return Edit(range: token.range, text: current.first?.isUppercase == true ? Self.capitalized(word) : word)
            }
            let suffix = current.drop { $0.isNumber || $0.isWhitespace }, mark = glue(written)
            var digits = value(heard) ?? spoken.digits
            if mark == ",", let decimal = Self.values(of: heard, in: said).first(where: { $0.hasPrefix(",") }) {
                digits = String(decimal.dropFirst())
            } else if digits.count == 1, token.digits.count == 2, !mark.isEmpty || written > 0 && wrote.tokens[written - 1].key == "h" {
                // « 10h50 » pour « dix heures cinq » → « 10h05 ».
                digits = "0" + digits
            }
            return Edit(range: token.range, text: digits + suffix)
        }
    }

    /// « un peu » écrit « 2 peu » : devant le même mot, l'article reste un mot.
    private func sameNext(_ heard: Int, _ written: Int) -> Bool {
        guard heard + 1 < said.tokens.count, written + 1 < wrote.tokens.count else { return false }
        return saidText.substring(with: said.tokens[heard + 1].range).lowercased() == wroteText.substring(with: wrote.tokens[written + 1].range).lowercased()
    }

    /// « XIV » → 14, « XXe » → 20. Seulement comparé à un nombre dit : « CV » ou « CI » restent des sigles.
    static func romanValue(_ text: String) -> Int? {
        let letters = text.uppercased(), numeral = letters.hasSuffix("ÈME") ? letters.dropLast(3) : letters.hasSuffix("E") ? letters.dropLast() : letters[...]
        let values: [Character: Int] = ["I": 1, "V": 5, "X": 10, "L": 50, "C": 100]
        let digits = numeral.compactMap { values[$0] }
        guard !digits.isEmpty, digits.count == numeral.count else { return nil }
        return digits.indices.reduce(0) { $0 + ($1 + 1 < digits.count && digits[$1] < digits[$1 + 1] ? -digits[$1] : digits[$1]) }
    }

    // MARK: Négations

    /// Un « ne » que ni la dictée ni la phrase ne justifient : « y a du pain » → « il n'y a du pain ».
    private func unspokenNegations(removing faults: [Gap], edits: [Edit]) -> [Edit] {
        guard wrote.particles.count > said.particles.count else { return [] }
        return wrote.particles.compactMap { particle in
            var before = particle.next - 1
            while before >= 0, before > particle.next - 9 {
                if ["personne", "rien", "aucun", "aucune", "jamais", "ni", "nul", "nulle", "pas"].contains(wrote.tokens[before].key) { return nil }
                if wrote.tokens[before].afterBreak { break }
                before -= 1
            }
            var index = particle.next
            while index < wrote.tokens.count, index < particle.next + 12, index == particle.next || !wrote.tokens[index].afterBreak {
                let removed = faults.contains { $0.wrote.contains(index) }
                if !removed, Self.negativePartners.contains(wrote.tokens[index].key) { return nil }
                index += 1
            }
            if edits.contains(where: { NSIntersectionRange($0.range, particle.range).length > 0 }) { return nil }
            return Edit(range: NSRange(location: particle.range.location, length: min(particle.range.length, wroteText.length - particle.range.location)), text: "")
        }
    }

    // MARK: Remise en place

    /// Écarts à réparer, étendus à des mots entiers des deux côtés, réunis quand ils se touchent.
    private func merged(_ faults: [Gap], gaps: [Gap]) -> [Gap] {
        func splitsWord(_ form: SpokenForm, _ index: Int) -> Bool {
            index > 0 && index < form.tokens.count && form.tokens[index - 1].words.upperBound == form.tokens[index].words.lowerBound
        }
        var result: [Gap] = []
        for fault in faults {
            var gap = fault
            while splitsWord(said, gap.said.lowerBound) || splitsWord(wrote, gap.wrote.lowerBound) {
                if let previous = gaps.last(where: { $0.said.upperBound == gap.said.lowerBound && $0.wrote.upperBound == gap.wrote.lowerBound && $0 != gap }) {
                    (gap.said, gap.wrote) = (previous.said.lowerBound..<gap.said.upperBound, previous.wrote.lowerBound..<gap.wrote.upperBound)
                } else {
                    guard gap.said.lowerBound > 0, gap.wrote.lowerBound > 0 else { break }
                    (gap.said, gap.wrote) = ((gap.said.lowerBound - 1)..<gap.said.upperBound, (gap.wrote.lowerBound - 1)..<gap.wrote.upperBound)
                }
            }
            while splitsWord(said, gap.said.upperBound) || splitsWord(wrote, gap.wrote.upperBound) {
                if let next = gaps.first(where: { $0.said.lowerBound == gap.said.upperBound && $0.wrote.lowerBound == gap.wrote.upperBound && $0 != gap }) {
                    (gap.said, gap.wrote) = (gap.said.lowerBound..<next.said.upperBound, gap.wrote.lowerBound..<next.wrote.upperBound)
                } else {
                    guard gap.said.upperBound < said.tokens.count, gap.wrote.upperBound < wrote.tokens.count else { break }
                    (gap.said, gap.wrote) = (gap.said.lowerBound..<(gap.said.upperBound + 1), gap.wrote.lowerBound..<(gap.wrote.upperBound + 1))
                }
            }
            if let last = result.last, last.said.upperBound >= gap.said.lowerBound, last.wrote.upperBound >= gap.wrote.lowerBound {
                result[result.count - 1].said = last.said.lowerBound..<max(last.said.upperBound, gap.said.upperBound)
                result[result.count - 1].wrote = last.wrote.lowerBound..<max(last.wrote.upperBound, gap.wrote.upperBound)
            } else {
                result.append(gap)
            }
        }
        return result
    }

    private func edit(for gap: Gap) -> Edit? {
        guard !gap.wrote.isEmpty else { return insertion(gap) }
        guard !gap.said.isEmpty else { return removal(gap.wrote) }
        // Phrase entière perdue devant un petit mot ajouté (« Il faut… ») : elle revient, et l'ajout reste s'il a une suite.
        if gap.wrote.upperBound < wrote.tokens.count, said.opensSentence(gap.said.lowerBound), said.opensSentence(gap.said.upperBound),
           wrote.opensSentence(gap.wrote.lowerBound), gap.wrote.allSatisfy({ Self.isLight(wrote.tokens[$0].key) }) {
            return insertion(Gap(said: gap.said, wrote: gap.wrote.lowerBound..<gap.wrote.lowerBound))
        }
        let first = wrote.words[wrote.tokens[gap.wrote.lowerBound].words.lowerBound]
        let last = wrote.words[wrote.tokens[gap.wrote.upperBound - 1].words.upperBound]
        let range = NSRange(location: first.range.location, length: NSMaxRange(last.range) - first.range.location)
        // Un passage qui franchit une ligne joindrait deux éléments d'une liste.
        guard !wroteText.substring(with: range).contains(where: \.isNewline) else { return nil }
        var closing = String(last.text.reversed().prefix(while: Self.closingMarks.contains).reversed())
        // Fin de texte coupée : le point dit revient avec les mots.
        if closing.isEmpty, gap.wrote.upperBound == wrote.tokens.count, gap.said.upperBound == said.tokens.count, last.range == wrote.words.last?.range {
            closing = String(said.words[said.tokens[gap.said.upperBound - 1].words.upperBound].text.reversed().prefix(while: Self.closingMarks.contains).reversed())
        }
        let opening = first.text.prefix(while: Self.openingMarks.contains)
        var words = phrase(gap.said)
        words = first.opensSentence && first.text.first(where: \.isLetter)?.isUppercase == true ? Self.capitalized(words)
            : lowercasedStart(words, of: gap.said.lowerBound)
        return Edit(range: range, text: opening + words + closing)
    }

    /// Mots ajoutés, retirés avec l'espace qui les précède, ou qui les suit en début de texte.
    private func removal(_ tokens: Range<Int>) -> Edit? {
        var opening = wrote.tokens[tokens.lowerBound].words.lowerBound, last = wrote.tokens[tokens.upperBound - 1].words.upperBound
        let next = tokens.upperBound < wrote.tokens.count ? wrote.words[wrote.tokens[tokens.upperBound].words.lowerBound] : nil
        var closing = String(wrote.words[last].text.reversed().prefix(while: Self.closingMarks.contains).reversed())
        // « et toi ? » : le signe isolé part avec les mots.
        while last + 1 < wrote.words.count, wrote.words[last + 1].text.allSatisfy(Self.closingMarks.contains) {
            last += 1
            closing += " " + wrote.words[last].text
        }
        // « Martine », (Martine) : ce qui entoure les mots part avec eux.
        if closing.contains(where: Self.closers.contains) {
            if opening > 0, wrote.words[opening - 1].text.allSatisfy(Self.openingMarks.contains) { opening -= 1 }
            if wrote.words[opening].text.first.map(Self.openingMarks.contains) == true {
                closing = closing.filter { !Self.closers.contains($0) && $0 != " " }
            }
        }
        let first = wrote.words[opening], end = NSMaxRange(wrote.words[last].range)
        var start = first.range.location
        // Un passage qui franchit une ligne joindrait deux éléments d'une liste.
        guard !wroteText.substring(with: NSRange(location: start, length: end - start)).contains(where: \.isNewline) else { return nil }
        // Seuls sur leur ligne, puce comprise : la ligne entière disparaît.
        let line = wroteText.lineRange(for: NSRange(location: start, length: end - start))
        let marker = wroteText.substring(with: NSRange(location: line.location, length: start - line.location))
        if line.length < wroteText.length, wroteText.substring(from: end).prefix(while: { !$0.isNewline }).allSatisfy(\.isWhitespace),
           marker.range(of: #"^\s*(?:(?:[-•*]|\d+[.)])\s+)?$"#, options: .regularExpression) != nil {
            start = line.location
            while start > 0, Unicode.Scalar(wroteText.character(at: start - 1)).map(CharacterSet.whitespacesAndNewlines.contains) == true { start -= 1 }
            if start > 0 { return Edit(range: NSRange(location: start, length: end - start), text: "") }
        }
        // Ils ouvraient une phrase que la suite continue : elle l'ouvre à son tour.
        if first.opensSentence, let next, !next.opensSentence {
            let initial = wroteText.rangeOfComposedCharacterSequence(at: next.range.location)
            return Edit(range: NSRange(location: start, length: NSMaxRange(initial) - start), text: wroteText.substring(with: initial).uppercased())
        }
        // En tête du texte ou d'une ligne, c'est l'espace d'après qui part.
        if start == 0 || wroteText.substring(with: NSRange(location: start - 1, length: 1)).first?.isNewline == true {
            return next.map { Edit(range: NSRange(location: start, length: $0.range.location - start), text: "") }
        }
        let before = wordBefore(tokens.lowerBound)?.text.last
        // Leur phrase s'en va entière ; sinon son point remplace la virgule qui les précédait (« au garage, Martine. »).
        if first.opensSentence { closing = "" }
        let replaced = !closing.isEmpty && before.map({ Self.closingMarks.contains($0) && !Self.closers.contains($0) }) == true ? 2 : 1
        return Edit(range: NSRange(location: start - replaced, length: end - start + replaced), text: closing)
    }

    /// Mots perdus remis à leur place : une phrase entière entre deux phrases, sinon la suite du mot écrit qui les précédait.
    private func insertion(_ gap: Gap) -> Edit? {
        let opens = said.opensSentence(gap.said.lowerBound), closes = said.opensSentence(gap.said.upperBound)
        let previous = wordBefore(gap.wrote.lowerBound)
        let next = gap.wrote.lowerBound < wrote.tokens.count ? wrote.words[wrote.tokens[gap.wrote.lowerBound].words.lowerBound] : nil
        let words = phrase(gap.said)
        guard !words.isEmpty else { return nil }
        if opens, closes || previous == nil || next != nil {
            let mark = said.words[said.tokens[gap.said.upperBound - 1].words.upperBound].text.reversed().prefix(while: Self.closingMarks.contains)
            let sentence = Self.capitalized(words) + (closes ? (mark.isEmpty ? "." : String(mark.reversed()))
                : mark.first.map { ",;:".contains($0) } == true ? String(mark.reversed()) : "")
            guard let previous else {
                guard let next else { return nil }
                // La suite n'ouvre plus la phrase : sa majuscule tombe, sauf pour un nom.
                let first = wroteText.substring(with: next.range)
                return Edit(range: next.range, text: sentence + " " + (closes ? first : lowercasedWritten(first, at: gap.wrote.lowerBound)))
            }
            if closes {
                let ended = previous.text.last.map { ".!?…:»”\"".contains($0) } ?? false
                return Edit(range: NSRange(location: NSMaxRange(previous.range), length: 0), text: (ended ? " " : ". ") + sentence)
            }
            if let next {
                return Edit(range: next.range, text: sentence + " " + lowercasedWritten(wroteText.substring(with: next.range), at: gap.wrote.lowerBound))
            }
        }
        guard let previous else { return nil }
        let marks = previous.text.reversed().prefix(while: Self.closingMarks.contains).count
        // La virgule dite avant ces mots revient avec eux.
        let before = gap.said.lowerBound > 0 ? said.words[said.tokens[gap.said.lowerBound - 1].words.upperBound].text.last : nil
        let joint = before.map { ",;:".contains($0) && !previous.text.hasSuffix(String($0)) ? String($0) : "" } ?? ""
        // Une phrase coupée ici par la correction garde son point : les mots remis ouvrent la suivante.
        let splits = !closes && next != nil && previous.text.last.map { ".!?…".contains($0) } == true
        // « à deux heures de l'après-midi, dis-le » : dits d'une traite, ces mots passent avant la virgule écrite.
        let keepsOwnMark = splits || said.tokens[gap.said.lowerBound].afterBreak && previous.text.last.map { ",;:".contains($0) } ?? false
        let location = NSMaxRange(previous.range) - (keepsOwnMark ? 0 : marks)
        let text = splits ? Self.capitalized(words) : lowercasedStart(words, of: gap.said.lowerBound)
        return Edit(range: NSRange(location: location, length: 0), text: (keepsOwnMark ? "" : joint) + " " + text)
    }

    /// Dernier mot écrit avant un jeton, signe isolé compris (« transporteur ? »).
    private func wordBefore(_ token: Int) -> SpokenForm.Word? {
        guard token > 0 else { return nil }
        var index = wrote.tokens[token - 1].words.upperBound
        let end = token < wrote.tokens.count ? wrote.tokens[token].words.lowerBound : wrote.words.count
        while index + 1 < end, wrote.words[index + 1].text.allSatisfy(Self.closingMarks.contains) { index += 1 }
        return wrote.words[index]
    }

    /// Mots dits d'un écart, sans hésitation ni ponctuation autour.
    private func phrase(_ range: Range<Int>) -> String {
        let words = said.tokens[range.lowerBound].words.lowerBound...said.tokens[range.upperBound - 1].words.upperBound
        var texts = words.map { said.words[$0].text }.filter { !TranscriptEquivalence.fillers.contains(CorrectionLearner.key($0)) }
        guard !texts.isEmpty else { return "" }
        texts[0] = String(texts[0].drop(while: Self.openingMarks.contains))
        let last = texts[texts.count - 1]
        texts[texts.count - 1] = String(last.dropLast(last.reversed().prefix(while: Self.closingMarks.contains).count))
        return texts.filter { !$0.isEmpty }.joined(separator: " ")
    }

    private func lowercasedStart(_ phrase: String, of token: Int) -> String {
        said.opensSentence(token) && !isName(said.tokens[token].key) ? Self.lowercased(phrase) : phrase
    }

    private func lowercasedWritten(_ word: String, at token: Int) -> String {
        wrote.opensSentence(token) && !isName(wrote.tokens[token].key) ? Self.lowercased(word) : word
    }

    /// Nom : écrit ailleurs avec une majuscule au milieu d'une phrase, ou terme du dictionnaire.
    private func isName(_ key: String) -> Bool {
        if key == "i" || terms.personal.contains(key) { return true }
        return [(said, saidText), (wrote, wroteText)].contains { form, text in
            form.tokens.indices.contains { index in
                form.tokens[index].key == key && !form.opensSentence(index)
                    && text.substring(with: form.tokens[index].range).first?.isUppercase == true
            }
        }
    }

    private static func capitalized(_ text: String) -> String { text.prefix(1).uppercased() + text.dropFirst() }
    private static func lowercased(_ text: String) -> String {
        // Un sigle garde ses capitales.
        guard text.dropFirst().first?.isUppercase != true else { return text }
        return text.prefix(1).lowercased() + text.dropFirst()
    }
}
