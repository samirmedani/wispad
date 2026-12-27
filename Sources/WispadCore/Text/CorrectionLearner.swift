import Foundation

/// Apprend les mots que l'utilisateur corrige juste après une dictée :
/// « Sidance » remplacé par « Seedance » → « Seedance » rejoint le dictionnaire.
/// Seules les retouches d'un mot mal entendu sont retenues, pas les reformulations.
public enum CorrectionLearner {
    public static let maxTermsPerDictation = 3

    /// Une retouche repérée : ce que Wispad avait écrit, et ce que l'utilisateur a mis à la place.
    public struct Candidate: Equatable, Sendable {
        public var heard: String
        public var corrected: String

        public init(heard: String, corrected: String) {
            self.heard = heard
            self.corrected = corrected
        }
    }

    /// Retouches plausibles d'un mot mal entendu. Elles passent ensuite par `TermJudge`
    /// avant d'entrer au dictionnaire : ce filtre local seul laisse passer des mots sans intérêt.
    /// - Parameters:
    ///   - inserted: texte collé par Wispad.
    ///   - before: valeur du champ juste après le collage.
    ///   - after: valeur du champ une fois l'utilisateur passé à autre chose.
    ///   - known: termes déjà dans le dictionnaire.
    public static func candidates(inserted: String, before: String, after: String, known: [String]) -> [Candidate] {
        guard before != after, let span = insertedSpan(of: inserted, in: before) else { return [] }
        let old = words(in: before)
        let new = words(in: after)
        // Champ long : diff limité à une fenêtre autour de la dictée.
        let small = old.count * new.count <= 250_000
        let oldWindow = small ? 0..<old.count : window(old, around: span, margin: 40)
        let newWindow = small ? 0..<new.count : alignedWindow(new, old: old, oldWindow: oldWindow)
        let knownKeys = Set(known.map(key))
        var learned: [Candidate] = []
        for hunk in replacements(Array(old[oldWindow]), Array(new[newWindow])) {
            let oldRange = (hunk.oldStart + oldWindow.lowerBound)..<(hunk.oldEnd + oldWindow.lowerBound)
            guard oldRange.overlaps(span) else { continue }
            let (heard, corrected) = core(hunk.oldWords.map(strip), hunk.newWords.map(strip))
            let written = withoutAdditions(corrected, heard: heard)
            guard let term = candidate(old: heard, new: written) else { continue }
            let termKey = key(term)
            guard !knownKeys.contains(termKey), !learned.contains(where: { key($0.corrected) == termKey }) else { continue }
            learned.append(Candidate(heard: heard.joined(separator: " "), corrected: term))
            if learned.count == maxTermsPerDictation { break }
        }
        return learned
    }

    /// Le nom corrigé, sans les petits mots repris avec lui : « a versel » → « à Vercel » apprend « Vercel », et « l'openai » →
    /// « l'OpenAI » apprend « OpenAI ».
    private static func core(_ heard: [String], _ written: [String]) -> (heard: [String], written: [String]) {
        var heard = heard, written = written
        func isSameWord(_ a: String?, _ b: String?) -> Bool {
            guard heard.count > 1, written.count > 1, let a, let b else { return false }
            return key(a) == key(b) && !b.contains(where: \.isUppercase)
        }
        while isSameWord(heard.first, written.first) { heard.removeFirst(); written.removeFirst() }
        while isSameWord(heard.last, written.last) { heard.removeLast(); written.removeLast() }
        let name = written.first.map(DictionaryInsights.droppingElision) ?? ""
        if name.count < written.first?.count ?? 0, !name.isEmpty {
            written[0] = String(name)
            if let first = heard.first { heard[0] = String(DictionaryInsights.droppingElision(first)) }
        }
        return (heard, written)
    }

    /// Ce qui corrige vraiment les mots entendus. Un mot ajouté à côté n'est pas une correction : « problème » → « problème mdr »
    /// n'apprend rien, « openai » → « OpenAI mdr » apprend « OpenAI ».
    static func withoutAdditions(_ written: [String], heard: [String]) -> [String] {
        var written = written
        while written.count > 1, let last = written.last, isChatNoise(last) { written.removeLast() }
        while written.count > 1, let first = written.first, isChatNoise(first) { written.removeFirst() }
        let wanted = heard.map(key)
        guard written.count > heard.count, !wanted.isEmpty else { return written }
        for start in 0...(written.count - heard.count) where written[start..<(start + heard.count)].map(key) == wanted {
            return Array(written[start..<(start + heard.count)])
        }
        return written
    }

