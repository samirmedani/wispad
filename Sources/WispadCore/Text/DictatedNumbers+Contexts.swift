import Foundation

/// Nombres que leur entourage suffit à lire : âge, durée, fourchette, note, score, calcul, dimensions, prix, adresse, code. Chaque
/// lecture rend le jeton où reprendre, ou nil si ce n'est pas elle. Conventions : Office québécois de la langue française pour les
/// durées, âges et mesures en chiffres ; un nombre isolé jusqu'à dix, dans une phrase courante, suit le réglage.
extension DictatedNumbers {
    mutating func readContext(_ index: Int) -> Int? {
        if let end = readPairs(index) { return end }
        if let end = readDecade(index) ?? readHeight(index) ?? readOrdinal(index) ?? readAlways(index) ?? readThousands(index) ?? readCalculation(index) { return end }
        if let end = readScore(index) ?? readMark(index) ?? readSize(index) ?? readYears(index) { return end }
        if let end = readNumericDate(index) ?? readPrice(index) ?? readDuration(index) ?? readRange(index) { return end }
        if let end = readAge(index) ?? readAddress(index) ?? readPostcode(index) { return end }
        return readSecret(index) ?? readSymbolicUnit(index)
    }

    // MARK: Outils

    /// Valeur du jeton, « un » compris.
    func count(_ index: Int) -> Int? { value(index) ?? (index < spoken.count && spoken.key(index) == "1" ? 1 : nil) }
    func nextCount(_ index: Int) -> Int? { spoken.follows(index) ? count(index) : nil }

    /// Un de ces mots précède dans la phrase, à cette distance au plus.
    func isNear(_ index: Int, _ words: Set<String>, within distance: Int = 5) -> Bool {
        let start = max(sentence(around: index).lowerBound, index - distance)
        return start < index && (start..<index).contains { words.contains(spoken.key($0)) }
    }

    private mutating func writeDigits(_ index: Int) {
        guard isSpelled(index..<(index + 1)) || spoken.key(index) == "1", let value = count(index), spoken.text(index) != "\(value)" else { return }
        write(index..<(index + 1), "\(value)")
    }

    // MARK: Rang

    /// « quinzième étage » → « 15e étage », « vingt et unième siècle » → « XXIe siècle » ; « troisième fois », « deux centièmes » restent.
    private mutating func readOrdinal(_ index: Int) -> Int? {
        guard isOrdinal(index), !isForeign(index), let value = Int(spoken.tokens[index].digits), value > 0 else { return nil }
        let after = next(index + 1), written = spoken.text(index), range = index..<(index + 1)
        if !english, after == "siecle", value <= 21 {
            write(range, Self.roman(value) + (value == 1 ? "er" : "e"))
            return index + 1
        }
        // « 3ème », « 1ère » de la transcription : l'abréviation juste est « 3e », « 1re ».
        if !english, let suffix = Self.longSuffixes[CorrectionLearner.key(String(written.drop(while: \.isNumber)))], written.first?.isNumber == true {
            write(range, "\(value)" + suffix)
            return index + 1
        }
        // « les cent premières pages » : un compte, puis un rang.
        let words = written.split(whereSeparator: \.isWhitespace).map(String.init)
        if let last = words.last, words.count > 1, isSpelled(range), ["premier", "first"].contains(where: CorrectionLearner.key(last).hasPrefix), value > 1 {
            guard value > 11 || !numbers.smallNumbersInWords else { return index + 1 }
            write(range, "\(value - 1) \(last)")
            return index + 1
        }
        guard isSpelled(range), !["1", "a"].contains(previous(index)), previous(index).last?.isNumber != true, english || !written.hasSuffix("s") else { return nil }
        if !english, after == "arrondissement" {
            write(range, value == 1 ? "1er" : "\(value)e")
            return index + 1
        }
        // « Pour la centième fois » : une façon de parler.
        guard value > 10, value < 100 || !["fois", "time"].contains(after), DateTimeWriter.monthsByName[after] == nil else { return nil }
        write(range, "\(value)" + (english ? Self.englishSuffix(value) : "e"))
        return index + 1
    }

    private static let longSuffixes = ["eme": "e", "ieme": "e", "emes": "es", "iemes": "es", "ere": "re", "iere": "re"]

    static func englishSuffix(_ value: Int) -> String {
        (11...13).contains(value % 100) ? "th" : ["1": "st", "2": "nd", "3": "rd"][String(value % 10)] ?? "th"
    }

