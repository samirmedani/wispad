import Foundation

/// Un texte ramené à ce qui s'en dit, pour comparer une dictée et sa correction mot à mot : « quatorze heures trente » et
/// « 14 h 30 », « t'as » et « tu as », « douze pour cent » et « 12 % » donnent les mêmes jetons. Chaque jeton garde sa
/// place dans le texte : une réparation se fait là où le mot est écrit.
struct SpokenForm {
    struct Token: Equatable {
        var key: String
        /// Nombre ou ordinal ; « un » et « une » restent des articles.
        var isNumber = false
        /// Chiffres tels qu'écrits (« 06 ») : un numéro de téléphone garde ses zéros.
        var digits = ""
        /// Mots écrits (entre espaces) qui portent ce jeton.
        var words: ClosedRange<Int>
        /// Place exacte dans le texte : « 15 » seul dans « 15h30 ».
        var range: NSRange
        /// Une ponctuation le sépare du jeton d'avant : un nombre ne se lit pas par-dessus une virgule.
        var afterBreak = false
        /// Numérateur, pour le « 2 » de « 1/2 » : la transcription écrit ainsi « et demi », « un quart », « trois quarts ».
        var numerator = 0
        /// Chiffres du jeton, article « un » compris : « quatre deux neuf un » → « 4291 ».
        var writtenDigits: String { digits.isEmpty && key == "1" ? "1" : digits }
    }

    struct Word: Equatable {
        var text: String
        var range: NSRange
        /// Ouvre une phrase : début du texte, ou mot qui suit « . », « ! », « ? », « … » ou un retour à la ligne.
        var opensSentence = false
    }

    /// « ne » ou « n' ». La correction en ajoute à bon droit (« je sais pas » → « je ne sais pas ») : comparés à part.
    struct Particle: Equatable {
        var word: Int
        /// Place dans le texte, apostrophe ou espace qui suit comprise.
        var range: NSRange
        /// Jeton qui suit.
        var next: Int
    }

    let words: [Word]
    let tokens: [Token]
    let particles: [Particle]

    /// `english` : « 1,200 » y vaut mille deux cents ; en français, la virgule sépare des décimales. `asSaid` : les jetons suivent
    /// l'ordre de la parole, « $500 » se lit « 500 dollars » ; sinon celui du texte.
    init(_ text: String, english: Bool = false, asSaid: Bool = false) {
        let words = Self.locate(text)
        var reader = Reader(commas: english ? Self.commas(in: text) : [])
        reader.read(Self.pieces(of: words), words: words)
        self.words = words
        let read = Self.readNumbers(reader.tokens, particles: reader.particles, english: english)
        (tokens, particles) = (asSaid ? Self.currenciesLast(read.tokens) : read.tokens, read.particles)
    }

    /// Même parole écrite autrement : « user underscore id » et « user_id », « four oh four » et « 404 », « quatorze » et « XIV ».
    static func same(_ a: String, _ b: String) -> Bool {
        let first = SpokenForm(a).tokens, second = SpokenForm(b).tokens
        func isRoman(_ number: Token, _ word: Token) -> Bool {
            guard number.isNumber, !word.isNumber, let value = MeaningGuard.romanValue(word.key) else { return false }
            return number.digits == "\(value)"
        }
        if first.count == second.count, zip(first, second).allSatisfy({ $0.key == $1.key || isRoman($0, $1) || isRoman($1, $0) }) { return true }
        guard !first.isEmpty, (first + second).allSatisfy({ $0.isNumber || $0.key == "1" }) else { return false }
        return first.map(\.writtenDigits).joined() == second.map(\.writtenDigits).joined()
    }

    /// Le jeton ouvre une phrase du texte.
    func opensSentence(_ index: Int) -> Bool {
        guard index > 0, index < tokens.count else { return true }
        let word = tokens[index].words.lowerBound
        return words[word].opensSentence && tokens[index - 1].words.upperBound < word
    }

