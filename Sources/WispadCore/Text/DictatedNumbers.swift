import Foundation

/// Nombres que la transcription a laissés en lettres, écrits en chiffres là où un texte les attend : dates, heures, montants,
/// mesures, téléphones, numéros, nombres au-delà de dix. Les petits nombres d'une phrase courante restent en lettres
/// (Réglages › Petits nombres). `DateTimeWriter` et `NumberWriter` donnent ensuite le format choisi.
struct DictatedNumbers {
    static func apply(_ text: String, numbers: DictationNumberFormat, dates: DictationDateFormat, english: Bool) -> String {
        // Certains moteurs écrivent « at 2.30 in the afternoon ».
        let text = english ? retirement.stringByReplacingMatches(in: dottedClock.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: "$1:$2"),
                                                                 range: NSRange(text.startIndex..., in: text), withTemplate: "401k")
            // « 06 000 Nice » : un code postal coupé comme un compte.
            : splitPostcode.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: "$1$2")
        var pass = DictatedNumbers(spoken: SpokenText(text, english: english), numbers: numbers, dates: dates, english: english)
        guard pass.spoken.tokens.contains(where: { $0.isNumber || $0.key == "1" }) || pass.spoken.tokens.contains(where: { Self.noons.contains($0.key) }) else { return text }
        var index = 0
        while index < pass.spoken.count { index = max(index + 1, pass.read(index)) }
        let output = NSMutableString(string: text)
        for edit in pass.edits.reversed() { output.replaceCharacters(in: edit.range, with: edit.text) }
        return output as String
    }

    let spoken: SpokenText
    let numbers: DictationNumberFormat
    let dates: DictationDateFormat
    let english: Bool
    var edits: [(range: NSRange, text: String)] = []
    /// Fin de la dernière heure écrite : « de 9 h à dix heures » les lie.
    var clockEnd = -1
    /// Dernier nombre d'une série numérotée : « les pages trois, quatre et cinq ».
    var labelled = -9

    private init(spoken: SpokenText, numbers: DictationNumberFormat, dates: DictationDateFormat, english: Bool) {
        (self.spoken, self.numbers, self.dates, self.english) = (spoken, numbers, dates, english)
    }

    // MARK: Lecture

    /// Clé du jeton s'il suit le précédent dans la même coulée.
    func next(_ index: Int) -> String { spoken.follows(index) ? spoken.key(index) : "" }
    func previous(_ index: Int, _ distance: Int = 1) -> String {
        guard index >= distance, ((index - distance + 1)...index).allSatisfy(spoken.follows) else { return "" }
        return spoken.key(index - distance)
    }
    func value(_ index: Int) -> Int? {
        guard spoken.tokens.indices.contains(index), spoken.tokens[index].isNumber, !isOrdinal(index), !isForeign(index) else { return nil }
        return Int(spoken.tokens[index].digits)
    }
    func number(_ index: Int) -> Int? { spoken.follows(index) ? value(index) : nil }
    /// « Préchauffe le four », « le ten » : un mot anglais n'est pas un nombre dans une phrase française, ni l'inverse.
    func isForeign(_ index: Int) -> Bool {
        guard !english else { return false }
        return spoken.text(index).lowercased().split { !$0.isLetter }.contains { Self.englishNumbers.contains(String($0)) }
    }
    func isOrdinal(_ index: Int) -> Bool { spoken.tokens[index].isNumber && spoken.key(index).hasSuffix("e") }
    /// Chiffres d'un même nombre écrit, d'une date ou d'une heure : « 3,50 », « 24/10 ».
    func isGlued(_ index: Int) -> Bool {
        index > 0 && index < spoken.count && spoken.tokens[index].isNumber && spoken.tokens[index - 1].isNumber && !spoken.gap(index).contains(where: \.isWhitespace)
            && spoken.gap(index).contains { ",./:".contains($0) }
    }
    func isSpelled(_ range: Range<Int>) -> Bool {
        range.contains { index in
            // « 2 millions », « 2 M€ », « 50k » sont déjà en chiffres.
            spoken.tokens[index].isNumber && spoken.text(index).split(whereSeparator: \.isWhitespace).contains {
                $0.contains(where: \.isLetter) && !$0.contains(where: \.isNumber) && !Self.scales.contains($0.lowercased()) && SpokenForm.scaleSymbols[String($0)] == nil
            }
        }
    }

    mutating func write(_ range: Range<Int>, _ text: String) {
        edits.append((NSRange(location: spoken.start(range.lowerBound), length: spoken.end(range.upperBound - 1) - spoken.start(range.lowerBound)), text))
    }

    /// Retouche ce qui commence à ce jeton ; rend le jeton où reprendre.
    private mutating func read(_ index: Int) -> Int {
        guard spoken.tokens[index].isNumber, !isForeign(index) else { return readWord(index) ?? readLabel(index) }
        if let end = readContext(index) ?? readPhone(index) ?? readCode(index) ?? readClock(index) ?? readDate(index) ?? readVersion(index) ?? readDecimal(index) ?? readAmount(index) { return end }
        readCount(index)
        return index + 1
    }

    /// « un » qui compte vraiment : « étape un », « un mètre vingt », « à une heure trente ».
    private mutating func readLabel(_ index: Int) -> Int {
        guard spoken.key(index) == "1" else { return index + 1 }
        if let end = readContext(index) ?? readCode(index) ?? readClock(index) ?? (previous(index) == "version" ? readVersion(index) : nil) ?? readDecimal(index) ?? readParts(index, 1) { return end }
        guard labels.contains(previous(index)), next(index + 1).isEmpty else { return index + 1 }
        write(index..<(index + 1), "1")
        return index + 1
    }

    // MARK: Téléphone, code, heure, date

    /// « zéro six douze trente-quatre cinquante-six soixante-dix-huit » → « 06 12 34 56 78 ».
    private mutating func readPhone(_ index: Int) -> Int? {
        guard !english, spoken.tokens[index].digits.hasPrefix("0") else { return nil }
        var digits = "", end = index
        while end < spoken.count, digits.count < 10, spoken.tokens[end].isNumber, !isOrdinal(end),
              end == index || spoken.gap(end).allSatisfy({ " ,-\u{00A0}\u{202F}".contains($0) }) {
            digits += spoken.tokens[end].digits
            end += 1
        }
        guard digits.count == 10, digits.dropFirst().first != "0", isSpelled(index..<end), number(end) == nil else { return nil }
        write(index..<end, stride(from: 0, to: 10, by: 2).map { String(digits.dropFirst($0).prefix(2)) }.joined(separator: " "))
        return end
    }

    /// Au moins trois nombres dits à la suite, sans rien compter : « quarante-huit douze zéro sept » → « 48 12 07 ». D'un bloc
    /// chiffre par chiffre (« quatre sept deux neuf » → « 4729 ») ou à cinq chiffres (code postal). « Un deux trois » essaie le micro.
    private mutating func readCode(_ index: Int) -> Int? {
        var end = index
        while end < spoken.count, end == index || spoken.follows(end), spoken.tokens[end].isNumber || spoken.key(end) == "1", !isOrdinal(end) { end += 1 }
        // « four oh four » : trois chiffres dits un par un, un zéro au milieu ; « at seven oh five » : une heure.
        if english, end - index == 2, isSpelled(index..<end), ["oh ", "o "].contains(where: spoken.text(index + 1).lowercased().hasPrefix), !isGlued(index), !isGlued(end) {
            if let hour = count(index), (1...12).contains(hour), ["at", "by", "until", "till", "around", "before", "after"].contains(previous(index)) || ["am", "pm"].contains(next(end)) || ["a", "p"].contains(next(end)) && next(end + 1) == "m" {
                write(index..<end, "\(hour):" + spoken.tokens[index + 1].writtenDigits)
                return end
            }
            write(index..<end, spoken.tokens[index..<end].map(\.writtenDigits).joined())
            return end
        }
        guard end - index >= 3, isSpelled(index..<end), next(end).isEmpty || MeaningGuard.light.contains(next(end)), !isGlued(index), !isGlued(end) else { return nil }
        let digits = spoken.tokens[index..<end].map { $0.digits.isEmpty ? "1" : $0.digits }
        let isDigitByDigit = digits.allSatisfy { $0.count == 1 }
        guard !isDigitByDigit || digits.count >= 4 && isSecret(index) || digits.count >= 4 && !zip(digits, digits.dropFirst()).allSatisfy({ Int($0)! + 1 == Int($1)! }) else { return nil }
        write(index..<end, digits.joined(separator: isDigitByDigit || digits.joined().count == 5 ? "" : " "))
        return end
    }

    /// « à neuf heures et quart » → « à 9h15 », « sept heures moins le quart » → « 6h45 », « deux heures et demie de route » → « 2h30 de route ».
    private mutating func readClock(_ index: Int) -> Int? {
        guard !english else { return readEnglishClock(index) }
        guard let hour = value(index) ?? (spoken.key(index) == "1" ? 1 : nil), hour < 24, next(index + 1) == "h" else { return nil }
        var end = index + 2, minute = 0, isExact = false, isRound = false
        switch (next(end), next(end + 1), next(end + 2)) {
        case ("et", "quart", _): (minute, end, isRound) = (15, end + 2, true)
        case ("et", "demi", _), ("et", "demie", _): (minute, end, isRound) = (30, end + 2, true)
        case ("moins", "le", "quart"): (minute, end, isExact) = (-15, end + 3, true)
        case ("3", "quarts", _), ("3", "quart", _): (minute, end) = (45, end + 2)
        case ("et", "3", "quarts"), ("et", "3", "quart"): (minute, end) = (45, end + 3)
        case ("moins", _, _):
            if let less = number(end + 1), [5, 10, 20, 25].contains(less), !isUnit(end + 2) { (minute, end, isExact) = (-less, end + 2, true) }
        default:
            if let more = number(end), more < 60, !isUnit(end + 1), !timeUnits.contains(next(end + 1)), !countsNoun(end) { (minute, end) = (more, end + 1) }
        }
        let isRange = ["de", "entre"].contains(previous(index)) && ["a", "et"].contains(next(end))
            && (number(end + 1) != nil && next(end + 2) == "h" || Self.noons.contains(next(end + 1)))
        // « entre midi et deux heures ».
        let isLinked = (clockEnd == index - 1 || Self.noons.contains(previous(index, 2))) && ["a", "et", "ou"].contains(previous(index))
        let before = previous(index)
        // « à deux heures de Paris » est une distance.
        let isDistance = before == "a" && next(end) == "de" && next(end + 2) != "apres"
        // « On a deux heures » n'est pas « on arrive à deux heures ».
        let isAt = before == "a" && spoken.text(index - 1) != "a" && !isDistance
        // « à une heure » aussi, peut-être.
        if isDistance && minute == 0 || hour == 1 && (minute == 0 || isDistance) { return keepHour(index, hour, end) }
        // « Une heure moins le quart » : midi ou minuit et quarante-cinq, on ne sait pas.
        if isExact, hour <= 1 { return end }
        let isMoment = isExact || isRange || isLinked || isAt || ["vers", "des"].contains(before) || before == "est" && previous(index, 2) == "il" || moments.contains(before)
            || before == "avant" && next(end) != "de" || before == "apres" && hour >= 7 && next(end).isEmpty
        // « le bus de sept heures cinquante », « deux heures et demie de route » : heure ou durée, « 7h50 » s'écrit pareil, sauf
        // sur douze heures. « Une heure et demie » se lit mieux en lettres, et « 2:30 de route » ne se lit pas.
        let hasMinutes = end > index + 2 && !(isRound && (hour == 1 || dates.timeStyle == .colon))
        guard isMoment || hasMinutes && !dates.usesTwelveHour(english: english) else { return hasMinutes || isRound ? keepHour(index, hour, end) : nil }
        if isMoment { clockEnd = end }
        // Le mot « heures » écrit entre des chiffres garde sa place : le format des dates s'en charge.
        // « 6 heures 5 » de la transcription aussi : « 6h05 ».
        guard isSpelled(index..<end) || isExact || isRound || (1...9).contains(minute) && spoken.text(end - 1).count == 1 && spoken.text(index + 1).lowercased().hasPrefix("heure") else { return end }
        let total = (hour * 60 + minute + 1_440) % 1_440
        write(index..<end, dates.usesTwelveHour(english: english) ? "\(total / 60) h" + (total % 60 == 0 ? "" : " " + DictationDateFormat.twoDigits(total % 60))
              : dates.time(hour: total / 60, minute: total % 60, english: english))
        return end
    }

    /// « à huit heures deux personnes attendaient », « à huit heures vingt clients » : le second nombre compte la suite.
    func countsNoun(_ index: Int) -> Bool {
        let after = next(index + 1)
        guard isSpelled(index..<(index + 1)), !after.isEmpty, after.allSatisfy(\.isLetter), !Self.unspecific.contains(after), !["precises", "precise", "tapantes", "petantes", "pile"].contains(after) else { return false }
        return after.count > 3 && "sx".contains(after.last ?? " ") && !weekdays.contains(after)
    }

    /// Une durée : « deux heures de route » → « 2 heures de route » ; « une heure » reste.
    private mutating func keepHour(_ index: Int, _ hour: Int, _ end: Int) -> Int {
        if hour > 1, isSpelled(index..<(index + 1)) { write(index..<(index + 1), "\(hour)") }
        return end
    }

    /// « at three thirty » → « at 3:30 », « by nine fifteen pm » → « by 9:15 pm » ; `DateTimeWriter` pose le format choisi.
    private mutating func readEnglishClock(_ index: Int) -> Int? {
        guard let hour = value(index) ?? (spoken.key(index) == "1" ? 1 : nil), (1...12).contains(hour) else { return nil }
        // « three p m » : les deux lettres se disent une à une.
        func isSpaced(_ at: Int) -> Bool { ["a", "p"].contains(next(at)) && next(at + 1) == "m" }
        if isSpaced(index + 1), isSpelled(index..<(index + 1)) {
            write(index..<(index + 3), "\(hour) \(next(index + 1))m")
            return index + 3
        }
        guard let minute = number(index + 1), (10...59).contains(minute), isSpelled(index..<(index + 2)) else { return nil }
        if isSpaced(index + 2) {
            write(index..<(index + 4), "\(hour):\(minute) \(next(index + 2))m")
            return index + 4
        }
        guard ["am", "pm"].contains(next(index + 2)) || ["at", "by", "until", "around", "before", "after", "from", "to"].contains(previous(index))
                && (next(index + 2).isEmpty || ["on", "in", "to", "and", "or", "for", "with", "tomorrow", "today", "tonight"].contains(next(index + 2))) else { return nil }
        write(index..<(index + 2), "\(hour):\(minute)")
        return index + 2
    }

    /// « vingt-quatre octobre », « premier mars deux mille vingt-sept », « du trois au cinq novembre », « November third ».
    private mutating func readDate(_ index: Int) -> Int? {
        let isFirst = spoken.key(index) == "1e"
        guard let day = Int(spoken.tokens[index].digits), (1...31).contains(day), isFirst || english || !isOrdinal(index) else { return nil }
        let isMonth = { (key: String) in DateTimeWriter.monthsByName[key] != nil }
        if english {
            // « in twenty twenty-five » → « in 2025 ».
            if [19, 20].contains(day), let year = number(index + 1), (10...99).contains(year), isSpelled(index..<(index + 2)),
               isMonth(previous(index)) || index > 1 && spoken.gap(index).trimmingCharacters(in: .whitespaces) == "," && spoken.tokens[index - 1].isNumber && isMonth(previous(index - 1))
                || ["in", "since", "until", "by", "of", "from", "before", "after", "year"].contains(previous(index)), !isUnit(index + 2) {
                write(index..<(index + 2), "\(day)\(year)")
                return index + 2
            }
            let suffix = isOrdinal(index) ? ["1": "st", "2": "nd", "3": "rd"][String(day % 10)].flatMap { (11...13).contains(day) ? nil : $0 } ?? "th" : ""
            // « In June twenty people applied » : vingt compte des gens.
            let follows = isMonth(previous(index)) && spoken.text(index - 1).first?.isUppercase == true && (isOrdinal(index) || !countsPeople(index))
            // « Happy Fourth of July » : la fête, pas la date.
            if day == 4, next(index + 1) == "of", next(index + 2) == "july", spoken.text(index).first?.isUppercase == true, !opensSentence(index) { return index + 3 }
            guard follows || isMonth(next(index + 1)) || next(index + 1) == "of" && isMonth(next(index + 2)), isSpelled(index..<(index + 1)) else { return nil }
            write(index..<(index + 1), "\(day)" + suffix)
            return index + 1
        }
        let number = isFirst ? "1er" : "\(day)"
        if isMonth(next(index + 1)) {
            if isSpelled(index..<(index + 1)) { write(index..<(index + 1), number) }
            if let year = self.number(index + 2), (1_000...2_999).contains(year), isSpelled((index + 2)..<(index + 3)) {
                write((index + 2)..<(index + 3), "\(year)")
                return index + 3
            }
            return index + 2
        }
        // Le mois vaut pour les deux jours ; « mardi trois » n'en a pas.
        let other = next(index + 2) == "le" ? index + 3 : index + 2
        let isRange = ["du", "le", "les"].contains(previous(index)) && ["au", "et", "ou"].contains(next(index + 1)) && self.number(other) != nil && isMonth(next(other + 1))
        let isBeforeTime = previous(index) == "le" && next(index + 1) == "a" && self.number(index + 2) != nil && next(index + 3) == "h"
        guard isRange || isBeforeTime || weekdays.contains(previous(index)) && next(index + 1).isEmpty, isSpelled(index..<(index + 1)) else { return nil }
        write(index..<(index + 1), number)
        return index + 1
    }

    /// « twenty people », « two members » : un nom au pluriel suit.
    private func countsPeople(_ index: Int) -> Bool {
        let after = next(index + 1)
        return ["people", "men", "women", "children"].contains(after) || after.count > 3 && after.hasSuffix("s") && !MeaningGuard.light.contains(after)
    }

    /// « version trois point cinq » → « version 3.5 » ; en français, les décimales se disent « virgule ». En anglais, trois parts.
    private mutating func readVersion(_ index: Int) -> Int? {
        var parts = [spoken.tokens[index].writtenDigits], end = index + 1
        while next(end) == "point", spoken.follows(end + 1), end + 1 < spoken.count, !isOrdinal(end + 1), !spoken.tokens[end + 1].writtenDigits.isEmpty {
            parts.append(spoken.tokens[end + 1].writtenDigits)
            end += 2
        }
        guard parts.count > (english ? 2 : 1), isSpelled(index..<end) else { return nil }
        write(index..<end, parts.joined(separator: "."))
        return end
    }

    // MARK: Mesures et comptes

    /// « deux virgule cinq » → « 2,5 ».
    private mutating func readDecimal(_ index: Int) -> Int? {
        guard !isOrdinal(index), next(index + 1) == (english ? "point" : "virgule"), spoken.isDecimal(at: index + 1, english: english), !isOrdinal(index + 2) else { return nil }
        // « At one point two people left » : à un moment.
        if english, spoken.key(index) == "1", ["at", "to"].contains(previous(index)), !isUnit(index + 3), !["million", "billion", "percent", "pourcent"].contains(next(index + 3)), !next(index + 3).isEmpty { return nil }
        let parts = [index, index + 2].map { spoken.tokens[$0].digits.isEmpty ? "1" : spoken.tokens[$0].digits }
        // « zero point two five », « trois virgule un quatre » : les décimales se disent aussi chiffre par chiffre.
        var end = index + 3, decimals = parts[1]
        while decimals.count == end - index - 2, spoken.follows(end), end < spoken.count, !isOrdinal(end), isSpelled(end..<(end + 1)), let digit = number(end), digit < 10 {
            decimals += "\(digit)"
            end += 1
        }
        if !isSpelled((index + 2)..<(index + 3)) || !next(end).isEmpty && !closesNumber(end) && !isUnit(end) && next(end) != "pourcent" { (end, decimals) = (index + 3, parts[1]) }
        write(index..<end, parts[0] + (english ? "." : ",") + decimals)
        return end
    }

    /// « vingt-cinq euros », « trois euros cinquante », « quinze pour cent », « deux millions ».
    private mutating func readAmount(_ index: Int) -> Int? {
        guard let value = value(index) else { return nil }
        if let end = readParts(index, value) { return end }
        if value >= 1_000_000 { return readMillions(index, value) }
        guard isUnit(index + 1) else { return nil }
        // « seize go » → « 16 Go ».
        let isBytes = !english && ["go", "mo", "to", "ko"].contains(spoken.text(index + 1))
        if isBytes {
            write(index..<(index + 2), "\(value) " + spoken.text(index + 1).capitalizedStart)
        } else if isSpelled(index..<(index + 1)) { write(index..<(index + 1), "\(value)") }
        return index + 2
    }

    /// « deux millions » → « 2 millions », « deux millions cinq cent mille » → « 2 500 000 » ; « un million et demi » reste.
    private mutating func readMillions(_ index: Int, _ value: Int) -> Int {
        let words = spoken.text(index).split(whereSeparator: \.isWhitespace).map(String.init), last = words.last ?? ""
        guard isSpelled(index..<(index + 1)), !["demi", "demie"].contains(last.lowercased()) else { return index + 1 }
        let factor = last.lowercased().hasPrefix("million") ? 1_000_000 : ["milliard", "billion"].contains(where: last.lowercased().hasPrefix) ? 1_000_000_000 : 1
        guard value != factor else { return index + 1 }
        write(index..<(index + 1), factor == 1 || value % (factor / 1_000) != 0 ? numbers.grouped("\(value)", english: english)
              : "\(Decimal(value) / Decimal(factor)) \(last)".replacingOccurrences(of: ".", with: english ? "." : ","))
        return index + 1
    }

    /// Mesure dite en deux parts : « trois euros cinquante » → « 3,50 euros », « un mètre cinq » → « 1 m 05 », « soixante-huit kilos
    /// cinq » → « 68,5 kilos ».
    private mutating func readParts(_ index: Int, _ value: Int) -> Int? {
        // « two $5 » : le signe va avec le nombre qui le suit.
        guard let rest = number(index + 2), rest > 0, !isGlued(index), !isGlued(index + 3),
              !spoken.gap(index + 2).isEmpty || spoken.gap(index + 1).isEmpty else { return nil }
        let unit = next(index + 1), after = next(index + 3), decimal = english ? "." : ",", range = index..<(index + 3)
        let closes = closesNumber(index + 3)
        if units[unit] == true, isSpelled(range) || value > 1, rest < 100, closes {
            write(range, "\(value)" + decimal + DictationDateFormat.twoDigits(rest) + " " + spoken.text(index + 1))
        } else if unit == "m", !english, rest < 100, !isUnit(index + 3), after != "virgule", isSpelled(range) {
            write(range, "\(value) m " + DictationDateFormat.twoDigits(rest))
        } else if unit == "kg", rest < 10, closes, isSpelled(range) {
            write(range, "\(value)" + decimal + "\(rest) " + spoken.text(index + 1))
        } else { return nil }
        return index + 3
    }

    /// Rien de compté ne suit : la phrase s'arrête ou reprend par un petit mot (« trois euros cinquante la pièce »).
    func closesNumber(_ index: Int) -> Bool {
        let after = next(index)
        return after.isEmpty || MeaningGuard.light.contains(after) || ["chacun", "chacune", "piece", "each", "per"].contains(after) || after.hasPrefix("fau")
    }

    /// « go » et « to » sont des octets en français, des mots de tous les jours en anglais.
    func isUnit(_ index: Int) -> Bool {
        let unit = next(index)
        return units[unit] != nil && !(english && ["go", "to"].contains(spoken.text(index).lowercased()))
    }

    /// Nombre qui compte : en chiffres au-delà de dix, derrière un nom numéroté (« étape trois ») ou face à un grand nombre
    /// (« entre huit et douze ») ; sinon selon le réglage.
    private mutating func readCount(_ index: Int) {
        guard let value = value(index) else { return }
        let range = index..<(index + 1), written = spoken.text(index), after = next(index + 1)
        if labels.contains(previous(index)) { labelled = index }
        // « le zéro quatre », « le lot zéro trois » : le zéro a été dit.
        let digits = spoken.tokens[index].digits
        if digits == "00" {
            // « Match nul, zéro zéro ».
            if isNear(index, Self.playing.union(["nul", "match"]), within: 8), isSpelled(range) { write(range, "0-0") }
            return
        }
        if isSpelled(range), digits.hasPrefix("0"), digits.count > 1, closesNumber(index + 1), number(index + 1) == nil, !(spoken.follows(index) && self.value(index - 1) != nil) { return write(range, digits) }
        // « Le loyer est passé à mille cinq » : 1 500 ; ailleurs, on ne sait pas.
        if !english, (1_000...9_999).contains(value), (2...9).contains(value % 1_000), isSpelled(range), closesNumber(index + 1), !["en", "depuis", "annee", "annees", "saison", "euro"].contains(previous(index)), !labels.contains(previous(index)) {
            if isNear(index, Self.earning, within: 6) { return write(range, numbers.grouped("\(value / 1_000 * 1_000 + value % 1_000 * 100)", english: false)) }
            if value < 2_000 { return }
        }
        guard isSpelled(range) else { return group(value, at: index) ? () : spell(value, at: index) }
        let isAdjacent = number(index + 1) != nil || spoken.follows(index) && self.value(index - 1) != nil
        guard value > 0, !isAdjacent, !isIdiom(value, at: index), !["cent", "cents", "mille", "hundred", "thousand"].contains(written.lowercased()) || counts(round: index) else { return }
        // « At one point three of us left » : à un moment.
        if english, previous(index) == "point", previous(index, 2) == "1" { return }
        if labels.contains(previous(index)) || isSerial(index), closesNumber(index + 1) || !after.allSatisfy(\.isLetter) {
            labelled = index
            return write(range, "\(value)")
        }
        let isLarge = value > 10 || isLinkedToLarge(index)
        guard isLarge || isPrecise(index) || !numbers.smallNumbersInWords && counts(at: index) else { return }
        write(range, isGrouped(value, at: index) ? numbers.grouped("\(value)", english: english) : "\(value)")
    }

    private func isLinkedToLarge(_ index: Int) -> Bool {
        if links.contains(next(index + 1)), let other = number(index + 2), other > 10 { return next(index + 1) != "et" || previous(index) == "entre" }
        if links.contains(previous(index)), let other = value(index - 2), other > 10, spoken.follows(index - 1) { return previous(index) != "et" || previous(index, 3) == "entre" }
        return false
    }

    /// Un compte d'une phrase courante, quand le réglage demande des chiffres : « trois fois » → « 3 fois », mais « à deux ».
    private func counts(at index: Int) -> Bool {
        let after = next(index + 1), before = previous(index)
        // Des expressions : « deux tiers », « trois fois rien », « d'une pierre deux coups », « jamais deux sans trois ».
        if ["tiers", "quarts", "sans", "temps", "mouvements"].contains(after) || after == "fois" && next(index + 2) == "rien" || after == "coups" && before == "pierre" { return false }
        if before == "sur", ["fois", "times"].contains(previous(index, 2)) { return true }
        // « entre deux et trois personnes » : les deux nombres s'écrivent pareil.
        if links.contains(after), number(index + 2) != nil, case let noun = next(index + 3), !noun.isEmpty { return !links.contains(noun) && !joints.contains(noun) }
        return !after.isEmpty && !links.contains(after) && !joints.contains(after) && !["ou", "nous", "vous", "eux", "elles"].contains(previous(index)) && !["doigts", "epingles", "pattes"].contains(after)
            && !(previous(index) == "les" && ["tous", "toutes"].contains(previous(index, 2)))
    }

    /// « 3 fois » → « trois fois », seul nombre de sa phrase et devant un mot de tous les jours.
    private mutating func spell(_ value: Int, at index: Int) {
        let words = english ? englishWords : frenchWords
        guard numbers.smallNumbersInWords, words.indices.contains(value), !words[value].isEmpty, spoken.text(index) == "\(value)", !isGlued(index),
              !["dollar", "euro", "sterling"].contains(spoken.key(index - 1)) || spoken.gap(index).contains(where: \.isWhitespace),
              everyday.contains(next(index + 1)) || next(index + 1) == "1e", !labels.contains(previous(index)), !sentence(around: index).contains(where: { $0 != index && spoken.tokens[$0].isNumber && !isOrdinal($0) })
        else { return }
        write(index..<(index + 1), opensSentence(index) ? words[value].capitalizedStart : words[value])
    }

    func sentence(around index: Int) -> Range<Int> {
        let ends = { (gap: String) in gap.contains { ".?!…\n".contains($0) } }
        var start = index, end = index + 1
        while start > 0, !ends(spoken.gap(start)) { start -= 1 }
        while end < spoken.count, !ends(spoken.gap(end)) { end += 1 }
        return start..<end
    }

    func opensSentence(_ index: Int) -> Bool { index == 0 || spoken.gap(index).contains { ".?!…\n".contains($0) } }

    /// Un nombre qui ne compte pas : « Louis quatorze », « les années vingt », « trente-six mille fois », « sur son trente et un ».
    private func isIdiom(_ value: Int, at index: Int) -> Bool {
        let before = previous(index), after = next(index + 1)
        if value < 25, Self.reigns.contains(before) { return true }
        if ["mon", "ton", "son"].contains(before) && value == 31 { return true }
        // « L'Euro deux mille vingt-quatre », « un Bordeaux deux mille dix-huit » : une année.
        if (1_900...2_099).contains(value), closesNumber(index + 1) { return false }
        if value == 1_000, ["morceaux", "facettes", "feux", "sabords", "bornes", "merveilles", "tours"].contains(after) { return true }
        // « le vol AF mille deux cent trois », « la BMW trois cent vingt » : un sigle, pas un nom.
        let isAcronym = !before.isEmpty && value > 10 && spoken.text(index - 1).count > 1 && spoken.text(index - 1).allSatisfy(\.isUppercase)
        if !before.isEmpty, !isAcronym, spoken.text(index - 1).first?.isUppercase == true, !opensSentence(index - 1), !weekdays.contains(before), !labels.contains(before), !Self.products.contains(before), DateTimeWriter.monthsByName[before] == nil { return true }
        return [36, 36_000, 107, 107_000].contains(value) && ["fois", "choses", "chandelles", "solutions", "raisons", "facons", "manieres"].contains(after)
            || value >= 1_000 && value % 1_000 == 0 && ["merci", "mercis", "excuses", "pardons", "bisous", "baisers", "thanks"].contains(after) || value == 400 && after == "coups" || value == 13 && after == "a" && next(index + 2) == "la"
    }

    // MARK: Mots

    private static let retirement = try! NSRegularExpression(pattern: #"\bfour (?:oh|o|zero) one k\b"#, options: .caseInsensitive)
    private static let splitPostcode = try! NSRegularExpression(pattern: #"(?<![0-9.,/])(?<![0-9][ \u00A0\u202F])(0[1-9])[ \u00A0\u202F]([0-9]{3})(?=[ ]\p{Lu}[\p{Ll}\-]{2,}|[ ]cedex)"#)
    private static let dottedClock = try! NSRegularExpression(
        pattern: #"(?<=\b(?:at|by|to|from|until|around|before|after) )(1[0-2]|[1-9])\.([0-5][0-9])(?= ?(?:[ap]\.?m\b|in the (?:morning|afternoon|evening)|at night|tonight|tomorrow))"#,
        options: .caseInsensitive)
    static func words(_ text: String) -> Set<String> { Set(text.split(whereSeparator: \.isWhitespace).map(String.init)) }
    var labels: Set<String> { Self.labels }
    var units: [String: Bool] { Self.units }
    var timeUnits: Set<String> { ["min", "sec", "h", "jour"] }
    private var links: Set<String> { ["a", "et", "ou", "sur", "contre", "to", "and", "or", "of"] }
    private var joints: Set<String> { FidelityGuard.coordinators.union(["de", "que", "qui", "pour", "dans", "sur", "par", "avec", "est", "sont", "of", "is", "are"]) }
    private var moments: Set<String> { weekdays.union(["demain", "hui", "matin", "soir", "midi"]) }
    var weekdays: Set<String> { ["lundi", "mardi", "mercredi", "jeudi", "vendredi", "samedi", "dimanche"] }
    private var everyday: Set<String> { Self.everyday }
    private var frenchWords: [String] { ["", "", "deux", "trois", "quatre", "cinq", "six", "sept", "huit", "neuf", "dix"] }
    private var englishWords: [String] { ["", "", "two", "three", "four", "five", "six", "seven", "eight", "nine"] }

    private static let scales = words("million millions milliard milliards billion billions")
    private static let labels = words("""
        page pages etape etapes chapitre article version niveau numero ligne question exercice partie section chambre salle bus quai voie porte lot \
        allee batiment rangee siege piste pages chapitres articles versions niveaux numeros lignes questions exercices parties sections chambres \
        salles voies portes lots phases figures tableaux annexes options episodes saisons colonnes cases points steps chapters lines rooms seasons episodes \
        appartement appart studio escalier terminal hall stand couloir dossard table poste paragraphe alinea scenario semestre trimestre lecon module \
        semaine jalon palier top formule ligue division classe groupe issue ticket pr port erreur error code facture commande reference ref matricule vol bug dossier lettre annee metro tram rer \
        sprint phase figure tableau annexe option episode saison tome volume colonne case point step chapter number line room gate season episode part
        """)
    private static let earning = words("loyer loyers salaire gagne gagner gagnait touche paie paye payer coute coutait prix budget facture devis vaut monte descend net brut")
    private static let reigns = words("louis henri charles philippe francois napoleon jean pie benoit leon gregoire clement innocent")
    private static let everyday = words("""
        fois derniers dernieres autres jour semaines mois personnes enfants amis amies choses times first last other days weeks \
        months people kids friends things
        """)
    /// Unités d'une mesure, vrai pour une monnaie.
    private static let units: [String: Bool] = {
        var units = ["degre": false, "ms": false, "h": false, "min": false]
        for word in words("""
            centime centimes balles francs hectare hectares calorie calories kcal pouces pixel pixels megapixels tonne tonnes decibels carats bits \
            bitcoin bitcoins ether ethers yens yuans dirhams dinars feet foot inches miles mile pounds ounces bucks cents acres gallons yards
            """) { units[word] = false }
        for unit in MeasureUnit.allCases {
            for form in unit.spokenForms { if let key = SpokenForm("20 " + form).tokens.dropFirst().first?.key { units[key] = unit.isCurrency } }
        }
        return units
    }()
}
