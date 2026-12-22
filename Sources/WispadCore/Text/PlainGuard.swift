import Foundation

/// Garde-fou des langues dont Wispad ne connaît pas la grammaire. Il compare ce qui a été dit et ce que le modèle rend, mot à mot
/// (signe à signe en chinois et en japonais), et refuse en bloc une réponse qui allonge, perd, copie, change un nombre, retourne
/// une négation ou remplace un mot par un autre qui ne lui ressemble pas. Refusée, la transcription est collée.
enum PlainGuard {
    static func isFaithful(transcript: String, corrected: String, contexts: [String] = [], hearings: [String] = [],
                           dictionary: [String] = [], language: DictationLanguage) -> Bool {
        let words = LanguageWords.of(language)
        guard !breaksList(corrected) || breaksList(transcript) else { return false }
        // Une hésitation n'est pas un mot perdu.
        func tokens(_ text: String) -> PlainTokens { PlainTokens(PlainHesitations.remove(text, language: language), language) }
        let heard = tokens(transcript), written = tokens(droppingListNumbers(corrected))
        guard !heard.items.isEmpty, !written.items.isEmpty else { return false }
        let spoken = heard.items.count
        guard written.items.count <= spoken + max(4, spoken / 4) else { return false }
        let others = hearings.map { PlainTokens($0, language) }
        let known = Set(heard.keys).union(others.flatMap(\.keys))
        guard !copies(written, contexts: contexts.map { PlainTokens($0, language) }, known: known) else { return false }
        guard !changesScript(heard: heard, written: written, language: language) else { return false }

        let cues = words.repairs.map { PlainTokens($0, language).keys }
        let hasCue = cues.contains { contains(heard.keys, $0) }
        guard keepsNumbers(heard: heard, written: written, others: others, hasRepair: hasCue, language: language) else { return false }
        guard keepsNegations(heard: heard, written: written, hasRepair: hasCue, words: words, language: language) else { return false }

        // Trop de mots partis : inutile d'aligner deux textes sans rapport.
        let kept = Dictionary(grouping: written.keys, by: { $0 }).mapValues(\.count)
        let shared = Dictionary(grouping: heard.keys, by: { $0 }).reduce(0) { $0 + min($1.value.count, kept[$1.key] ?? 0) }
        guard spoken < 40 || shared * 2 >= written.items.count else { return false }

        let judge = Judge(heard: heard, written: written, others: others, known: known, words: words, cues: cues,
                          tics: words.tics.map { PlainTokens($0, language).keys },
                          terms: Set(dictionary.map { PlainTokens($0, language).keys.joined() }), language: language)
        var lost = 0
        for change in changes(from: heard.keys, to: written.keys) {
            guard let missing = judge.lost(in: change) else { return false }
            lost += missing
        }
        return lost <= spoken / 10
    }

    // MARK: Alignement

    /// Passage qui diffère : ce qui a été dit et ce qui est écrit à sa place.
    struct Change { var heard: Range<Int>, written: Range<Int> }

    static func changes(from heard: [String], to written: [String]) -> [Change] {
        var removed = Set<Int>(), inserted = Set<Int>()
        for step in written.difference(from: heard) {
            switch step {
            case let .remove(offset, _, _): removed.insert(offset)
            case let .insert(offset, _, _): inserted.insert(offset)
            }
        }
        var result: [Change] = []
        var left = 0, right = 0
        while left < heard.count || right < written.count {
            let start = (left, right)
            while removed.contains(left) { left += 1 }
            while inserted.contains(right) { right += 1 }
            if start != (left, right) { result.append(Change(heard: start.0..<left, written: start.1..<right)) }
            left += 1
            right += 1
        }
        return result
    }

    static func contains(_ keys: [String], _ phrase: [String]) -> Bool {
        guard !phrase.isEmpty, keys.count >= phrase.count else { return false }
        return (0...keys.count - phrase.count).contains { keys[$0..<$0 + phrase.count].elementsEqual(phrase) }
    }