    /// « 3/4 », lu depuis l'un de ses deux nombres.
    func fraction(at index: Int) -> (numerator: Int, denominator: Int)? {
        for place in [index, index + 1] where tokens.indices.contains(place) && tokens[place].numerator > 0 {
            return Int(tokens[place].digits).map { (tokens[place].numerator, $0) }
        }
        return nil
    }

    private static func commas(in text: String) -> Set<Int> {
        Set(text.utf16.enumerated().filter { $0.element == 44 }.map(\.offset))
    }

    private static func locate(_ text: String) -> [Word] {
        let source = text as NSString
        var words = FidelityGuard.locatedWords(in: text).map { Word(text: $0.text, range: $0.range) }
        for index in words.indices {
            guard index > 0 else { words[index].opensSentence = true; continue }
            let previous = words[index - 1], end = NSMaxRange(previous.range)
            let between = source.substring(with: NSRange(location: end, length: max(0, words[index].range.location - end)))
            // « « Bonjour. » Il répond » : le point est derrière le guillemet fermant.
            let ending = previous.text.reversed().prefix { !($0.isLetter || $0.isNumber) }
            words[index].opensSentence = between.contains(where: \.isNewline) || ending.contains { ".!?…".contains($0) }
        }
        return words
    }

    // MARK: Morceaux

    private struct Piece {
        enum Kind { case letters, digits, sign }
        var text: String
        var kind: Kind
        var range: NSRange
        var word: Int
        /// Premier morceau de son mot.
        var opensWord = false
        /// Collé au morceau d'avant, sans aucun signe entre eux : « 16Go », « 3e ».
        var glued = false
        var beforeApostrophe = false
        var afterApostrophe = false
        var afterBreak = false
        var numerator = 0
    }

    private static let apostrophes: Set<Character> = ["'", "’", "‘", "´", "ʼ", "`"]
    private static let hyphens: Set<Character> = ["-", "‐", "‑"]
    /// Signes qui se disent : le mot dit et le signe écrit portent la même clé.
    private static let signs: [Character: String] = [
        "%": "pourcent", "€": "euro", "$": "dollar", "£": "sterling", "@": "arobase", "_": "underscore", "°": "degre",
        "&": "et", "²": "carre", "³": "cube",
    ]
    private static let signsOfNumbers: [Character: String] = ["-": "moins", "−": "moins", "+": "plus"]
    private static let fractions: [Character: (String, String)] = ["½": ("1", "2"), "⅓": ("1", "3"), "⅔": ("2", "3"), "¼": ("1", "4"), "¾": ("3", "4")]

