import Foundation

/// Nombres dits l'un derrière l'autre, sans rien entre eux : une fourchette (« dix quinze minutes »), un score (« six trois six
/// deux »), une formation (« quatre deux trois un »), une fièvre (« trente-neuf cinq »), des jours (« les cinq, six et sept mars »).
extension DictatedNumbers {
    mutating func readPairs(_ index: Int) -> Int? {
        if isNew(index) || isRoundQuantity(index) || isName(index) { return index + 1 }
        return readFormation(index) ?? readSets(index) ?? readDrawnScore(index) ?? readScreen(index) ?? readFever(index) ?? readApproximation(index) ?? readScaledRange(index) ?? readDays(index)
    }

    // MARK: Ce qui n'est pas un compte

    /// « un ordinateur tout neuf à mille euros », « quoi de neuf à dix heures » : l'adjectif.
    private func isNew(_ index: Int) -> Bool {
        guard !english, spoken.text(index).lowercased() == "neuf" else { return false }
        let before = previous(index)
        if next(index + 1) == "sur" { return false }
        if ["tout", "flambant", "comme", "remis", "quasi", "presque", "etat"].contains(before) || before == "de" && ["quoi", "rien"].contains(previous(index, 2)) { return true }
        // « un appartement neuf à dix minutes » : le nom est au singulier.
        return before.count > 3 && !"sxz".contains(before.last ?? " ") && !labels.contains(before) && ["un", "le", "mon", "ton", "son", "ce", "du", "au"].contains(previousText(index, 2))
    }

    /// « a few hundred », « several thousand », « quelques mille » : une quantité, pas 100.
    private func isRoundQuantity(_ index: Int) -> Bool {
        ["hundred", "thousand", "cent", "cents", "mille"].contains(spoken.text(index).lowercased())
            && ["few", "several", "couple", "many", "half", "quelques", "plusieurs"].contains(previous(index))
    }

    /// « La guerre de Cent Ans », « le Quinze de France », « les Cent-Jours » : la capitale en fait un nom ; « un mille-pattes », « un
    /// soixante-huitard » : le trait d'union, un mot.
    private func isName(_ index: Int) -> Bool {
        guard isSpelled(index..<(index + 1)), !english else { return false }
        let written = spoken.text(index)
        if index + 1 < spoken.count, ["-", "‑"].contains(spoken.gap(index + 1)), !spoken.tokens[index + 1].isNumber { return true }
        return written.first?.isUppercase == true && !opensSentence(index) && spoken.follows(index) && !isOrdinal(index) && !labels.contains(previous(index))
            && written.dropFirst().allSatisfy { !$0.isUppercase }
    }

    /// Un mot suivi d'une quantité en lettres (« a few hundred ») ne la lit pas.
    func isQuantity(_ index: Int) -> Bool { isRoundQuantity(index) }

    private func previousText(_ index: Int, _ distance: Int) -> String {
        previous(index, distance).isEmpty ? "" : spoken.text(index - distance).lowercased()
    }

    // MARK: Fourchettes

    /// « dix quinze minutes » → « 10-15 minutes », « deux cents trois cents euros » → « 200-300 euros ».
    private mutating func readApproximation(_ index: Int) -> Int? {
        guard let first = value(index), let second = number(index + 1), first > 1, isSpelled(index..<(index + 1)), isSpelled((index + 1)..<(index + 2)), !isGlued(index), !isGlued(index + 1),
              !(spoken.follows(index) && count(index - 1) != nil), number(index + 2) == nil, isUnit(index + 2) || first >= 10 && countsNoun(index + 1), !isSecret(index), previous(index) != "h" else { return nil }
        let step = [1_000, 100, 10, 5, 1].first { first % $0 == 0 && second % $0 == 0 && first >= $0 } ?? 1
        // Deux nombres voisins : « deux trois », « dix quinze », « vingt trente », « cent cinquante deux cents ».
        guard second > first, second <= first * 2, step > 1 || second == first + 1, step != 5 || second - first <= 10 else { return nil }
        write(index..<(index + 2), first < 1_000 ? "\(first)-\(second)" : numbers.grouped("\(first)", english: english) + (english ? " to " : " à ") + numbers.grouped("\(second)", english: english))
        return index + 2
    }