    static func roman(_ value: Int) -> String {
        var rest = value, text = ""
        for (amount, letters) in [(10, "X"), (9, "IX"), (5, "V"), (4, "IV"), (1, "I")] {
            while rest >= amount { text += letters; rest -= amount }
        }
        return text
    }

    // MARK: Temps

    /// « nineteen nineties » → « 1990s », « eighteen seventies » → « 1870s ».
    private mutating func readDecade(_ index: Int) -> Int? {
        // « 20 twenties » : des billets, sauf dit en lettres.
        guard english, let century = value(index), (17...19).contains(century) || century == 20 && isSpelled(index..<(index + 1)), spoken.follows(index + 1),
              let decade = Self.decades.firstIndex(of: spoken.text(index + 1).lowercased()) else { return nil }
        write(index..<(index + 2), "\(century)\(decade + 1)0s")
        return index + 2
    }
    private static let decades = ["tens", "twenties", "thirties", "forties", "fifties", "sixties", "seventies", "eighties", "nineties"]

    /// « six foot two » → « 6 foot 2 » : pieds et pouces se lisent ensemble.
    private mutating func readHeight(_ index: Int) -> Int? {
        guard english, let feet = value(index), (3...8).contains(feet), ["foot", "feet"].contains(next(index + 1)), let inches = number(index + 2), inches < 12,
              closesNumber(index + 3) || ["inches", "tall"].contains(next(index + 3)) else { return nil }
        writeDigits(index)
        writeDigits(index + 2)
        return index + 3
    }

    /// « vingt-quatre heures sur vingt-quatre » → « 24h/24 », « sept jours sur sept » → « 7j/7 », « open twenty-four seven » → « 24/7 ».
    private mutating func readAlways(_ index: Int) -> Int? {
        guard let value = value(index) else { return nil }
        // « cinquante cinquante », « la guerre de quatorze dix-huit ».
        if value == 50 && number(index + 1) == 50 || value == 14 && number(index + 1) == 18 && previous(index) == "de", isSpelled(index..<(index + 2)) {
            write(index..<(index + 2), value == 50 ? "50-50" : "14-18")
            return index + 2
        }
        guard [24, 7].contains(value) else { return nil }
        if !english, next(index + 1) == (value == 24 ? "h" : "jour"), next(index + 2) == "sur", number(index + 3) == value {
            write(index..<(index + 4), value == 24 ? "24h/24" : "7j/7")
            return index + 4
        }
        guard value == 24, number(index + 1) == 7, isSpelled(index..<(index + 2)), closesNumber(index + 2),
              isNear(index, Self.openings.union(["service", "support", "assistance"])) else { return nil }
        write(index..<(index + 2), "24/7")
        return index + 2
    }

    /// « trois minutes vingt » → « 3 min 20 ».
    private mutating func readDuration(_ index: Int) -> Int? {
        guard !english, let minutes = count(index), minutes < 100, next(index + 1) == "min", let seconds = number(index + 2), (1...59).contains(seconds),
              closesNumber(index + 3) || next(index + 3) == "sec", !isGlued(index), spoken.text(index + 1).lowercased().hasPrefix("minute") else { return nil }
        let hasUnit = next(index + 3) == "sec"
        write(index..<(index + (hasUnit ? 4 : 3)), "\(minutes) min \(DictationDateFormat.twoDigits(seconds))" + (hasUnit ? " s" : ""))
        return index + (hasUnit ? 4 : 3)
    }

    /// « entre cinq et dix minutes », « de cinq à dix pour cent » : l'unité vaut pour les deux nombres ; « de neuf à dix-neuf
    /// heures » d'un horaire d'ouverture prend deux fois la sienne.
    private mutating func readRange(_ index: Int) -> Int? {
        guard let first = count(index), ["a", "et", "ou", "to", "and", "or"].contains(next(index + 1)), let second = number(index + 2), !isGlued(index),
              isUnit(index + 3) || ["sec"].contains(next(index + 3)) || next(index + 3) == "ans" && (previous(index) == "de" || previous(index) == "entre"), first > 1 || ["a", "ou", "to", "or"].contains(next(index + 1)) || previous(index) == "entre", first < second,
              // « Il y en a un à dix euros » : un pronom et son prix, pas une fourchette.
              spoken.key(index) != "1" || !["l", "ou", "et"].contains(previous(index)) && !(1...3).contains(where: { previous(index, $0) == "en" }) else { return nil }
        if !english, next(index + 3) == "h", second < 24, ["de", "entre"].contains(previous(index)), sentenceHas(Self.openings, around: index) {
            write(index..<(index + 1), dates.usesTwelveHour(english: false) ? "\(first) h" : dates.time(hour: first, minute: 0, english: false))
            clockEnd = index + 1
            return index + 2
        }
        if english, let symbol = ["dollar": "$", "euro": "€", "sterling": "£"][next(index + 3)], isSpelled(index..<(index + 1)) {
            write(index..<(index + 1), symbol + numbers.grouped("\(first)", english: true))
            return index + 2
        }
        if first >= 1_000, !spoken.text(index).contains(where: \.isWhitespace) || isSpelled(index..<(index + 1)) { write(index..<(index + 1), numbers.grouped("\(first)", english: english)) } else { writeDigits(index) }
        if ["sec", "ans"].contains(next(index + 3)) { writeDigits(index + 2); return index + 3 }
        return index + 2
    }