    private static func pieces(of words: [Word]) -> [Piece] {
        var pieces: [Piece] = []
        // La ponctuation qui ferme un mot sépare le suivant, un retour à la ligne aussi.
        var broken = false
        for index in words.indices {
            if index > 0, words[index].opensSentence { broken = true }
            let origin = words[index].range.location
            var current = "", kind = Piece.Kind.letters, start = 0, offset = 0
            var glued = false, afterApostrophe = false
            func close() {
                guard !current.isEmpty else { return }
                pieces.append(Piece(text: current, kind: kind, range: NSRange(location: origin + start, length: offset - start),
                                    word: index, opensWord: start == 0, glued: glued, afterApostrophe: afterApostrophe, afterBreak: broken))
                (current, glued, afterApostrophe, broken) = ("", true, false, false)
            }
            let characters = Array(words[index].text)
            for (position, character) in characters.enumerated() {
                let digit = character.isASCII && character.isNumber
                if digit || character.isLetter {
                    let next: Piece.Kind = digit ? .digits : .letters
                    if current.isEmpty || next != kind { close(); kind = next; start = offset }
                    current.append(character)
                } else {
                    close()
                    let range = NSRange(location: origin + offset, length: character.utf16.count)
                    if let fraction = fractions[character] {
                        pieces.append(Piece(text: fraction.0, kind: .digits, range: range, word: index, opensWord: offset == 0, afterBreak: broken))
                        pieces.append(Piece(text: fraction.1, kind: .digits, range: range, word: index, numerator: Int(fraction.0) ?? 0))
                        broken = false
                    } else if let sign = signs[character] {
                        if sign == "degre", glued, let last = pieces.last, ["n", "N"].contains(last.text) {
                            // « n° » se dit « numéro ».
                            pieces[pieces.count - 1].text = "numero"
                            pieces[pieces.count - 1].range.length += range.length
                        } else {
                            pieces.append(Piece(text: sign, kind: .sign, range: range, word: index, opensWord: offset == 0, afterBreak: broken))
                        }
                        broken = false
                    } else if let sign = signsOfNumbers[character], position + 1 < characters.count, characters[position + 1].isNumber,
                              position == 0 || "(«\"[".contains(characters[position - 1]) {
                        // « -6 » se dit « moins six » ; « 10-12 » et « 06-12 » n'ont pas de signe.
                        pieces.append(Piece(text: sign, kind: .sign, range: NSRange(location: origin + offset, length: character.utf16.count),
                                            word: index, opensWord: offset == 0, afterBreak: broken))
                        broken = false
                    } else if apostrophes.contains(character) {
                        if glued { pieces[pieces.count - 1].beforeApostrophe = true }
                        afterApostrophe = glued
                    } else if !hyphens.contains(character) {
                        broken = true
                    }
                    glued = false
                }
                offset += character.utf16.count
            }
            close()
            // « 1/2 », « 3/4 » seuls dans leur mot ; « 3/11 » est une date, « 3/11/2026 » aussi.
            let ratio = words[index].text.filter { $0.isNumber || $0 == "/" || $0.isLetter }
            if ratio.count == 3, let first = ratio.first?.wholeNumberValue, let last = ratio.last?.wholeNumberValue, ratio.dropFirst().first == "/",
               first < last, (2...4).contains(last) { pieces[pieces.count - 1].numerator = first }
        }
        return pieces
    }

    // MARK: Jetons

    private struct Reader {
        /// Places des virgules qui peuvent séparer des milliers.
        let commas: Set<Int>
        var tokens: [Token] = []
        var particles: [Particle] = []
        private var broken = false

        init(commas: Set<Int>) { self.commas = commas }

        mutating func add(_ key: String, _ piece: Piece, number: String? = nil, length: Int? = nil) {
            tokens.append(Token(key: key, isNumber: number != nil, digits: number ?? "", words: piece.word...piece.word,
                                range: NSRange(location: piece.range.location, length: length ?? piece.range.length), afterBreak: broken))
            broken = false
        }

        mutating func read(_ pieces: [Piece], words: [Word]) {
            var index = 0
            while index < pieces.count {
                let piece = pieces[index], next = index + 1 < pieces.count ? pieces[index + 1] : nil
                if piece.afterBreak { broken = true }
                index += 1
                switch piece.kind {
                case .sign:
                    add(piece.text, piece)
                case .digits:
                    let value = SpokenForm.unpadded(piece.text)
                    // « 2e » est un ordinal, « 2E » un nom de terminal.
                    if let next, next.glued, next.text == next.text.lowercased(), SpokenForm.ordinalSuffixes.contains(CorrectionLearner.key(next.text)) {
                        add(value + "e", piece, number: value, length: NSMaxRange(next.range) - piece.range.location)
                        index += 1
                    } else if continuesThousands(piece, pieces, at: index - 1) {
                        var token = tokens.removeLast()
                        token.digits += piece.text
                        token.key = token.digits
                        token.words = token.words.lowerBound...piece.word
                        token.range.length = NSMaxRange(piece.range) - token.range.location
                        tokens.append(token)
                    } else {
                        add(value, piece, number: piece.text)
                        tokens[tokens.count - 1].numerator = piece.numerator
                    }
                case .letters:
                    // « 8 a.m. » : les deux lettres d'une moitié de journée.
                    if let next, piece.opensWord, ["a.m", "p.m"].contains(where: words[piece.word].text.lowercased().hasPrefix) {
                        add(piece.text.lowercased() + "m", piece, length: NSMaxRange(next.range) - piece.range.location)
                        index += 1
                    } else {
                        letters(piece, next: next, in: words[piece.word])
                    }
                }
            }
        }

