import Foundation

/// Compare un texte lu à voix haute et ce que ce Mac en a écrit. Le texte attendu est connu : aucun modèle n'a à juger.
public struct VoiceReading: Equatable, Sendable {
    public struct Miss: Hashable, Sendable {
        public var meant: String
        public var heard: String
        /// Phrase du texte où le mot se trouve.
        public var sentence: String
        /// Le mot entendu n'existe pas : le remplacer partout est sûr.
        public var isFixable: Bool
    }

    public var misses: [Miss]
    /// Part des mots du texte retrouvés, justes ou presque : trop basse, la personne a lu autre chose.
    public var coverage: Double

    public init(expected: [String], heard: String, dictionary: [String] = []) {
        let said = Self.words(heard)
        var wanted: [(word: Word, sentence: String)] = []
        for sentence in expected { wanted += Self.words(sentence).map { ($0, sentence) } }
        var misses: [Miss] = [], found = 0
        for pair in Self.align(wanted.map(\.word), said) {
            guard !pair.heard.isEmpty, !pair.meant.isEmpty, pair.gap <= Self.farthest else { continue }
            found += pair.meant.count
            var meant = pair.meant.map { wanted[$0].word.text }.joined(separator: " "), heard = pair.heard.map { said[$0].text }.joined(separator: " ")
            // « J'épouche » pour « J'ai push » : sans son « J' », la correction s'appliquerait à d'autres phrases.
            if pair.meant.count > 1, let lead = wanted[pair.meant.lowerBound].word.lead {
                guard said[pair.heard.lowerBound].lead?.lowercased() == lead.lowercased() else { continue }
                (meant, heard) = (lead + "'" + meant, lead + "'" + heard)
            }
            let letters = pair.meant.reduce(0) { $0 + wanted[$1].word.key.count }
            guard pair.gap > 0, letters >= 3 else { continue }
            // La majuscule du début de phrase n'est pas celle du mot.
            let opens = wanted[pair.meant.lowerBound].sentence.hasPrefix(meant)
            if opens { meant = meant.prefix(1).lowercased() + meant.dropFirst() }
            misses.append(Miss(meant: meant, heard: heard, sentence: wanted[pair.meant.lowerBound].sentence,
                               isFixable: VoiceFix.isSafe(heard: heard, meant: meant, dictionary: dictionary)))
        }
        self.misses = misses
        coverage = wanted.isEmpty ? 0 : Double(found) / Double(wanted.count)
    }

    /// Ce qui se répète d'une lecture à l'autre. Un mot raté une seule fois est un accident : le corriger partout n'aiderait pas.
    public static func confirmed(_ first: [Miss], _ second: [Miss]) -> [VoiceFix] {
        var fixes: [VoiceFix] = []
        for miss in second where miss.isFixable {
            let before = first.filter { $0.isFixable && $0.meant == miss.meant }
            guard !before.isEmpty else { continue }
            for heard in [miss.heard] + before.map(\.heard) {
                let fix = VoiceFix(heard: heard.lowercased(), meant: miss.meant)
                if !fixes.contains(fix) { fixes.append(fix) }
            }
        }
        // Le même son pour deux mots : on ne sait pas lequel rétablir.
        return fixes.filter { fix in !fixes.contains { $0.heard == fix.heard && $0.meant != fix.meant } }
    }

    // MARK: Mots

    struct Word: Equatable {
        /// Tel qu'écrit, sans la ponctuation autour.
        var text: String
        /// Lettres et chiffres seulement, sans casse ni accent.
        var key: String
        /// Élision collée devant lui : le « J » de « J'ai ».
        var lead: String?
    }

    /// Un trait d'union ou une élision sépare deux mots ; « Next.js » n'en fait qu'un.
    static func words(_ text: String) -> [Word] {
        text.split { $0.isWhitespace || "-‑–—/".contains($0) }.flatMap { piece -> [Word] in
            var piece = piece[...], words: [Word] = [], lead: String?
            if let cut = piece.firstIndex(where: { "'’".contains($0) }), piece.distance(from: piece.startIndex, to: cut) <= 4 {
                words.append(word(piece[..<cut]))
                lead = words[0].text
                piece = piece[piece.index(after: cut)...]
            }
            var last = word(piece)
            last.lead = lead
            return (words + [last]).filter { !$0.key.isEmpty }
        }
    }

    private static func word(_ piece: Substring) -> Word {
        let text = piece.trimmingCharacters(in: .alphanumerics.inverted)
        return Word(text: text, key: CorrectionLearner.key(text))
    }

    // MARK: Alignement

    private struct Pair {
        var meant: Range<Int>
        var heard: Range<Int>
        /// 0 : le même mot ; 1 : rien de commun.
        var gap: Double
    }

    /// Au-delà, ce n'est plus le même mot mal entendu, mais un autre.
    private static let farthest = 0.5

    /// Chemin le moins coûteux entre les deux textes. Un mot peut s'entendre en deux ou trois (« Vercel » → « ver sel »), et deux
    /// mots en un seul.
    private static func align(_ meant: [Word], _ heard: [Word]) -> [Pair] {
        struct Step { var cost = Double.infinity, pair: Pair? }
        let sounds = (meant.map { PhoneticKey.key([$0.text]) }, heard.map { PhoneticKey.key([$0.text]) })
        let shapes = [(1, 1), (1, 2), (1, 3), (2, 1), (1, 0), (0, 1)]
        var best = Array(repeating: Array(repeating: Step(), count: heard.count + 1), count: meant.count + 1)
        best[0][0].cost = 0
        for i in 0...meant.count {
            for j in 0...heard.count where best[i][j].cost < .infinity {
                for (m, h) in shapes where i + m <= meant.count && j + h <= heard.count {
                    let pair: Pair, cost: Double
                    if m == 0 || h == 0 {
                        pair = Pair(meant: i..<i + m, heard: j..<j + h, gap: 1)
                        cost = 0.7
                    } else {
                        // Le mot est là, suivi d'un autre : rien n'est à réunir.
                        if m > 1, meant[i..<i + m].contains(where: { $0.key == heard[j].key }) { continue }
                        if h > 1, heard[j..<j + h].contains(where: { $0.key == meant[i].key }) { continue }
                        let keys = (meant[i..<i + m].map(\.key).joined(), heard[j..<j + h].map(\.key).joined())
                        let gap = keys.0 == keys.1 ? 0 : max(0.01, (distance(keys.0, keys.1) + distance(sounds.0[i..<i + m].joined(), sounds.1[j..<j + h].joined())) / 2)
                        pair = Pair(meant: i..<i + m, heard: j..<j + h, gap: gap)
                        cost = gap == 0 ? 0 : 0.15 + 1.4 * gap + 0.1 * Double(m + h - 2)
                    }
                    if best[i][j].cost + cost < best[i + m][j + h].cost { best[i + m][j + h] = Step(cost: best[i][j].cost + cost, pair: pair) }
                }
            }
        }
        var pairs: [Pair] = [], i = meant.count, j = heard.count
        while let pair = best[i][j].pair {
            pairs.append(pair)
            (i, j) = (pair.meant.lowerBound, pair.heard.lowerBound)
        }
        return pairs.reversed()
    }

    private static func distance(_ a: String, _ b: String) -> Double {
        let longest = max(a.count, b.count)
        return longest == 0 ? 0 : Double(CorrectionLearner.levenshtein(a, b)) / Double(longest)
    }
}