    private func sentenceHas(_ words: Set<String>, around index: Int) -> Bool {
        sentence(around: index).contains { words.contains(spoken.key($0)) }
    }

    /// « Mon fils a huit ans », « un enfant de six ans » → en chiffres ; « il y a trois ans » suit le réglage.
    private mutating func readAge(_ index: Int) -> Int? {
        guard let years = value(index), years > 1, isSpelled(index..<(index + 1)) else { return nil }
        if english {
            guard ["years", "year", "yrs"].contains(next(index + 1)), next(index + 2) == "old" else { return nil }
        } else {
            let before = previous(index), person = previous(index, 2)
            // « extensible à cinq ans » n'est pas « il a cinq ans ».
            guard next(index + 1) == "ans", Self.having.contains(before) && spoken.text(index - 1).lowercased() != "à" && person != "y" || before == "de" && Self.people.contains(person) else { return nil }
        }
        writeDigits(index)
        return index + 2
    }

    /// « les années quatre-vingt-dix » → « les années 90 », « la saison deux mille vingt-cinq deux mille vingt-six » → « 2025-2026 ».
    private mutating func readYears(_ index: Int) -> Int? {
        guard !english, let value = value(index), isSpelled(index..<(index + 1)) else { return nil }
        if previous(index) == "annees", value % 10 == 0, (10...90).contains(value) || (1_700...2_090).contains(value) {
            write(index..<(index + 1), "\(value)")
            return index + 1
        }
        // « en deux mille dix-huit quatre à deux » : l'année finit avant le nombre suivant.
        if ["en", "depuis"].contains(previous(index)), (1_900...2_099).contains(value), number(index + 1) != value + 1, number(index + 1) != nil {
            write(index..<(index + 1), "\(value)")
            return index + 1
        }
        guard (1_900...2_098).contains(value), number(index + 1) == value + 1, isSpelled((index + 1)..<(index + 2)) else { return nil }
        write(index..<(index + 2), "\(value)-\(value + 1)")
        return index + 2
    }

    /// « le vingt-cinq douze quatre-vingt-dix-neuf », « le trois zéro quatre deux mille un » → « 25/12/99 », « 03/04/2001 ».
    private mutating func readNumericDate(_ index: Int) -> Int? {
        guard !english, ["le", "du", "au"].contains(previous(index)) || weekdays.contains(previous(index)), let day = value(index), (1...31).contains(day),
              !isGlued(index + 1), let second = number(index + 1) else { return nil }
        var month = second, year = "", end = index + 2
        if let last = number(index + 2), !isGlued(index + 2), (10...99).contains(last) || (1_900...2_099).contains(last) {
            (year, end) = ("\(last)", index + 3)
        } else if (1...12).contains(second / 1_000), (900...999).contains(second % 1_000) {
            // « douze mille neuf cent quatre-vingt-dix-neuf » : décembre 1999.
            (month, year) = (second / 1_000, "1\(second % 1_000)")
        }
        // Sans année, « le trente et un douze » : un jour au-delà de douze ne se confond pas avec un autre nombre.
        guard (1...12).contains(month), !year.isEmpty || day > 12 && isSpelled(index..<end), number(end) == nil, closesNumber(end) else { return nil }
        write(index..<end, DictationDateFormat.twoDigits(day) + "/" + DictationDateFormat.twoDigits(month) + (year.isEmpty ? "" : "/" + year))
        return end
    }

    // MARK: Argent