        /// « 12 500 » : un à trois chiffres sans zéro devant, puis des groupes de trois, séparés par une seule espace ; ou par une
        /// virgule en anglais (« 12,500 »).
        private func continuesThousands(_ piece: Piece, _ pieces: [Piece], at index: Int) -> Bool {
            if commas.contains(piece.range.location - 1), piece.text.count == 3, index > 0, let last = tokens.last, last.isNumber,
               pieces[index - 1].kind == .digits, NSMaxRange(pieces[index - 1].range) == piece.range.location - 1 {
                return !last.digits.hasPrefix("0") && (last.digits.count <= 3 || pieces[index - 1].text.count == 3)
            }
            guard piece.text.count == 3, piece.opensWord, !piece.afterBreak, index > 0,
                  pieces[index - 1].kind == .digits, pieces[index - 1].word == piece.word - 1,
                  let last = tokens.last, last.isNumber, last.words.upperBound == piece.word - 1, !last.digits.hasPrefix("0")
            else { return false }
            return last.words.count > 1 ? pieces[index - 1].text.count == 3 : (1...3).contains(last.digits.count)
        }

        private mutating func letters(_ piece: Piece, next: Piece?, in word: Word) {
            let key = CorrectionLearner.key(piece.text)
            guard !key.isEmpty, !TranscriptEquivalence.fillers.contains(key) else { return }
            // « livres sterling » et « £ » : une seule unité.
            if key == "sterling", !broken, let last = tokens.last, ["livre", "livres"].contains(last.key) {
                tokens[tokens.count - 1].key = key
                tokens[tokens.count - 1].words = last.words.lowerBound...piece.word
                tokens[tokens.count - 1].range.length = NSMaxRange(piece.range) - last.range.location
                return
            }
            if piece.afterApostrophe, let ending = SpokenForm.englishEndings[key], let last = tokens.last {
                // « don't » → « do not » : le « n » appartient à la négation.
                if key == "t" {
                    guard last.key.hasSuffix("n") else { return add(key, piece) }
                    tokens[tokens.count - 1].key = SpokenForm.contractedVerbs[last.key] ?? String(last.key.dropLast())
                }
                return add(ending, piece)
            }
            if key == "ne" || (key == "n" && piece.beforeApostrophe) {
                particles.append(Particle(word: piece.word, range: NSRange(location: piece.range.location, length: piece.range.length + 1),
                                          next: tokens.count))
                return
            }
            if piece.beforeApostrophe {
                if key == "s", let next, CorrectionLearner.key(next.text).hasPrefix("il") { return add("si", piece) }
                if key == "o", next?.text.lowercased() == "clock" { return }
                if let full = SpokenForm.elisions[key] { return add(full, piece) }
            }
            // « a-t-il » : une lettre de liaison ne se compare pas.
            if key == "t", word.text.lowercased().contains("-t-") { return }
            if let several = SpokenForm.expansions[key] {
                for part in several { add(part, piece) }
                return
            }
            // « 3 M€ », « $3M » : des millions, quand « 3 m » est une longueur.
            if let scale = SpokenForm.scaleSymbols[piece.text], tokens.last?.isNumber == true {
                let isAmount = next.map { SpokenForm.currencies.contains($0.text) && $0.range.location == NSMaxRange(piece.range) } == true
                if isAmount || tokens.dropLast().suffix(2).contains(where: { SpokenForm.currencies.contains($0.key) }) { return add(scale, piece) }
            }
            // « m », « g », « h »… ne sont une unité qu'après un nombre.
            if tokens.last?.isNumber == true, let unit = SpokenForm.symbolsAfterNumber[key] { return add(unit, piece) }
            add(SpokenForm.sameWords[key] ?? key, piece)
        }
    }