    // MARK: Règles d'ensemble

    /// Huit mots de suite pris au contexte, dont deux que personne n'a dits.
    private static func copies(_ written: PlainTokens, contexts: [PlainTokens], known: Set<String>) -> Bool {
        let length = 8
        guard written.items.count >= length else { return false }
        for context in contexts where context.items.count >= length {
            let runs = Set((0...context.items.count - length).map { Array(context.keys[$0..<$0 + length]) })
            for start in 0...written.items.count - length {
                let run = Array(written.keys[start..<start + length])
                if run.filter({ !known.contains($0) }).count >= 2, runs.contains(run) { return true }
            }
        }
        return false
    }

    /// Chinois traditionnel rendu en simplifié, ou l'inverse : même lecture, autre écriture que celle de la personne.
    private static func changesScript(heard: PlainTokens, written: PlainTokens, language: DictationLanguage) -> Bool {
        guard language == .chinese else { return false }
        let said = Set(heard.keys)
        return written.keys.contains { sign in
            guard !said.contains(sign) else { return false }
            return ["Hans-Hant", "Hant-Hans"].contains { name in
                guard let other = sign.applyingTransform(StringTransform(name), reverse: false) else { return false }
                return other != sign && said.contains(other)
            }
        }
    }

    /// Les mêmes chiffres dans le même ordre, ou chaque nombre retrouvé de l'autre côté, en chiffres ou en lettres.
    private static func keepsNumbers(heard: PlainTokens, written: PlainTokens, others: [PlainTokens], hasRepair: Bool,
                                     language: DictationLanguage) -> Bool {
        for (symbol, stems) in symbols where written.text.filter({ $0 == symbol }).count > heard.text.filter({ $0 == symbol }).count {
            guard stems.contains(where: heard.text.lowercased().contains) else { return false }
        }
        let said = heard.numbers, wrote = written.numbers
        if said.joined() == wrote.joined() { return true }
        let heardText = heard.keys.joined(), writtenText = written.keys.joined()
        let isHeard = wrote.allSatisfy { number in
            said.contains(number) || others.contains { $0.numbers.contains(number) }
                || PlainNumbers.spelled(number, language).contains(where: heardText.contains)
        }
        let isRepeated = Set(said).count < said.count
        return isHeard && said.allSatisfy { number in
            wrote.contains(number) || hasRepair || PlainNumbers.spelled(number, language).contains(where: writtenText.contains)
        } && (hasRepair || isRepeated || said.filter(wrote.contains) == wrote.filter(said.contains))
    }

    /// Mot écrit d'un signe : « 5 Prozent » → « 5 % », jamais « 5 Euro » → « 5 % ».
    static let symbols: [Character: [String]] = [
        "%": ["proz", "ciento", "cento", "procent", "εκατ", "مئة", "مائة", "المية", "百分", "パーセント", "퍼센트", "프로", "phần trăm"],
        "€": ["eur", "ευρ", "يورو", "欧元", "歐元", "ユーロ", "유로"],
        "$": ["dol", "dól", "δολ", "دولار", "美元", "美金", "ドル", "달러", "đô"],
        "£": ["pfund", "pond", "libra", "sterlin", "funt", "λίρ", "جنيه", "英镑", "英鎊", "ポンド", "파운드", "bảng"],
    ]