    /// « dix k euros » → « 10 k€ », « dix k par mois » → « 10k », « en quatre K » → « 4K ».
    private mutating func readThousands(_ index: Int) -> Int? {
        guard let value = value(index), value % 1_000 == 0 else { return nil }
        let written = spoken.text(index), base = value / 1_000
        guard let letter = written.last, "kK".contains(letter), written.count > 1 else { return nil }
        let stem = written.dropLast().last
        guard stem?.isWhitespace == true || stem?.isNumber == true else { return nil }
        let symbols = ["euro": "€", "dollar": "$", "sterling": "£"]
        if let symbol = symbols[next(index + 1)] {
            // « 10 k€ » est déjà écrit.
            guard spoken.text(index + 1) != symbol || stem?.isWhitespace == true && isSpelled(index..<(index + 1)) else { return index + 2 }
            write(index..<(index + 2), english ? "\(symbol)\(base)k" : "\(base) k\(symbol)")
            return index + 2
        }
        let isScreen = letter == "K" && !Self.having.contains(previous(index)) && [2, 4, 5, 8].contains(base)
        let text = "\(base)" + (isScreen ? "K" : "k")
        if text != written, stem?.isWhitespace == true { write(index..<(index + 1), text) }
        return index + 1
    }

    /// « trois euros et cinquante centimes » → « 3,50 euros », « ça coûte un euro » → « 1 euro », « ça coûte dix-neuf
    /// quatre-vingt-dix-neuf » → « 19,99 », « two million dollars » → « $2 million ».
    private mutating func readPrice(_ index: Int) -> Int? {
        guard let whole = count(index), !isGlued(index) else { return nil }
        let isCurrency = units[next(index + 1)] == true, decimal = english ? "." : ","
        if isCurrency {
            let place = ["et", "and"].contains(next(index + 2)) ? index + 3 : index + 2
            if let cents = number(place), (1...99).contains(cents), ["centime", "centimes", "cent", "cents"].contains(next(place + 1)) {
                write(index..<(place + 2), numbers.grouped("\(whole)", english: english) + decimal + DictationDateFormat.twoDigits(cents) + " " + spoken.text(index + 1))
                return place + 2
            }
            if whole == 1, spoken.key(index) == "1", next(index + 2) != "de", closesNumber(index + 2) || next(index + 2) == "par", !["pas", "aucun", "meme", "ni", "chaque", "sans", "l"].contains(previous(index)) {
                write(index..<(index + 1), "1")
                return index + 2
            }
            let words = spoken.text(index).split(whereSeparator: \.isWhitespace).map(String.init), scale = words.last ?? ""
            if english, ["million", "billion"].contains(scale), let symbol = ["dollar": "$", "euro": "€", "sterling": "£"][next(index + 1)] {
                let factor = scale == "million" ? 1_000_000 : 1_000_000_000
                guard whole % (factor / 1_000) == 0 else { return nil }
                write(index..<(index + 2), symbol + "\(Decimal(whole) / Decimal(factor)) \(scale)")
                return index + 2
            }
            return nil
        }
        if next(index + 1) == "pourcent", spoken.key(index) == "1" {
            writeDigits(index)
            return index + 2
        }
        guard Self.costing.contains(previous(index)), isSpelled(index..<(index + 1)), let cents = number(index + 1), (10...99).contains(cents), whole < 1_000,
              isSpelled((index + 1)..<(index + 2)), closesNumber(index + 2) else { return nil }
        write(index..<(index + 2), "\(whole)" + decimal + "\(cents)")
        return index + 2
    }

    // MARK: Notes, scores, calculs

    /// « Il a eu quinze sur vingt » → « 15/20 », « je lui mets quatre virgule cinq sur cinq » → « 4,5/5 » ; « neuf fois sur dix » reste.
    private mutating func readMark(_ index: Int) -> Int? {
        guard let whole = count(index), whole <= 100 else { return nil }
        var text = "\(whole)", end = index + 1
        if next(end) == (english ? "point" : "virgule"), number(end + 1) != nil {
            text += (english ? "." : ",") + spoken.tokens[end + 1].digits
            end += 2
        } else if isGlued(end), !spoken.gap(end).contains("/") {
            text += spoken.gap(end) + spoken.tokens[end].digits
            end += 1
        }
        guard next(end) == "sur" || next(end) == "out" && next(end + 1) == "of", let total = number(end + (english ? 2 : 1)), [5, 10, 20, 100].contains(total), whole <= total else { return nil }
        end += english ? 3 : 2
        guard closesNumber(end), isNear(index, Self.marking) else { return nil }
        write(index..<end, text + "/\(total)")
        return end
    }