    /// Nombres dits en lettres, ordinaux compris, lus sans franchir une ponctuation ; « douze pour cent » et « 12 % »,
    /// « cinquante mille » et « 50 k » se valent. Les « ne » gardent leur jeton suivant.
    private static func readNumbers(_ tokens: [Token], particles: [Particle], english: Bool) -> (tokens: [Token], particles: [Particle]) {
        var result: [Token] = [], index = 0
        // Dernier nombre en millions ou en milliards : « cinq cent mille » le complète.
        var scaled = (index: -1, factor: 0)
        // Nouvelle place de chaque jeton : plusieurs mots d'un nombre n'en font qu'un.
        var moved: [Int] = []
        func join(_ count: Int) {
            guard let last = tokens[index..<(index + count)].last else { return }
            result[result.count - 1].words = result[result.count - 1].words.lowerBound...last.words.upperBound
            result[result.count - 1].range.length = NSMaxRange(last.range) - result[result.count - 1].range.location
            moved += Array(repeating: result.count - 1, count: count)
            index += count
        }
        /// Le nombre absorbe les jetons lus après lui : « 2 » et « 5 » de « 2,5 millions ».
        func absorb(into first: Int, value: Int) {
            guard let last = result.last else { return }
            result[first].words = result[first].words.lowerBound...last.words.upperBound
            result[first].range.length = NSMaxRange(last.range) - result[first].range.location
            result.removeSubrange((first + 1)...)
            moved = moved.map { min($0, first) }
            (result[first].key, result[first].digits, result[first].isNumber) = ("\(value)", "\(value)", true)
        }
        /// « 2,5 millions », « deux virgule cinq millions », « un million et demi » : un seul nombre.
        func scale(_ part: Int, by factor: Int) {
            join(1)
            let last = result.count - 1, digits = result[last].writtenDigits
            let isSpoken = last > 1 && ["virgule", "point"].contains(result[last - 1].key) && !result[last].afterBreak && !result[last - 1].afterBreak
            let first = isSpoken ? last - 2 : last - 1
            let isDecimal = isSpoken || first >= 0 && result[last].afterBreak && result[last].range.location == NSMaxRange(result[first].range) + 1
            if isDecimal, digits.count <= 6, let whole = Int(result[first].writtenDigits), whole < 1_000 {
                absorb(into: first, value: whole * factor + digits.reduce(part * factor) { value, _ in value / 10 })
            } else {
                absorb(into: last, value: part * factor)
            }
            if index + 1 < tokens.count, !tokens[index].afterBreak, tokens[index].key == "et", ["demi", "demie"].contains(tokens[index + 1].key),
               let value = Int(result[result.count - 1].digits) {
                join(2)
                absorb(into: result.count - 1, value: value + factor / 2)
            }
        }
        while index < tokens.count {
            if tokens[index].isNumber {
                result.append(tokens[index])
                moved.append(result.count - 1)
                index += 1
            } else if tokens[index].key == "zero" || isSpokenZero(tokens, at: index) {
                // Un numéro dicté garde ses zéros : « zéro six » → « 06 », « zéro zéro » → « 00 ».
                result.append(tokens[index])
                let next = index + 1 < tokens.count && !tokens[index + 1].afterBreak ? tokens[index + 1].key : ""
                let unit = next == "zero" ? 0 : SpokenNumbers.parse([next], from: 0).flatMap { (1...9).contains($0.value) ? $0.value : nil }
                // « zéro huit cent dix » : 0810, pas 08 puis 110.
                var end = index + 1
                while end < tokens.count, end - index < 8, !tokens[end].afterBreak { end += 1 }
                if !english, unit != nil, index + 2 < end, ["cent", "cents"].contains(tokens[index + 2].key),
                   let (value, count) = SpokenNumbers.parse(tokens[(index + 1)..<end].map(\.key), from: 0), value < 1_000 {
                    join(count + 1)
                    result[result.count - 1].key = "\(value)"
                    result[result.count - 1].digits = "0\(value)"
                    result[result.count - 1].isNumber = true
                    continue
                }
                join(unit == nil ? 1 : 2)
                result[result.count - 1].key = "\(unit ?? 0)"
                result[result.count - 1].digits = unit.map { "0\($0)" } ?? "0"
                result[result.count - 1].isNumber = true
            } else {
                var end = index + 1
                while end < tokens.count, end - index < 14, !tokens[end].afterBreak { end += 1 }
                // « fifty cents » : la monnaie, pas « cinquante cents ».
                let run = tokens[index..<end].map { english && ["cent", "cents"].contains($0.key) ? "¢" : ordinals[$0.key] ?? $0.key }
                guard var (value, count) = SpokenNumbers.parse(run, from: 0), count > 0 else {
                    result.append(tokens[index])
                    moved.append(result.count - 1)
                    index += 1
                    continue
                }
                // « à huit heures vingt et une réunion est prévue » : l'article de la suite, pas vingt et un.
                if !english, count > 2, run[count - 2] == "et", opensNoun(run, at: count - 1, after: result.last?.key ?? "", written: tokens[index + count - 1].key) {
                    count -= 2
                    value -= 1
                }
                let ordinal = ordinals[tokens[index + count - 1].key] != nil
                // « une seconde » est une durée.
                if ordinal, count == 1, tokens[index].key.hasPrefix("second"), let last = result.last, last.key.allSatisfy(\.isNumber) {
                    result.append(tokens[index])
                    result[result.count - 1].key = "sec"
                    moved.append(result.count - 1)
                    index += 1
                    continue
                }
                result.append(tokens[index])
                join(count)
                result[result.count - 1].key = ordinal ? "\(value)e" : "\(value)"
                // « un », « une », « one » sont le plus souvent des articles.
                result[result.count - 1].isNumber = ordinal || value != 1 || count > 1
                result[result.count - 1].digits = result[result.count - 1].isNumber ? "\(value)" : ""
            }
            // « un mille cinq cents mètres » : « un » est l'article.
            let isArticle = !english && result[result.count - 1].key == "1" && !result[result.count - 1].isNumber && index < tokens.count && tokens[index].key == "mille"
            if index < tokens.count, !isArticle, !tokens[index].afterBreak, let factor = scales[tokens[index].key], !result[result.count - 1].key.hasSuffix("e"),
               let value = Int(result[result.count - 1].writtenDigits), value > 0, value < 1_000 {
                scale(value, by: factor)
                if factor > 1_000 { scaled = (result.count - 1, factor) }
            }
            // « deux millions cinq cent mille » → 2 500 000.
            if result.count >= 2, scaled.index == result.count - 2, let last = result.last, !last.afterBreak, let high = Int(result[scaled.index].digits),
               let rest = Int(last.digits), !last.key.hasSuffix("e"), (1_000..<scaled.factor).contains(rest) { absorb(into: scaled.index, value: high + rest) }
            guard result[result.count - 1].isNumber || result[result.count - 1].key == "1", index < tokens.count, !tokens[index].afterBreak
            else { continue }
            if ["pour", "per"].contains(tokens[index].key), index + 1 < tokens.count, ["cent", "cents", "100"].contains(tokens[index + 1].key), !isPrice(tokens, from: index + 1) {
                result.append(tokens[index])
                join(2)
                result[result.count - 1].key = "pourcent"
            }
        }
        moved.append(result.count)
        return (result, particles.map { Particle(word: $0.word, range: $0.range, next: moved[min($0.next, moved.count - 1)]) })
    }