    /// « deux ou trois cents euros » → « 200 ou 300 euros », « two to three thousand » → « 2,000 to 3,000 » : l'échelle vaut pour les deux.
    private mutating func readScaledRange(_ index: Int) -> Int? {
        guard let first = value(index), (2...9).contains(first), ["a", "ou", "et", "to", "or", "and"].contains(next(index + 1)), let second = number(index + 2),
              isSpelled(index..<(index + 1)), isSpelled((index + 2)..<(index + 3)), next(index + 1) != "et" || previous(index) == "entre", next(index + 1) != "and" || previous(index) == "between",
              let scale = [1_000, 100].first(where: { second % $0 == 0 && (2...9).contains(second / $0) }), (1...3).contains(second / scale - first) else { return nil }
        let symbol = english ? ["dollar": "$", "euro": "€", "sterling": "£"][next(index + 3)] ?? "" : ""
        write(index..<(index + 1), symbol + numbers.grouped("\(first * scale)", english: english))
        write((index + 2)..<(index + 3), numbers.grouped("\(second)", english: english))
        return index + 3
    }

    /// « les cinq, six et sept mars » → « les 5, 6 et 7 mars » : le mois vaut pour tous les jours.
    private mutating func readDays(_ index: Int) -> Int? {
        guard !english, ["les", "le", "des"].contains(previous(index)), !isOrdinal(index) || spoken.key(index) == "1e" else { return nil }
        var days = [index], end = index + 1
        while end < spoken.count {
            let isLinked = ["et", "ou"].contains(next(end)), place = isLinked ? end + 1 : end
            guard place < spoken.count, let day = value(place), (1...31).contains(day), isLinked ? spoken.follows(place) : spoken.gap(place).allSatisfy({ ", ".contains($0) }) else { break }
            days.append(place)
            end = place + 1
        }
        guard days.count > 2, DateTimeWriter.monthsByName[next(end)] != nil else { return nil }
        for (position, day) in days.enumerated() {
            let number = spoken.key(day) == "1e" ? "1er" : spoken.tokens[day].digits, isJoined = position > 0 && spoken.gap(day).allSatisfy(\.isWhitespace) && spoken.key(day - 1) != "et" && spoken.key(day - 1) != "ou"
            if isJoined { edits.append((NSRange(location: spoken.end(day - 1), length: spoken.end(day) - spoken.end(day - 1)), ", " + number)) } else if spoken.text(day) != number { write(day..<(day + 1), number) }
        }
        return end + 1
    }

    // MARK: Scores

    /// « gagné six trois six deux » → « 6-3, 6-2 » : des sets.
    private mutating func readSets(_ index: Int) -> Int? {
        guard isNear(index, Self.playing.union(["set", "sets"]), within: 8), !["de", "entre"].contains(previous(index)) else { return nil }
        var end = index, sets: [String] = []
        while let ours = end == index ? count(end) : nextCount(end), let theirs = nextCount(end + 1), isSet(ours, theirs) {
            sets.append("\(ours)-\(theirs)")
            end += 2
        }
        guard sets.count > 1, end > index, !(spoken.follows(end) && count(end) != nil), closesScore(end), isSpelled(index..<end) else { return nil }
        write(index..<end, sets.joined(separator: ", "))
        return end
    }
    private func isSet(_ ours: Int, _ theirs: Int) -> Bool {
        let (low, high) = (min(ours, theirs), max(ours, theirs))
        return high == 6 && low <= 4 || high == 7 && (5...6).contains(low)
    }

