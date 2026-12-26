import Foundation

/// Nombres annoncés par le mot qui les précède : signe (« moins cinq degrés »), midi et minuit, indicatif, roi, format ou produit
/// dont le nom porte un chiffre.
extension DictatedNumbers {
    /// Lit à partir d'un mot qui n'est pas un nombre.
    mutating func readWord(_ index: Int) -> Int? {
        guard number(index + 1) != nil && !isQuantity(index + 1) || spoken.follows(index + 1) && ["1e", "1", "h", "passe", "past", "to", "plus", "quarter"].contains(spoken.key(index + 1)) else { return nil }
        if let end = readStreet(index) { return end }
        return readSigned(index) ?? readNoon(index) ?? readReign(index) ?? readGlued(index) ?? readCodeWithLetters(index) ?? (english ? readEnglish(index) : nil)
    }

    /// « On habite aux douze rues des Lilas » : la transcription a accordé un numéro de rue.
    private mutating func readStreet(_ index: Int) -> Int? {
        guard !english, spoken.key(index) == "aux", ["habite", "habites", "habitons", "habitez", "habitent", "adresse"].contains(previous(index)), let value = number(index + 1) else { return nil }
        let way = next(index + 2)
        guard ["rues", "avenues", "boulevards", "impasses", "allees", "chemins", "routes"].contains(way) else { return nil }
        write(index..<(index + 3), "au \(value) " + spoken.text(index + 2).dropLast())
        return index + 3
    }

    /// « moins cinq degrés » → « -5 degrés », « plus trente-trois six… » → « +33 6… », « bac plus cinq » → « bac +5 ».
    private mutating func readSigned(_ index: Int) -> Int? {
        let word = spoken.text(index).lowercased()
        if spoken.key(index) == "bac", next(index + 1) == "plus", let years = number(index + 2), years < 13, closesNumber(index + 3) {
            write((index + 1)..<(index + 3), "+\(years)")
            return index + 3
        }
        guard ["moins", "minus", "plus"].contains(word), let value = number(index + 1), !isGlued(index + 2) else { return nil }
        // « entre moins cinq et moins dix », « de moins deux à plus quatre degrés » : les deux bornes ont leur signe.
        let signs = ["moins", "minus", "plus"], isWeatherRange = sentence(around: index).contains { ["fait", "fera", "faisait", "temperature", "temperatures", "degre"].contains(spoken.key($0)) }
        let opensRange = ["a", "et", "to", "and"].contains(next(index + 2)) && signs.contains(next(index + 3)) && number(index + 4) != nil,
            closesRange = ["a", "et", "to", "and"].contains(previous(index)) && number(index - 2) != nil && signs.contains(previous(index, 3))
        if isWeatherRange, value < 60, opensRange || closesRange {
            write(index..<(index + 2), (word == "plus" ? "+" : "-") + "\(value)")
            return index + 2
        }
        if word == "plus" {
            if value == 33, let end = readInternational(index) { return end }
            guard next(index + 2) == "pourcent", opensGroup(index) else { return nil }
        } else {
            let isCold = next(index + 2) == "degre" || ["a", "et", "to", "and"].contains(next(index + 2)) && number(index + 3) != nil && next(index + 4) == "degre",
                isWeather = (["fait", "faisait", "fera"].contains(previous(index)) || ["de", "a", "est"].contains(previous(index)) && saysTemperature(index)) && closesNumber(index + 2) && number(index + 3) == nil
            // « Il fait moins cinq à Lille et moins dix à Metz » : le second suit le premier.
            let isAlso = ["et", "ou", "puis", "a", "and", "or"].contains(previous(index)) || opensGroup(index)
            let isColdToo = isAlso && value < 60 && closesNumber(index + 2) && followsCold(index)
            // « It's minus five outside » ; « ten minus five » est un calcul.
            let isBelow = english && word == "minus" && index > 0 && count(index - 1) == nil && (closesNumber(index + 2) || Self.outdoors.contains(next(index + 2)))
            guard isCold && previous(index) != "de" || isWeather || isColdToo || isBelow || next(index + 2) == "pourcent" && (opensGroup(index) || ["a", "est", "affiche", "de"].contains(previous(index)) && previous(index) != "de")
                    || word == "minus" && isCold else { return nil }
        }
        write(index..<(index + 2), (word == "plus" ? "+" : "-") + "\(value)")
        return index + 2
    }