    /// « et une » suivi d'un nom au singulier (« vingt et une réunion »), ou « un menu à vingt et un à trente-cinq euros » : un article.
    private static func opensNoun(_ run: [String], at article: Int, after previous: String, written: String) -> Bool {
        guard ["un", "une"].contains(run[article]), ["un", "une"].contains(written), article + 1 < run.count else { return false }
        let next = run[article + 1]
        if next == "a" { return previous == "a" && article + 2 < run.count && SpokenNumbers.parse([run[article + 2]], from: 0) != nil }
        if ["autre", "seul", "seule", "petit", "petite", "grand", "grande", "nouveau", "nouvelle", "dernier", "derniere"].contains(next) { return true }
        guard written == "une", next.count > 3, next.allSatisfy(\.isLetter), !"sxz".contains(next.last ?? " "), !MeaningGuard.light.contains(next),
              !singular.contains(next), !SpokenNumbers.isNumber(next) else { return false }
        return true
    }
    /// Unités et mots déjà ramenés au singulier, qui suivent un nombre.
    private static let singular = Set(sameWords.values).union(currencies).union(["pour", "virgule", "mille", "million", "piece", "chacun", "chacune", "exactement", "environ"])

    /// « deux pour cent euros », « dix pour cent cinquante euros » : un prix, pas un pourcentage.
    private static func isPrice(_ tokens: [Token], from index: Int) -> Bool {
        var end = index
        while end < tokens.count, end - index < 6, end == index || !tokens[end].afterBreak { end += 1 }
        let run = tokens[index..<end].map(\.key)
        let count = SpokenNumbers.parse(run, from: 0)?.next ?? 1
        return count < run.count && ["euro", "dollar", "sterling", "balles", "francs"].contains(run[count])
    }