    /// Chinois, japonais et coréen : la négation est un morceau de mot, comptée sur tout le texte. Ailleurs, `Judge` la suit
    /// passage par passage.
    private static func keepsNegations(heard: PlainTokens, written: PlainTokens, hasRepair: Bool, words: LanguageWords,
                                       language: DictationLanguage) -> Bool {
        guard language.isUnspaced || language == .korean else { return true }
        func count(_ tokens: PlainTokens) -> Int {
            // « 不不不 » : un bégaiement ne nie qu'une fois.
            var keys = tokens.keys
            keys = keys.enumerated().filter { $0.offset == 0 || keys[$0.offset - 1] != $0.element }.map(\.element)
            let text = " " + keys.joined(separator: language.isUnspaced ? "" : " ") + " "
            return words.negations.reduce(0) { $0 + text.components(separatedBy: $1).count - 1 }
                // « 안 가요 » nie ; « 안녕 » non.
                + (language == .korean ? text.components(separatedBy: " 안 ").count - 1 : 0)
        }
        let said = count(heard), wrote = count(written)
        return wrote == said || wrote < said && hasRepair
    }

    /// Une seule puce, ou une phrase qui continue sous la liste (« - Arroz », puis « para la cena. ») : la mise en liste l'a cassée.
    private static func breaksList(_ text: String) -> Bool {
        let lines = text.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let bullets = lines.indices.filter { lines[$0].hasPrefix("- ") || lines[$0].hasPrefix("• ") }
        guard let last = bullets.last else { return false }
        return bullets.count == 1 || last + 1 < lines.count && lines[last + 1].first?.isLowercase == true
    }

    /// « 1. », « 2. » posés par la mise en liste ne sont pas des nombres dits.
    private static func droppingListNumbers(_ text: String) -> String {
        var lines = text.components(separatedBy: "\n")
        var next = 1
        for index in lines.indices where lines[index].range(of: "^\\s*\(next)[.)、．]\\s*", options: .regularExpression) != nil { next += 1 }
        guard next > 2 else { return text }
        var number = 1
        for index in lines.indices {
            guard let marker = lines[index].range(of: "^\\s*\(number)[.)、．]\\s*", options: .regularExpression) else { continue }
            lines[index].removeSubrange(marker)
            number += 1
        }
        return lines.joined(separator: "\n")
    }
}

// MARK: - Un passage

/// Juge chaque passage qui diffère.
private struct Judge {
    let heard: PlainTokens, written: PlainTokens, others: [PlainTokens]
    let known: Set<String>
    let words: LanguageWords
    let cues: [[String]], tics: [[String]]
    let terms: Set<String>
    let language: DictationLanguage

    /// Mots de sens perdus dans ce passage ; nil quand le passage trahit ce qui a été dit.
    func lost(in change: PlainGuard.Change) -> Int? {
        let removed = Array(heard.items[change.heard]), inserted = Array(written.items[change.written])
        let before = removed.map(\.key), after = inserted.map(\.key)
        // « git hub » → « GitHub », « zusammen arbeiten » → « zusammenarbeiten ».
        if before.joined() == after.joined() { return 0 }
        let isRepair = before.count > 1 && before.count <= 16 && cues.contains { PlainGuard.contains(before, $0) }
        guard keepsNegation(change, before: before, after: after, isRepair: isRepair) else { return nil }
        guard after.allSatisfy(isSameMember) else { return nil }
        let match = language.isUnspaced ? signs(change, before: before, after: after) : wording(change, before: before, after: after)
        guard let missing = match else { return nil }
        return isRepair ? 0 : missing
    }

    private func isLight(_ key: String) -> Bool { words.light.contains(key) }

    private func keepsNegation(_ change: PlainGuard.Change, before: [String], after: [String], isRepair: Bool) -> Bool {
        guard !language.isUnspaced, language != .korean else { return true }
        let said = before.filter(words.negations.contains).count, wrote = after.filter(words.negations.contains).count
        // « nao » et « khong », entendus sans accents, niaient déjà.
        let heardLoosely = before.filter { key in words.negations.contains { sound($0) == sound(key) } }.count
        if wrote > heardLoosely { return false }
        if wrote >= said || isRepair { return true }
        // « nicht nicht » : la seconde reste.
        return change.heard.allSatisfy { index in !words.negations.contains(heard.items[index].key) || isRepeated(index, change.heard) }
    }