    /// « On a gagné trois à un » → « 3-1 », « perdu deux zéro » → « 2-0 », « deux partout » → « 2 partout ».
    private mutating func readScore(_ index: Int) -> Int? {
        guard let ours = count(index), ours <= 200, isNear(index, Self.playing, within: 8), !["de", "entre", "from", "between"].contains(previous(index)) else { return nil }
        if next(index + 1) == "partout" {
            writeDigits(index)
            return index + 2
        }
        let isLinked = [english ? "to" : "a"].contains(next(index + 1)), other = isLinked ? index + 2 : index + 1
        guard let theirs = nextCount(other), theirs <= 200, isLinked || ours == 0 || theirs == 0, closesScore(other + 1), next(other + 1) != "de", !isGlued(other) else { return nil }
        write(index..<(other + 1), "\(ours)-\(theirs)")
        return other + 1
    }

    /// « deux plus deux égale quatre » → « 2 + 2 = 4 » : une opération avec son résultat, ou demandée (« combien font… »).
    private mutating func readCalculation(_ index: Int) -> Int? {
        guard let first = count(index), !isGlued(index) else { return nil }
        var text = "\(first)", end = index + 1, operations = 0
        // « trois fois cinquante euros » : la monnaie suit son nombre.
        func readCurrency() { if units[next(end)] == true { text += " " + spoken.text(end); end += 1 } }
        readCurrency()
        while let (sign, length) = operation(end), let operand = nextCount(end + length), !isGlued(end + length + 1) {
            text += " \(sign) \(operand)"
            end += length + 1
            readCurrency()
            operations += 1
        }
        guard operations > 0 else { return nil }
        if Self.equals.contains(next(end)), let result = nextCount(end + 1), next(end + 2) != "virgule" {
            write(index..<(end + 2), text + " = \(result)")
            return end + 2
        }
        if end + 2 < spoken.count, spoken.key(end) == "ca", ["fait", "donne"].contains(next(end + 1)), nextCount(end + 2) != nil, closesNumber(end + 3) {
            write(index..<end, text)
            writeDigits(end + 2)
            return end + 3
        }
        guard Self.asking.contains(previous(index)), closesNumber(end) else { return nil }
        write(index..<end, text)
        return end
    }

    private func operation(_ index: Int) -> (sign: String, length: Int)? {
        switch (next(index), next(index + 1)) {
        case ("plus", _): return ("+", 1)
        case ("moins", _), ("minus", _): return ("-", 1)
        case ("fois", _), ("times", _), ("x", _): return ("×", 1)
        case ("multiplie", "par"), ("multiplied", "by"): return ("×", 2)
        case ("divise", "par"), ("divided", "by"): return ("÷", 2)
        default: return nil
        }
    }

    // MARK: Dimensions et proportions

    /// « trois mètres par quatre » → « 3 × 4 m », « mille neuf cent vingt par mille quatre-vingts » → « 1920 × 1080 »,
    /// « seize neuvièmes » → « 16/9 » ; « deux par deux » et « trois mètres par seconde » restent.
    private mutating func readSize(_ index: Int) -> Int? {
        guard let first = count(index), !isGlued(index) else { return nil }
        if !english, let below = [16: 9, 4: 3, 21: 9][first], spoken.follows(index + 1), spoken.key(index + 1) == "\(below)e", spoken.text(index + 1).hasSuffix("s"),
           first != 4 || ["en", "format", "ratio"].contains(previous(index)) {
            write(index..<(index + 2), "\(first)/\(below)")
            return index + 2
        }
        let lengths: Set<String> = ["m", "cm", "mm", "km", "pouces", "inches", "feet"], link = english ? "by" : "par"
        var sides = [first], unit = "", end = index + 1
        func readUnit() { if lengths.contains(next(end)) { unit = spoken.text(end); end += 1 } }
        readUnit()
        if !english, !unit.isEmpty, next(end) == "sur", nextCount(end + 1) != nil, closesNumber(end + 2) || lengths.contains(next(end + 2)) {
            writeDigits(index)
            writeDigits(end + 1)
            return end + 2
        }
        while next(end) == link, let side = nextCount(end + 1) {
            sides.append(side)
            end += 2
            readUnit()
        }
        guard sides.count > 1, !unit.isEmpty || sides.allSatisfy({ $0 >= 100 }) || ["pixel", "pixels"].contains(next(end)) else { return nil }
        write(index..<end, sides.map(String.init).joined(separator: " × ") + (unit.isEmpty ? "" : " " + unit))
        return end
    }