    /// Un signe de monnaie écrit avant son nombre passe après lui, décimales comprises.
    private static func currenciesLast(_ tokens: [Token]) -> [Token] {
        var tokens = tokens
        for index in tokens.indices.dropLast() where currencies.contains(tokens[index].key) && tokens[index + 1].isNumber
            && NSMaxRange(tokens[index].range) == tokens[index + 1].range.location {
            var last = index + 1
            if last + 1 < tokens.count, tokens[last + 1].isNumber, NSMaxRange(tokens[last].range) + 1 == tokens[last + 1].range.location { last += 1 }
            var sign = tokens.remove(at: index)
            tokens[index].afterBreak = sign.afterBreak
            sign.afterBreak = false
            sign.words = tokens[last - 1].words.upperBound...tokens[last - 1].words.upperBound
            tokens.insert(sign, at: last)
        }
        return tokens
    }

    /// « four oh four » : la lettre O entre deux chiffres anglais.
    private static func isSpokenZero(_ tokens: [Token], at index: Int) -> Bool {
        guard ["oh", "o"].contains(tokens[index].key), index > 0, index + 1 < tokens.count, !tokens[index].afterBreak, !tokens[index + 1].afterBreak
        else { return false }
        return [index - 1, index + 1].allSatisfy { englishDigits.contains(tokens[$0].key) }
    }