    /// Jour, mois ou nombre en lettres : seulement s'il a été dit, même quand deux noms se ressemblent.
    private func isSameMember(_ key: String) -> Bool {
        guard !known.contains(key), let member = PlainNumbers.member(key, language) else { return true }
        return known.contains { PlainNumbers.member($0, language) == member }
            || heard.numbers.contains { "n\(Int($0) ?? -1)" == member }
    }

    /// Le même mot vient d'être dit ou va l'être : un bégaiement, ou une phrase reprise.
    private func isRepeated(_ index: Int, _ passage: Range<Int>) -> Bool {
        let key = heard.items[index].key
        let near = max(0, index - 8)..<min(heard.items.count, index + 9)
        return near.contains { $0 != index && !passage.contains($0) && heard.items[$0].key == key } || passage.contains(index + 1) && heard.items[index + 1].key == key
    }

    // MARK: Langues à espaces

    private func wording(_ change: PlainGuard.Change, before: [String], after: [String]) -> Int? {
        let whole = Self.likeness(sound(before.joined()), sound(after.joined()))
        var explained = Set<Int>()
        let letters = after.filter { $0.first?.isNumber != true }
        let abbreviated = initials(letters.joined(), in: before)
        explained.formUnion(abbreviated)
        for key in abbreviated.isEmpty ? after : after.filter({ $0.first?.isNumber == true }) {
            if key.first?.isNumber == true {
                let forms = PlainNumbers.spelled(key, language)
                for (index, said) in before.enumerated() where forms.contains(where: { $0.contains(said) }) { explained.insert(index) }
                continue
            }
            // « 3 » écrit « tres ».
            if let member = PlainNumbers.member(key, language), let index = before.firstIndex(where: { "n\($0)" == member }) {
                explained.insert(index)
                continue
            }
            // Le meilleur mot, ou couple de mots, dit à cet endroit.
            var best = 0.0, place = 0..<0
            for index in before.indices {
                for end in index..<min(before.count, index + 3) {
                    let said = before[index...end].joined()
                    let score = said == key ? 1 : isShort(key, for: Array(before[index...end])) ? 0.9 : Self.likeness(sound(said), sound(key))
                    if score > best { (best, place) = (score, index..<end + 1) }
                }
            }
            let isTerm = terms.contains(key) || terms.contains { $0.contains(key) && terms.contains(after.joined()) }
            if best >= (isTerm ? 0.3 : 0.5) {
                explained.formUnion(place)
            } else if whole >= 0.6 {
                explained.formUnion(before.indices)
            } else if others.contains(where: { $0.keys.contains(key) }) {
                // L'autre écoute l'a entendu à cette place.
                explained.formUnion(before.indices)
            } else if !isLight(key) {
                return nil
            }
        }
        let phrase = ticsRemoved(before)
        return change.heard.enumerated().filter { offset, index in
            let key = before[offset]
            return !explained.contains(offset) && !isLight(key) && !phrase.contains(offset) && !isRepeated(index, change.heard)
                && !isSymbol(key) && !(heard.items[index].isNumber)
        }.count
    }

    /// « Prozent » écrit « % ».
    private func isSymbol(_ key: String) -> Bool {
        PlainGuard.symbols.contains { symbol, stems in
            written.text.contains(symbol) && !heard.text.contains(symbol) && stems.contains { key.contains($0) || $0.contains(key) }
        }
    }

    /// Places des tics de l'oral et des « pardon » dans un passage.
    private func ticsRemoved(_ keys: [String]) -> Set<Int> {
        var places = Set<Int>()
        for tic in tics + cues.filter({ !$0.contains(where: words.negations.contains) }) where !tic.isEmpty && keys.count >= tic.count {
            for start in 0...keys.count - tic.count where keys[start..<start + tic.count].elementsEqual(tic) {
                places.formUnion(start..<start + tic.count)
            }
        }
        return places
    }