    /// « la température est de moins cinq ».
    private func saysTemperature(_ index: Int) -> Bool { sentence(around: index).contains { $0 < index && spoken.key($0) == "temperature" } }

    /// Une température négative est déjà dite dans la phrase : « il fait moins cinq… », « -5 degrés… ».
    private func followsCold(_ index: Int) -> Bool {
        let before = sentence(around: index).lowerBound..<index
        return before.contains { ["fait", "faisait", "fera", "temperature", "degre"].contains(spoken.key($0)) }
            && before.contains { value($0) != nil && ($0 > 0 && ["moins", "minus"].contains(spoken.key($0 - 1)) || spoken.gap($0).last.map { "-−".contains($0) } == true) }
    }

    private func opensGroup(_ index: Int) -> Bool { index == 0 || !spoken.follows(index) }

    /// « plus trente-trois six douze trente-quatre… » → « +33 6 12 34 56 78 ».
    private mutating func readInternational(_ index: Int) -> Int? {
        var digits = "", end = index + 2
        while digits.count < 9, spoken.follows(end), let part = number(end) { digits += spoken.tokens[end].digits.isEmpty ? "\(part)" : spoken.tokens[end].digits; end += 1 }
        guard digits.count == 9, digits.first != "0", number(end) == nil else { return nil }
        let pairs = stride(from: 1, to: 9, by: 2).map { String(digits.dropFirst($0).prefix(2)) }
        write(index..<end, "+33 \(digits.prefix(1)) " + pairs.joined(separator: " "))
        return end
    }

    /// « midi trente » → « 12h30 », « minuit vingt » → « 0h20 » ; « midi et demi » reste.
    private mutating func readNoon(_ index: Int) -> Int? {
        guard !english, Self.noons.contains(spoken.key(index)), let minute = number(index + 1), (1...59).contains(minute), isSpelled((index + 1)..<(index + 2)) || minute > 9,
              closesNumber(index + 2), !isUnit(index + 2), next(index + 2) != "h" else { return nil }
        let isNoon = spoken.key(index) == "midi"
        write(index..<(index + 2), dates.usesTwelveHour(english: false) ? "12 h " + DictationDateFormat.twoDigits(minute) + (isNoon ? " PM" : " AM")
              : dates.time(hour: isNoon ? 12 : 0, minute: minute, english: false))
        clockEnd = index + 2
        return index + 2
    }

    /// « Louis quatorze » → « Louis XIV », « François premier » → « François Ier » : seulement les règnes connus.
    private mutating func readReign(_ index: Int) -> Int? {
        guard !english, spoken.text(index).first?.isUppercase == true, let known = Self.reigns[spoken.key(index)], spoken.follows(index + 1),
              isSpelled((index + 1)..<(index + 2)), !isForeign(index + 1), let value = Int(spoken.tokens[index + 1].digits), known.contains(value),
              isOrdinal(index + 1) == (value == 1) else { return nil }
        let after = next(index + 2), isFirst = value == 1
        // « Demande à Louis deux ou trois idées » : un prénom, puis un compte.
        guard after.isEmpty || !["ou", "a", "de", "et"].contains(after) && closesNumber(index + 2) || Self.reigning.contains(after) || after == "et" && number(index + 3) == nil
                || value > 10 && closesNumber(index + 2) else { return nil }
        write((index + 1)..<(index + 2), Self.roman(value) + (isFirst ? "er" : ""))
        return index + 2
    }