    /// « on a fait un un à Marseille », « perdu trois un à domicile » → « 1-1 », « 3-1 ».
    private mutating func readDrawnScore(_ index: Int) -> Int? {
        guard !english, let ours = count(index), let theirs = nextCount(index + 1), ours <= 20, theirs <= 20, isSpelled(index..<(index + 2)) || ours == 1 && theirs == 1,
              nextCount(index + 2) == nil, !(spoken.follows(index) && count(index - 1) != nil), closesScore(index + 2) else { return nil }
        let isScore = Self.playing.contains(previous(index)) || ours == theirs && (["fait", "fini", "finit", "termine", "sur"].contains(previous(index)) || isNear(index, ["score", "nul", "match", "resultat"]))
            || isNear(index, ["score", "resultat"], within: 3)
        guard isScore else { return nil }
        write(index..<(index + 2), "\(ours)-\(theirs)")
        return index + 2
    }

    /// Le score est dit : la phrase s'arrête, ou dit où, quand et contre qui.
    func closesScore(_ index: Int) -> Bool {
        closesNumber(index) || weekdays.contains(next(index)) || ["contre", "face", "hier", "ce", "demain", "aujourd", "a", "au", "chez", "apres", "avant", "against", "yesterday", "last", "tonight", "today"].contains(next(index))
    }

    /// « on joue en quatre deux trois un » → « 4-2-3-1 » : dix joueurs.
    private mutating func readFormation(_ index: Int) -> Int? {
        var end = index, lines: [Int] = []
        while let line = end == index ? count(end) : nextCount(end), line < 7 { lines.append(line); end += 1 }
        guard (3...5).contains(lines.count), lines.reduce(0, +) == 10, isSpelled(index..<end), next(end).isEmpty || closesNumber(end),
              ["en", "a", "in"].contains(previous(index)) && isNear(index, Self.lining, within: 8) || isNear(index, ["formation", "systeme", "dispositif", "schema", "tactique"], within: 6) || previous(index) == "en" && index < 4 else { return nil }
        write(index..<end, lines.map(String.init).joined(separator: "-"))
        return end
    }
    private static let lining = words("joue jouer jouent jouons joues jouait passe passer passent aligne aligner aligne play plays playing equipe coach")

    /// « Le seize neuf est plus large » : un format d'image, pas le 16 septembre.
    private mutating func readScreen(_ index: Int) -> Int? {
        guard !english, let width = value(index), let height = number(index + 1), [16: 9, 21: 9, 9: 16][width] == height, isSpelled(index..<(index + 2)), number(index + 2) == nil,
              ["en", "format", "ratio"].contains(previous(index)) || sentence(around: index).contains(where: { Self.framing.contains(spoken.key($0)) }) else { return nil }
        write(index..<(index + 2), "\(width)/\(height)")
        return index + 2
    }
    private static let framing = words("large ecran ecrans format formats image images video videos ratio cinema cadre cadrage resolution photo photos bandes carre vertical horizontal")

    /// « trente-neuf cinq de fièvre » → « 39,5 de fièvre », « dix-neuf degrés cinq » → « 19,5 degrés ».
    private mutating func readFever(_ index: Int) -> Int? {
        guard !english, let whole = value(index), !isGlued(index) else { return nil }
        if (34...42).contains(whole), let tenth = number(index + 1), tenth < 10, number(index + 2) == nil, isSpelled(index..<(index + 2)),
           next(index + 2) == "de" && ["fievre", "temperature"].contains(next(index + 3)) || isNear(index, ["fievre", "temperature"], within: 6) && closesNumber(index + 2) {
            write(index..<(index + 2), "\(whole),\(tenth)")
            return index + 2
        }
        guard next(index + 1) == "degre", let tenth = number(index + 2), tenth < 10, number(index + 3) == nil, closesNumber(index + 3), isSpelled((index + 2)..<(index + 3)) else { return nil }
        write(index..<(index + 3), "\(whole),\(tenth) " + spoken.text(index + 1))
        return index + 3
    }
}