    /// « Nr. » pour « Nummer », « Dr. » pour « Doktor » : mêmes lettres, dans l'ordre, dès la première.
    private func isShort(_ key: String, for said: [String]) -> Bool {
        guard said.count == 1, let word = said.first, key.count >= 2, key.count <= 4, word.count > key.count + 1, key.first == word.first else { return false }
        var rest = Substring(word)
        for letter in key {
            guard let place = rest.firstIndex(of: letter) else { return false }
            rest = rest[rest.index(after: place)...]
        }
        return true
    }

    /// « z. B. » pour « zum Beispiel », « usw. » pour « und so weiter ».
    private func initials(_ letters: String, in before: [String]) -> Range<Int> {
        guard (2...5).contains(letters.count), before.count >= letters.count else { return 0..<0 }
        let start = (0...before.count - letters.count).first { String(before[$0..<$0 + letters.count].compactMap(\.first)) == letters }
        return start.map { $0..<$0 + letters.count } ?? 0..<0
    }

    // MARK: Chinois et japonais

    private func signs(_ change: PlainGuard.Change, before: [String], after: [String]) -> Int? {
        let tics = ticsRemoved(before)
        let said = change.heard.enumerated().filter { offset, index in
            !tics.contains(offset) && !isLight(before[offset]) && !isRepeated(index, change.heard) && !heard.items[index].isNumber
        }.map(\.element)
        let wrote = change.written.filter { !isLight(written.items[$0].key) && !written.items[$0].isNumber }
        if wrote.isEmpty { return written.items[change.written].contains(where: \.isNumber) || hasNewSymbol ? 0 : said.count }
        let text = after.joined()
        if others.contains(where: { $0.keys.joined().contains(text) }) { return 0 }
        if said.isEmpty {
            // Une particule oubliée (« を », « は ») ne dit rien de neuf.
            return language == .japanese && wrote.count <= 2 && wrote.allSatisfy { written.items[$0].isKana } ? 0 : nil
        }
        let heardAloud = heard.reading(change.heard), writtenAloud = written.reading(change.written)
        let same = Self.likeness(heardAloud, writtenAloud)
        if same >= 0.5 {
            // Neuf kana font quatre kanji sans rien perdre : la longueur se mesure à l'oreille.
            let missing = max(0, heardAloud.count - writtenAloud.count) * said.count / max(1, heardAloud.count)
            return max(0, missing - 1)
        }
        return terms.contains(where: { $0.contains(text) }) && same >= 0.3 ? 0 : nil
    }

    private var hasNewSymbol: Bool {
        PlainGuard.symbols.keys.contains { written.text.contains($0) && !heard.text.contains($0) }
    }

    // MARK: Ressemblance

    /// Un mot tel qu'il s'entend à peu près : sans accents, et lettre à lettre en coréen.
    private func sound(_ key: String) -> String {
        if language == .korean { return key.decomposedStringWithCanonicalMapping }
        return key.folding(options: .diacriticInsensitive, locale: nil).replacingOccurrences(of: "đ", with: "d")
    }

    /// 1 pour deux mots identiques, 0 pour deux mots sans rien de commun. Les scalaires, et non les caractères : le coréen se
    /// compare par jamo.
    static func likeness(_ left: String, _ right: String) -> Double {
        let a = Array(left.unicodeScalars), b = Array(right.unicodeScalars)
        guard !a.isEmpty, !b.isEmpty, a.count * b.count <= 250_000 else { return 0 }
        var row = Array(0...b.count)
        for (i, x) in a.enumerated() {
            var corner = row[0]
            row[0] = i + 1
            for (j, y) in b.enumerated() {
                let above = row[j + 1]
                row[j + 1] = min(above + 1, row[j] + 1, corner + (x == y ? 0 : 1))
                corner = above
            }
        }
        return 1 - Double(row[b.count]) / Double(max(a.count, b.count))
    }
}