    /// « PS cinq » → « PS5 », « GPT cinq » → « GPT-5 », « mp trois » → « MP3 », « A quatre » → « A4 », « T deux » → « T2 ».
    private mutating func readGlued(_ index: Int) -> Int? {
        guard let value = number(index + 1), isSpelled((index + 1)..<(index + 2)), !spoken.gap(index + 1).contains(where: { "'’".contains($0) }) else { return nil }
        let word = spoken.text(index), key = spoken.key(index)
        if let (range, name) = Self.gluedNames[key], range.contains(value) {
            var version = "\(value)", end = index + 2
            while next(end) == "point", let part = number(end + 1) { version += ".\(part)"; end += 2 }
            write(index..<end, name + version)
            return end
        }
        guard closesNumber(index + 2) || next(index + 2) == "puis", value < 1_000, word.count == 1, let letter = word.first, letter.isASCII, letter.isLetter else { return nil }
        // Des lettres épelées (« U S B trois ») ne sont pas un code.
        if spoken.follows(index), spoken.text(index - 1).count == 1 { return nil }
        let isSheet = key == "a" && (3...6).contains(value) && ["en", "format", "feuille", "feuilles", "page", "papier"].contains(previous(index))
        guard isSheet || letter.isUppercase && !opensSentence(index) else { return nil }
        write(index..<(index + 2), letter.uppercased() + "\(value)")
        return index + 2
    }

    /// « Le code est A douze B » → « A12B ».
    private mutating func readCodeWithLetters(_ index: Int) -> Int? {
        guard isSecret(index) else { return nil }
        var end = index, text = ""
        while end < spoken.count, end == index || spoken.follows(end) {
            if count(end) != nil { text += spoken.tokens[end].writtenDigits } else if spoken.text(end).count == 1, spoken.text(end).first?.isUppercase == true { text += spoken.text(end) } else { break }
            end += 1
        }
        guard end - index > 1, text.first?.isLetter == true, closesNumber(end) else { return nil }
        write(index..<end, text)
        return end
    }

    /// « a hundred people » → « 100 people », « at half past five » → « at 5:30 », « at quarter to five » → « at 4:45 ».
    private mutating func readEnglish(_ index: Int) -> Int? {
        let key = spoken.key(index)
        if key == "a", let value = number(index + 1), ["hundred", "thousand"].contains(where: spoken.text(index + 1).lowercased().hasPrefix) {
            let isRound = ["hundred", "thousand"].contains(spoken.text(index + 1).lowercased()), unit = index + 2 < spoken.count ? spoken.text(index + 2).lowercased() : ""
            // « a thousand dollar fine » : l'article est celui de l'amende.
            if ["dollar", "euro", "pound"].contains(unit), !next(index + 3).isEmpty, !MeaningGuard.light.contains(next(index + 3)) {
                write((index + 1)..<(index + 2), "\(value)")
                return index + 2
            }
            if isRound ? counts(round: index + 1) && !next(index + 2).isEmpty : true {
                write(index..<(index + 2), numbers.grouped("\(value)", english: true))
                return index + 2
            }
        }
        let start = key == "a" && next(index + 1) == "quarter" ? index + 1 : index
        guard let minute = ["half": 30, "quarter": 15][spoken.key(start)], ["past", "to"].contains(next(start + 1)), let hour = number(start + 2), (1...12).contains(hour) else { return nil }
        let isBefore = next(start + 1) == "to"
        guard !isBefore || minute == 15 && previous(index) == "at" else { return nil }
        write(index..<(start + 3), isBefore ? "\(hour == 1 ? 12 : hour - 1):45" : "\(hour):\(minute)")
        return start + 3
    }

    // MARK: Mots

    private static let gluedNames: [String: (ClosedRange<Int>, String)] = [
        "ps": (2...6, "PS"), "gpt": (2...9, "GPT-"), "covid": (19...19, "Covid-"), "mp": (3...4, "MP"),
    ]
    private static let reigns: [String: Set<Int>] = [
        "louis": Set(6...18), "henri": [1, 2, 3, 4, 8], "charles": [1, 3, 5, 6, 7, 8, 9, 10], "francois": [1, 2], "napoleon": [1, 3], "philippe": [2, 4, 6],
        "paul": [2, 6], "jean": [23], "benoit": [16], "pie": [12], "leon": [13, 14], "guillaume": [1, 2], "elisabeth": [1, 2], "nicolas": [1, 2],
    ]
    private static let outdoors = words("outside tonight today tomorrow here now this right")
    private static let reigning = words("a est etait fut avait regne regnait meurt mourut devient devint")
}