    // MARK: Adresses et codes

    /// « trois rue des Lilas », « cinq bis avenue du Lac » : le mot au singulier dit que le nombre est un numéro.
    private mutating func readAddress(_ index: Int) -> Int? {
        guard !english, let value = count(index), value < 10_000 else { return nil }
        let end = ["bis", "ter", "quater"].contains(next(index + 1)) ? index + 2 : index + 1
        // « 12 BIS rue » : la transcription a mis des capitales.
        if end > index + 1, Self.ways.contains(next(end)), spoken.text(index + 1) != spoken.text(index + 1).lowercased() { write((index + 1)..<end, spoken.text(index + 1).lowercased()) }
        guard Self.ways.contains(next(end)), value > 1 || end > index + 1 || ["au", "habite", "habitons"].contains(previous(index)) else { return nil }
        writeDigits(index)
        return end + 1
    }

    /// « Lyon soixante-neuf mille trois », « le code postal est soixante-neuf mille trois » → « 69003 ».
    private mutating func readPostcode(_ index: Int) -> Int? {
        guard !english, let value = value(index), (1_000...98_999).contains(value) else { return nil }
        // « 69 300 Caluire », « le code postal est 75 011 » : déjà en chiffres, coupé comme un compte.
        if !isSpelled(index..<(index + 1)) {
            guard isSplitPostcode(index) else { return nil }
            write(index..<(index + 1), "\(value)")
            return index + 1
        }
        // « 69003 Lyon ».
        if value % 1_000 < 100, value >= 10_000, spoken.follows(index + 1), spoken.text(index + 1).first?.isUppercase == true, spoken.text(index + 1).count > 2 {
            write(index..<(index + 1), "\(value)")
            return index + 1
        }
        guard closesNumber(index + 1) else { return nil }
        let isCity = value >= 10_000 && index > 0 && !previous(index).isEmpty && spoken.text(index - 1).first?.isUppercase == true
            && !opensSentence(index - 1) && !Self.products.contains(previous(index))
        guard isCity || isNear(index, ["postal", "cedex"], within: 3) else { return nil }
        write(index..<(index + 1), value < 10_000 ? "0\(value)" : "\(value)")
        return index + 1
    }

    /// « 69 300 » d'une adresse, pas « 69 300 habitants » ni « 69 300 Français ».
    private func isSplitPostcode(_ index: Int) -> Bool {
        let written = spoken.text(index)
        guard written.filter(\.isNumber).count == 5, written.contains(where: \.isWhitespace), !written.contains(where: \.isLetter), !isGlued(index + 1), !isUnit(index + 1) else { return false }
        if isNear(index, ["postal", "cedex"], within: 3), closesNumber(index + 1) || spoken.text(index + 1).first?.isUppercase == true { return true }
        guard spoken.follows(index + 1), case let city = spoken.text(index + 1), city.count > 2, city.first?.isUppercase == true, city.dropFirst().contains(where: \.isLowercase) else { return false }
        return isPostal(index)
    }

    /// Un nombre rond devant un nom (« 20 000 Vues ») compte ; dans une adresse, ou « 75116 Paris », c'est un code postal.
    private func isPostal(_ index: Int) -> Bool {
        isNear(index, Self.ways.union(["habite", "habitons", "adresse"]), within: 8)
            || !isPeople(index + 1) && ((value(index) ?? 0) % 100 != 0 || index > 0 && spoken.gap(index).contains(","))
    }

    /// « 25 000 Lyonnais » sont des gens, « 62100 Calais » une ville : hors d'une adresse, le premier sens.
    private func isPeople(_ index: Int) -> Bool {
        ["ais", "ois", "iens", "éens", "ains", "ands", "ards"].contains { spoken.text(index).lowercased().hasSuffix($0) }
    }

    /// La phrase donne un code : « le code de la porte est douze trente-quatre ».
    func isSecret(_ index: Int) -> Bool { isNear(index, ["code", "pin", "digicode", "password", "passe", "passcode"], within: 6) }