// MARK: - Mots

/// Mots d'un texte, prêts à être comparés. En chinois et en japonais, un signe est un mot ; un mot latin reste entier.
struct PlainTokens {
    struct Item { var key: String, range: NSRange, isNumber = false, isKana = false }

    let text: String
    private(set) var items: [Item] = []
    /// Nombres en chiffres, dans l'ordre.
    private(set) var numbers: [String] = []
    private let language: DictationLanguage

    var keys: [String] { items.map(\.key) }

    init(_ text: String, _ language: DictationLanguage) {
        self.language = language
        // Une seule forme pour les accents et la pleine chasse ; « 1.000 » et « 1 000 » se lisent « 1000 ».
        let plain = text.precomposedStringWithCanonicalMapping
            .replacingOccurrences(of: #"(?<=\d)[., \u00A0\u202F’'](?=\d{3}(?!\d))"#, with: "", options: .regularExpression)
        self.text = plain
        let source = plain as NSString
        for match in Self.pattern.matches(in: plain, range: NSRange(location: 0, length: source.length)) {
            let raw = source.substring(with: match.range)
            if raw.first?.unicodeScalars.first?.properties.generalCategory == .decimalNumber {
                let digits = String(raw.compactMap { $0.wholeNumberValue }.map { Character(String($0)) })
                items.append(Item(key: digits, range: match.range, isNumber: true))
                numbers.append(digits)
            } else {
                let key = Self.key(raw, language)
                if !key.isEmpty { items.append(Item(key: key, range: match.range, isKana: raw.unicodeScalars.first?.isKana == true)) }
            }
        }
    }

    /// Lecture en lettres latines des mots touchés par un passage : « 行く » et « いく » se lisent pareil.
    func reading(_ passage: Range<Int>) -> String {
        guard let first = passage.first, let last = passage.last else { return "" }
        let range = NSUnionRange(items[first].range, items[last].range)
        if language == .chinese {
            return latin((text as NSString).substring(with: range))
        }
        // La phrase autour suffit au découpage.
        let source = text as NSString
        let start = max(0, range.location - 12), end = min(source.length, NSMaxRange(range) + 12)
        let place = source.rangeOfComposedCharacterSequences(for: NSRange(location: start, length: end - start))
        let around = source.substring(with: place), offset = place.location
        let tokenizer = CFStringTokenizerCreate(nil, around as CFString, CFRange(location: 0, length: around.utf16.count),
                                                kCFStringTokenizerUnitWord, Locale(identifier: "ja") as CFLocale)
        var result = ""
        while CFStringTokenizerAdvanceToNextToken(tokenizer) != [] {
            let token = CFStringTokenizerGetCurrentTokenRange(tokenizer)
            let place = NSRange(location: token.location + offset, length: token.length)
            guard NSIntersectionRange(place, range).length > 0 else { continue }
            let reading = CFStringTokenizerCopyCurrentTokenAttribute(tokenizer, kCFStringTokenizerAttributeLatinTranscription) as? String
            result += latin(reading ?? source.substring(with: place))
        }
        // « とうきょう » et « 東京 » : la voyelle longue s'écrit de deux façons.
        return result.replacingOccurrences(of: "ou", with: "o").replacingOccurrences(of: "oo", with: "o").replacingOccurrences(of: "uu", with: "u")
    }

    private func latin(_ text: String) -> String {
        (text.applyingTransform(.toLatin, reverse: false) ?? text).folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
            .filter { $0.isLetter || $0.isNumber }
    }

    /// Accents gardés : « schon » n'est pas « schön ». L'arabe s'écrit avec ou sans voyelles et hamza.
    static func key(_ raw: String, _ language: DictationLanguage) -> String {
        let key = raw.lowercased().filter { $0 != "'" && $0 != "’" }
        switch language {
        case .german: return key.replacingOccurrences(of: "ß", with: "ss")
        case .greek: return key.replacingOccurrences(of: "ς", with: "σ")
        case .arabic:
            var scalars = String.UnicodeScalarView()
            for scalar in key.decomposedStringWithCanonicalMapping.unicodeScalars where scalar.properties.generalCategory != .nonspacingMark && scalar != "\u{0640}" {
                scalars.append(scalar == "ى" ? "ي" : scalar == "ة" ? "ه" : scalar)
            }
            return String(scalars)
        default: return key
        }
    }

    private static let pattern = try! NSRegularExpression(
        pattern: #"\p{Nd}+|[\p{Han}\p{Hiragana}\p{Katakana}ー々〆]|(?:(?![\p{Han}\p{Hiragana}\p{Katakana}ー])[\p{L}\p{M}])+(?:['’](?:(?![\p{Han}\p{Hiragana}\p{Katakana}ー])[\p{L}\p{M}])+)*"#)
}

// MARK: - Nombres, jours et mois

/// Nombres en lettres, jours et mois de chaque langue, demandés au système.
enum PlainNumbers {
    /// Écritures en lettres d'un nombre, sans espaces.
    static func spelled(_ digits: String, _ language: DictationLanguage) -> [String] {
        guard let value = Int(digits), digits.count <= 9 else { return [] }
        let own = LanguageWords.of(language).numbers[value] ?? []
        return ([spell(value, language)] + own).map { PlainTokens($0, language).keys.joined() }.filter { !$0.isEmpty }
    }

    /// Jour, mois ou nombre désigné par un mot, déclinaisons comprises (« poniedziałek », « poniedziałku »). « Un » n'en est pas.
    static func member(_ key: String, _ language: DictationLanguage) -> String? {
        guard let names = members[language] else { return nil }
        if let number = names.numbers[key] { return number }
        return names.dates.first { key.hasPrefix($0.stem) }?.member
    }

    private struct Members { var numbers: [String: String] = [:], dates: [(stem: String, member: String)] = [] }

    private static let members: [DictationLanguage: Members] = {
        var all: [DictationLanguage: Members] = [:]
        for language in DictationLanguage.allCases where language != .auto && !language.hasGrammar {
            var members = Members()
            for value in Array(2...100) + [1000] {
                for form in [spell(value, language)] + (LanguageWords.of(language).numbers[value] ?? []) {
                    let keys = PlainTokens(form, language).keys
                    if keys.count == 1, members.numbers[keys[0]] == nil { members.numbers[keys[0]] = "n\(value)" }
                }
            }
            // Un signe seul (« 月 ») ne dit pas quel mois : les chiffres s'en chargent.
            if !language.isUnspaced {
                let formatter = DateFormatter()
                formatter.locale = Locale(identifier: language.rawValue)
                let lists = [("d", formatter.weekdaySymbols), ("d", formatter.standaloneWeekdaySymbols), ("m", formatter.monthSymbols), ("m", formatter.standaloneMonthSymbols)]
                for (kind, names) in lists {
                    for (index, name) in (names ?? []).enumerated() {
                        let keys = PlainTokens(name, language).keys
                        // « Thứ Hai », « 3월 » : plusieurs mots, ou un nombre.
                        guard keys.count == 1, let key = keys.first, key.count >= 3, key.first?.isNumber == false else { continue }
                        members.dates.append((String(key.prefix(max(3, key.count - 3))), "\(kind)\(index)"))
                    }
                }
                members.dates.sort { $0.stem.count > $1.stem.count }
            }
            all[language] = members
        }
        return all
    }()

    private static func spell(_ value: Int, _ language: DictationLanguage) -> String {
        let formatter = NumberFormatter()
        formatter.locale = Locale(identifier: language.rawValue)
        formatter.numberStyle = .spellOut
        return (formatter.string(from: NSNumber(value: value)) ?? "").replacingOccurrences(of: "\u{00AD}", with: "")
    }
}