    private static let englishDigits: Set<String> = ["one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "oh", "o"]

    static func unpadded(_ digits: String) -> String {
        let trimmed = digits.drop { $0 == "0" }
        return trimmed.isEmpty ? "0" : String(trimmed)
    }

    // MARK: Mots équivalents

    private static let scales = [
        "k": 1_000, "mille": 1_000, "thousand": 1_000, "million": 1_000_000, "millions": 1_000_000,
        "milliard": 1_000_000_000, "milliards": 1_000_000_000, "billion": 1_000_000_000, "billions": 1_000_000_000,
    ]
    static let scaleSymbols = ["M": "million", "Md": "milliard", "Mds": "milliard", "B": "billion", "bn": "billion"]
    private static let currencies: Set<String> = ["euro", "dollar", "sterling"]
    private static let ordinalSuffixes: Set<String> = ["e", "eme", "er", "ere", "re", "nd", "nde", "st", "rd", "th", "ers", "eres", "emes"]
    private static let elisions = [
        "c": "ce", "d": "de", "j": "je", "l": "le", "m": "me", "s": "se", "t": "tu", "qu": "que",
        "jusqu": "jusque", "lorsqu": "lorsque", "puisqu": "puisque", "quoiqu": "quoique",
    ]
    private static let englishEndings = ["t": "not", "s": "is", "m": "am", "re": "are", "ve": "have", "ll": "will", "d": "would"]
    private static let contractedVerbs = ["can": "can", "won": "will", "ain": "is", "shan": "shall"]
    private static let expansions: [String: [String]] = [
        "chuis": ["je", "suis"], "chui": ["je", "suis"], "jsuis": ["je", "suis"], "chais": ["je", "sais"], "jsais": ["je", "sais"],
        "ptet": ["peut", "etre"], "rdv": ["rendez", "vous"], "svp": ["si", "il", "vous", "plait"], "stp": ["si", "il", "te", "plait"],
        "cannot": ["can", "not"], "gonna": ["going", "to"], "wanna": ["want", "to"], "gotta": ["got", "to"],
        "kinda": ["kind", "of"], "sorta": ["sort", "of"], "dunno": ["do", "not", "know"], "gimme": ["give", "me"], "lemme": ["let", "me"],
    ]
    private static let symbolsAfterNumber = ["m": "m", "g": "g", "l": "l", "h": "h", "s": "sec", "j": "jour"]
    private static let sameWords: [String: String] = {
        var words = [
            "heure": "h", "heures": "h", "hour": "h", "hours": "h", "minute": "min", "minutes": "min", "mn": "min",
            "secondes": "sec", "seconds": "sec", "jours": "jour", "kilo": "kg", "kilos": "kg", "degres": "degre", "degree": "degre",
            "degrees": "degre", "celsius": "c", "clock": "h", "carres": "carre", "cubes": "cube", "euros": "euro", "dollars": "dollar",
            "percent": "pourcent", "pourcents": "pourcent", "cela": "ca", "nan": "non", "okay": "ok", "mme": "madame", "dr": "docteur",
            "ptit": "petit", "ptite": "petite", "mil": "mille", "cuz": "because", "cetera": "etc",
            "giga": "go", "gigas": "go", "mega": "mo", "megas": "mo", "tera": "to", "teras": "to", "gb": "go", "mb": "mo", "tb": "to",
        ]
        for unit in MeasureUnit.allCases {
            guard let symbol = unit.writtenSymbols.first.map(CorrectionLearner.key), symbol.count > 1 || "mgl".contains(symbol),
                  !symbol.contains(where: \.isNumber) else { continue }
            for form in unit.spokenForms where form.allSatisfy(\.isLetter) && words[form] == nil { words[form] = symbol }
        }
        return words
    }()

    /// Ordinaux lus par leur nombre : « deuxième » et « 2e », « twenty-fourth » et « 24th ».
    private static let ordinals: [String: String] = {
        var words = [
            "premier": "un", "premiere": "un", "premiers": "un", "premieres": "un", "second": "deux", "seconde": "deux",
            "first": "one", "third": "three", "fifth": "five", "eighth": "eight", "ninth": "nine", "twelfth": "twelve",
            "twentieth": "twenty", "thirtieth": "thirty",
        ]
        let roots = [
            "unieme": "un", "deuxieme": "deux", "troisieme": "trois", "quatrieme": "quatre", "cinquieme": "cinq", "sixieme": "six",
            "septieme": "sept", "huitieme": "huit", "neuvieme": "neuf", "dixieme": "dix", "onzieme": "onze", "douzieme": "douze",
            "treizieme": "treize", "quatorzieme": "quatorze", "quinzieme": "quinze", "seizieme": "seize", "vingtieme": "vingt",
            "trentieme": "trente", "quarantieme": "quarante", "cinquantieme": "cinquante", "soixantieme": "soixante",
            "centieme": "cent", "millieme": "mille",
        ]
        for (word, root) in roots { words[word] = root; words[word + "s"] = root }
        for root in ["four", "six", "seven", "ten", "eleven", "thirteen", "fourteen", "fifteen", "sixteen", "seventeen", "eighteen",
                     "nineteen"] { words[root + "th"] = root }
        return words
    }()
}