    /// Ce que ce mot du dictionnaire a de plus que ce qui avait été entendu n'est qu'un ajout (« avant » → « avant mdr »).
    public static func isAddition(_ term: String, to heard: String) -> Bool {
        let written = words(in: term).map(strip).filter { !$0.isEmpty }, said = words(in: heard).map(strip).filter { !$0.isEmpty }
        return !said.isEmpty && written.count > said.count && withoutAdditions(written, heard: said).map(key) == said.map(key)
    }

    /// Rires et abréviations de message, allongés ou non : « mdrrr », « xDDD », « ptdr », « loool », « hahaha ».
    static func isChatNoise(_ word: String) -> Bool {
        let word = key(word)
        return chatNoise.contains(word) || word.range(of: #"^(?:p?t?m+d+r+|p+t+d+r+|x+d+|l+o+l+|(?:h+[aeiou]+){2,}h*|(?:a+h+){2,}a*)$"#, options: .regularExpression) != nil
    }

    private static let chatNoise: Set<String> = [
        "ptn", "wtf", "ntm", "tg", "fdp", "svp", "stp", "jpp", "osef", "wesh", "wsh", "frr", "frero", "frerot", "slt", "cc", "bjr", "pcq",
        "pck", "psk", "tkt", "omg", "lmao", "btw", "idk", "imo", "asap", "ok", "okay",
    ]

    /// Retouche acceptée : 1 à 3 mots remplacés par 1 à 2 mots qui sonnent pareil.
    static func candidate(old: [String], new: [String]) -> String? {
        guard (1...3).contains(old.count), (1...2).contains(new.count) else { return nil }
        let oldText = old.map(strip).joined(separator: " ")
        let newText = new.map(strip).joined(separator: " ")
        guard newText.count >= 3, newText != oldText,
              newText.contains(where: \.isLetter),
              !newText.allSatisfy({ $0.isNumber || $0 == " " }) else { return nil }
        // Changer un chiffre (« DDR3 » → « DDR4 4G », « i7 » → « i9 ») modifie le contenu :
        // ce n'est jamais un mot mal entendu, et l'apprendre fausserait les dictées suivantes.
        guard oldText.filter(\.isNumber) == newText.filter(\.isNumber) else { return nil }
        let oldKey = key(oldText)
        let newKey = key(newText)
        if oldKey == newKey {
            // Seule la casse ou les accents changent : utile pour un nom propre (« openai » → « OpenAI »).
            return hasDistinctiveShape(newText) ? newText : nil
        }
        // Simple accord (« maison » → « maisons ») : une faute de grammaire, pas un mot mal entendu.
        // Une forme distinctive peut être un nom propre mal entendu (« terraforme » → « Terraform »).
        // Elle doit parvenir au juge ; celui-ci écarte les mots courants simplement capitalisés.
        if isInflection(oldKey, newKey), !hasDistinctiveShape(newText) { return nil }
        let similarity = 1 - Double(levenshtein(oldKey, newKey)) / Double(max(oldKey.count, newKey.count))
        guard similarity >= 0.45 else { return nil }
        // Un mot courant en minuscules vaut rarement d'être appris ; un terme marqué, oui.
        guard hasDistinctiveShape(newText) || newKey.count >= 6 else { return nil }
        return newText
    }

    // MARK: - Mots et diff

    /// Paires de mots comparées au plus : 2 000 mots contre 2 000. Au-delà, aucun écart n'est rendu.
    private static let comparedPairs = 4_000_000

    struct Hunk: Equatable {
        var oldStart: Int
        var oldEnd: Int
        var oldWords: [String]
        var newWords: [String]
        /// Position de `newWords` dans le nouveau texte.
        var newStart = 0
    }

    static func words(in text: String) -> [String] {
        text.split(whereSeparator: { $0.isWhitespace }).map(String.init)
    }

    /// Blocs « supprimé puis ajouté » d'un diff mot à mot (plus longue sous-suite commune).
    /// `oneSided` garde aussi les mots seulement ajoutés ou seulement retirés.
    static func replacements(_ old: [String], _ new: [String], oneSided: Bool = false) -> [Hunk] {
        let n = old.count, m = new.count
        guard n > 0, m > 0 else { return [] }
        // Le début commun est déjà aligné : seule la suite se compare.
        let prefix = zip(old, new).prefix { $0 == $1 }.count
        guard (n - prefix) * (m - prefix) <= comparedPairs else { return [] }
        // Un numéro par mot : comparer deux chaînes par case coûtait 100 ms pour 400 mots.
        var numbers: [String: Int32] = [:]
        func number(_ word: String) -> Int32 {
            if let known = numbers[word] { return known }
            let next = Int32(numbers.count)
            numbers[word] = next
            return next
        }
        let oldNumbers = old.map(number), newNumbers = new.map(number)
        let strideWidth = m - prefix + 1
        var table = [Int32](repeating: 0, count: (n - prefix + 1) * strideWidth)
        for i in stride(from: n - prefix - 1, through: 0, by: -1) {
            let row = i * strideWidth
            let nextRow = row + strideWidth
            let oldWord = oldNumbers[prefix + i]
            for j in stride(from: m - prefix - 1, through: 0, by: -1) {
                table[row + j] = oldWord == newNumbers[prefix + j]
                    ? table[nextRow + j + 1] + 1
                    : max(table[nextRow + j], table[row + j + 1])
            }
        }
        /// Mots communs à partir de ces deux positions, au-delà du début commun.
        func common(_ i: Int, _ j: Int) -> Int32 { table[(i - prefix) * strideWidth + j - prefix] }
        var hunks: [Hunk] = []
        var i = 0, j = 0
        var current: Hunk?
        func flush() {
            if let hunk = current, oneSided || (!hunk.oldWords.isEmpty && !hunk.newWords.isEmpty) { hunks.append(hunk) }
            current = nil
        }
        while i < n || j < m {
            if i < n, j < m, oldNumbers[i] == newNumbers[j] {
                flush()
                i += 1; j += 1
            } else if j < m, i == n || common(i, j + 1) >= common(i + 1, j) {
                if current == nil { current = Hunk(oldStart: i, oldEnd: i, oldWords: [], newWords: [], newStart: j) }
                current?.newWords.append(new[j])
                j += 1
            } else {
                if current == nil { current = Hunk(oldStart: i, oldEnd: i, oldWords: [], newWords: [], newStart: j) }
                current?.oldWords.append(old[i])
                current?.oldEnd = i + 1
                i += 1
            }
        }
        flush()
        return hunks
    }

    /// Mots du champ (après collage) qui viennent de la dictée.
    public static func insertedSpan(of inserted: String, in value: String) -> Range<Int>? {
        insertedSpan(of: words(in: inserted), in: words(in: value))
    }

    /// Même recherche sur des mots déjà découpés. Chaque position est comparée sur place, sans copier les mots :
    /// la surveillance la refait quatre fois par seconde sur tout le champ.
    static func insertedSpan(of target: [String], in all: [String]) -> Range<Int>? {
        guard !target.isEmpty, all.count >= target.count else { return nil }
        let lastStart = all.count - target.count
        for start in stride(from: lastStart, through: 0, by: -1) where all[start..<(start + target.count)].elementsEqual(target) {
            return start..<(start + target.count)
        }
        return nil
    }

    private static func window(_ words: [String], around span: Range<Int>, margin: Int) -> Range<Int> {
        max(0, span.lowerBound - margin)..<min(words.count, span.upperBound + margin)
    }

    /// Même fenêtre dans le nouveau texte, recalée sur le préfixe inchangé.
    private static func alignedWindow(_ new: [String], old: [String], oldWindow: Range<Int>) -> Range<Int> {
        var prefix = 0
        while prefix < min(old.count, new.count), old[prefix] == new[prefix] { prefix += 1 }
        let start = min(oldWindow.lowerBound, prefix, new.count)
        let growth = new.count - old.count
        let end = min(new.count, max(start, oldWindow.upperBound + max(0, growth) + 10))
        return start..<end
    }

    // MARK: - Ressemblance

    static func strip(_ word: String) -> String {
        word.trimmingCharacters(in: punctuationAndSymbols)
    }

    /// Calculé une fois, pas pour chaque mot.
    private static let punctuationAndSymbols = CharacterSet.punctuationCharacters.union(.symbols)

    static func key(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "fr_FR"))
            .filter { $0.isLetter || $0.isNumber }
    }

    private static func hasDistinctiveShape(_ text: String) -> Bool {
        let letters = text.filter(\.isLetter)
        guard let first = letters.first else { return false }
        let innerCapital = letters.dropFirst().contains(where: \.isUppercase)
        let digit = text.contains(where: \.isNumber)
        return first.isUppercase || innerCapital || digit
    }

    static func isInflection(_ old: String, _ new: String) -> Bool {
        let (short, long) = old.count <= new.count ? (old, new) : (new, old)
        guard long.hasPrefix(short) else { return false }
        return ["s", "x", "e", "es", "ent", "er", "ez"].contains(String(long.dropFirst(short.count)))
    }

    static func levenshtein(_ a: String, _ b: String) -> Int {
        let a = Array(a), b = Array(b)
        guard !a.isEmpty else { return b.count }
        guard !b.isEmpty else { return a.count }
        var previous = Array(0...b.count)
        for i in 1...a.count {
            var current = [i] + Array(repeating: 0, count: b.count)
            for j in 1...b.count {
                current[j] = min(previous[j] + 1, current[j - 1] + 1, previous[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1))
            }
            previous = current
        }
        return previous[b.count]
    }
}