    /// « Le code est douze trente-quatre » → « 1234 », « appelle le trente-neuf quarante-neuf » → « 39 49 ».
    private mutating func readSecret(_ index: Int) -> Int? {
        guard value(index) != nil || spoken.key(index) == "1", !isGlued(index) else { return nil }
        var end = index, parts: [String] = []
        while end < spoken.count, end == index || spoken.follows(end), count(end) != nil {
            parts.append(spoken.tokens[end].writtenDigits)
            end += 1
        }
        // « Appelle le 3949 » : un numéro court se lit par paires.
        if !english, parts.count == 1, let number = value(index), (3_000...3_999).contains(number), ["le", "au"].contains(previous(index)), closesNumber(end), isNear(index, Self.calling) {
            write(index..<end, "\(number / 100) " + DictationDateFormat.twoDigits(number % 100))
            return end
        }
        guard parts.count > 1, isSpelled(index..<end), closesNumber(end) else { return nil }
        if english, parts.allSatisfy({ $0.count == 1 }), [7, 10].contains(parts.count), isNear(index, Self.calling) {
            let digits = parts.joined(), last = String(digits.suffix(4)), middle = String(digits.dropLast(4).suffix(3)), area = String(digits.dropLast(7))
            write(index..<end, [area, middle, last].filter { !$0.isEmpty }.joined(separator: "-"))
            return end
        }
        if parts.count == 2, parts.allSatisfy({ $0.count == 2 }), isNear(index, Self.calling) {
            write(index..<end, parts.joined(separator: " "))
            return end
        }
        // « le dossier quarante-cinq deux cent douze » : deux parts d'un même numéro.
        if parts.count == 2, isNear(index, Self.numbered), !isSecret(index) {
            write(index..<end, parts.joined(separator: " "))
            return end
        }
        guard isSecret(index), (4...8).contains(parts.joined().count), !parts.contains(where: { $0.count > 4 }) else { return nil }
        write(index..<end, parts.joined())
        return end
    }

    /// « la trois D », « la cinq G » → « 3D », « 5G » : le mot dit est la lettre, pas « grammes ».
    private mutating func readSymbolicUnit(_ index: Int) -> Int? {
        guard let value = value(index), value < 10, isSpelled(index..<(index + 1)), spoken.follows(index + 1), closesNumber(index + 2) else { return nil }
        let letter = spoken.text(index + 1)
        guard !Self.having.contains(previous(index)), letter == "D" && [2, 3].contains(value) || !Self.having.contains(previous(index)) && letter == "G" && (2...7).contains(value) else { return nil }
        write(index..<(index + 2), "\(value)\(letter)")
        return index + 2
    }

    // MARK: Compte seul

    /// Un petit nombre en chiffres quelle que soit la phrase : « huit secondes », « le trois », « un hôtel trois étoiles », « iPhone six ».
    func isPrecise(_ index: Int) -> Bool {
        let value = value(index) ?? 0, before = previous(index), after = next(index + 1)
        if after == "sec" { return value > 2 }
        if ["etoiles", "stars"].contains(after) { return value < 6 && closesNumber(index + 2) }
        if !english, before == "le", spoken.text(index - 1).lowercased() == "le", value < 32 { return after.isEmpty || ["et", "ou", "au"].contains(after) && (number(index + 2) != nil || next(index + 2) == "le" && number(index + 3) != nil) }
        if !english, before == "du", next(index + 1) == "au", let last = number(index + 2) { return last < 32 && value < last }
        if !english, before == "au", let first = self.value(index - 2), spoken.follows(index - 1), previous(index, 3) == "du" { return value < 32 && first < value && closesNumber(index + 1) }
        if english, ["am", "pm"].contains(after) || after == "h" && spoken.text(index + 1).lowercased() == "clock" || before == "at" && after.isEmpty { return true }
        guard Self.products.contains(before) else { return false }
        return closesNumber(index + 1) || spoken.text(index + 1).first?.isUppercase == true || ["pro", "max", "mini", "plus", "ultra", "air", "turbo", "flash"].contains(after)
    }

    /// « cent personnes », « une chance sur cent » comptent ; « cent fois merci », « des mille et des cents » non.
    func counts(round index: Int) -> Bool {
        let after = next(index + 1), before = previous(index)
        if ["des", "pour", "les"].contains(before), after.isEmpty || after == "et" { return false }
        if after.isEmpty { return before == "sur" || before == "de" && ["plus", "moins", "pres"].contains(previous(index, 2)) }
        return !["fois", "times", "merci", "mercis", "thanks", "facons", "raisons", "pas", "ways", "et", "a", "of"].contains(after) || ["a", "et", "ou"].contains(after) && number(index + 2) != nil && !["des", "les"].contains(before)
    }

