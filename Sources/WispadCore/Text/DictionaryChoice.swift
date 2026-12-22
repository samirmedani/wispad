import Foundation

/// Mots du dictionnaire envoyés à un service, quand il en compte plus que la limite : d'abord ceux que le texte appelle, puis
/// les plus dictés et les plus récents. L'ordre alphabétique décidait seul jusqu'au 22 décembre 2026, et la fin de l'alphabet
/// ne partait jamais : « Three.js » absent, la relecture choisissait « Firecrawl ».
public enum DictionaryChoice {
    /// Au plus par envoi, à l'écoute comme à la relecture.
    public static let limit = 100

    /// Les mots retenus, dans leur ordre d'origine : le début du message reste le même d'une dictée à l'autre, et le
    /// fournisseur le garde en cache. `scores` : `scores(for:usage:)`, par mot ; `texts` : dictée, texte voisin, dictées récentes.
    public static func pick(_ terms: [String], limit: Int = limit, scores: [String: Double] = [:], near texts: [String] = []) -> [String] {
        let terms = KeytermList.sanitize(terms, limit: .max)
        guard terms.count > limit else { return terms }
        let echoes = Echoes(texts)
        let ranked = terms.indices.map { index in (index: index, score: scores[terms[index], default: 0] + echoes.closeness(of: terms[index]) * called) }
            .sorted { ($1.score, $0.index) < ($0.score, $1.index) }
        return ranked.prefix(limit).map(\.index).sorted().map { terms[$0] }
    }

    /// Un mot dit ou presque passe devant tout mot seulement fréquent.
    private static let called = 100.0

    /// Dictées où le mot apparaît, et fraîcheur de son ajout : un mot ajouté hier vaut un mot dicté sept fois, un mot ajouté il
    /// y a trois mois ne compte plus que par son usage.
    public static func scores(for entries: [DictionaryEntry], usage: [String: Int], now: Date = Date()) -> [String: Double] {
        Dictionary(entries.map { entry in
            let age = max(0, now.timeIntervalSince(entry.createdAt)) / 86_400
            return (entry.term, log2(1 + Double(usage[entry.id] ?? 0)) + 3 * pow(0.5, age / 30))
        }, uniquingKeysWith: max)
    }

    /// Mots d'un texte, comparés par paires de lettres : « free js » ressemble à « Three.js ». Un index évite de comparer chaque
    /// mot du dictionnaire à chaque mot du texte.
    private struct Echoes {
        private var words: [Int] = []
        private var index: [Substring: [Int]] = [:]

        init(_ texts: [String]) {
            var seen = Set<String>()
            for text in texts {
                let keys = CorrectionLearner.words(in: text).map(CorrectionLearner.key).filter { !$0.isEmpty }
                for start in keys.indices {
                    for end in start..<min(start + 3, keys.count) {
                        let key = keys[start...end].joined()
                        guard (3...40).contains(key.count), seen.insert(key).inserted else { continue }
                        let pairs = Self.pairs(key)
                        for pair in pairs { index[pair, default: []].append(words.count) }
                        words.append(pairs.count)
                    }
                }
            }
        }

        /// 1 pour le mot même, 0 sous une moitié de paires communes.
        func closeness(of term: String) -> Double {
            let pairs = Self.pairs(CorrectionLearner.key(term))
            guard pairs.count >= 2 else { return 0 }
            var shared: [Int: Int] = [:]
            for pair in pairs { for word in index[pair] ?? [] { shared[word, default: 0] += 1 } }
            let best = shared.map { 2 * Double($0.value) / Double(pairs.count + words[$0.key]) }.max() ?? 0
            return best >= 0.5 ? best : 0
        }

        private static func pairs(_ key: String) -> Set<Substring> {
            Set(zip(key.indices, key.indices.dropFirst()).map { key[$0...$1] })
        }
    }
}