    /// La suite d'une série : « les pages trois et quatre », « étapes deux à cinq ».
    func isSerial(_ index: Int) -> Bool {
        if labelled == index - 1 { return spoken.gap(index).trimmingCharacters(in: .whitespaces) == "," }
        return labelled == index - 2 && ["a", "et", "ou", "to", "and", "or"].contains(previous(index))
    }

    /// « 12 500 habitants » se groupe, une année, un port ou un ticket non.
    func isGrouped(_ value: Int, at index: Int) -> Bool {
        let before = previous(index), after = next(index + 1)
        // « AF 1203 » est un numéro.
        if index > 0, !before.isEmpty, spoken.text(index - 1).count > 1, spoken.text(index - 1).allSatisfy(\.isUppercase) { return false }
        guard value >= 1_000, !labels.contains(before), !["en", "annee", "annees", "depuis", "in", "since", "saison"].contains(before) else { return false }
        if after.isEmpty { return value >= 10_000 && !isSecret(index) }
        guard (1_900...2_099).contains(value) else { return true }
        return (after.hasSuffix("s") || after == "people") && after.count > 3 && !MeaningGuard.light.contains(after)
    }

    /// « 2000 abonnés » de la transcription → « 2 000 abonnés » : devant un pluriel seulement.
    mutating func group(_ value: Int, at index: Int) -> Bool {
        let after = next(index + 1), written = spoken.text(index)
        // « 75116 Paris » : un code postal.
        if (10_000...98_999).contains(value), !after.isEmpty, spoken.text(index + 1).first?.isUppercase == true, isPostal(index) { return false }
        guard value >= 1_000, written == "\(value)", !isGlued(index), !isGlued(index + 1), after.count > 3 || after == "ans", after.hasSuffix("s"), !Self.unspecific.contains(after),
              DateTimeWriter.monthsByName[previous(index)] == nil, !(1_900...2_099).contains(value) || value % 100 == 0, isGrouped(value, at: index) else { return false }
        let text = numbers.grouped(written, english: english)
        if text != written { write(index..<(index + 1), text) }
        return true
    }

    // MARK: Mots de l'entourage

    static let unspecific = MeaningGuard.light.union(["plusieurs", "certains", "certaines", "quelques", "alors", "apres", "depuis", "puis", "sans", "dans", "vers", "mais", "moins", "temps", "jamais", "toujours", "tous", "toutes", "pixels", "megahertz"])

    static let noons: Set<String> = ["midi", "minuit"]
    static let englishNumbers = words("""
        zero one two three four five seven eight nine ten eleven twelve thirteen fourteen fifteen sixteen seventeen eighteen nineteen twenty thirty forty \
        fifty sixty seventy eighty ninety hundred thousand first second third fourth fifth sixth seventh eighth ninth tenth
        """).subtracting(["zero", "second"])
    static let products = words("""
        iphone ios ipados macos windows android playstation xbox gpt claude opus sonnet haiku fable gemini llama mistral qwen grok python node react swift \
        xcode galaxy pixel rtx gtx java php ubuntu debian postgres postgresql
        """)
    private static let openings = words("ouvert ouverte ouverts ouvertes ferme fermee fermes libre libres dispo disponible disponibles reunion cours permanence open available")
    private static let having = words("ai as a avais avait avaient aura aurai auras aurait avons avez ont eu avoir ayant fete fetes")
    private static let people = words("""
        enfant enfants fils fille filles garcon garcons petit petite bebe ado gamin gamine frere soeur neveu niece cousin cousine homme femme mec meuf chien chat \
        chienne chatte moins plus age agee ages agees
        """)
    private static let costing = words("coute coutait coutent coutera vaut valait paye payer costs cost paid")
    private static let marking = words("eu note notes noter notee mets met mettre mettrais donne donnerais donner obtenu avis moyenne merite give gave rate rated score got")
    static let playing = words("gagne gagner gagnent perdu perd perdent battu battus mene menent menait score victoire defaite nul won lost beat lead leading win")
    private static let equals = words("egal egale egalent font fait equals equal makes")
    private static let asking = words("font combien calcule calculer calculate")
    private static let ways = words("rue avenue boulevard impasse allee place chemin route quai square")
    private static let numbered = words("numero dossier commande reference matricule client contrat facture")
    private static let calling = words("appelle appeler appelez appel compose composer composez numero telephone call phone number dial")
}
