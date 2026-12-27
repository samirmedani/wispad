import Foundation

/// Nom fait de plusieurs mots, collés ou non : « OpenCodex », « Cloudflare Pages ». D'autres noms en partagent souvent un :
/// « OpenCode », « OpenBot », « Cloudflare Images ». Ce mot commun ne dit pas que c'est le même nom : seul le reste compte.
struct CompoundName {
    private struct Part {
        let key: String
        /// « JS », « API » : se dit lettre à lettre, rien à comparer à l'oreille.
        let isAcronym: Bool
    }

    private let parts: [Part]

    /// Nil pour un nom d'un seul mot.
    init?(_ term: String) {
        parts = Self.split(term).compactMap { part in
            let key = CorrectionLearner.key(part)
            return key.isEmpty ? nil : Part(key: key, isAcronym: part.count <= 4 && part.allSatisfy(\.isUppercase))
        }
        guard parts.count > 1 else { return nil }
    }

    /// La voix a écrit un autre nom de la même famille, avec de vrais mots : « Open Code » n'est pas « OpenCodex ». Un mot qui
    /// n'existe pas (« open kodex ») ou qui sonne presque pareil (« Claude Cote ») reste une mauvaise écoute.
    /// `heard` : lettres entendues, sans espace (`CorrectionLearner.key`). `inContext` : un modèle a lu la phrase avant de choisir
    /// ce nom, une ressemblance plus lâche suffit (« Godbase » → « NodeBase »).
    func isAnother(_ heard: String, inContext: Bool, lexicon: WordLexicon = WordLexicon()) -> Bool {
        func isWord(_ text: String) -> Bool { [true, false].contains { lexicon.kind(of: text, english: $0) != .unknown } }
        guard let (left, own) = rest(of: heard) else { return false }
        // « git » seul n'est pas « GitHub » : la suite n'a pas été dite.
        guard !left.isEmpty else { return isWord(heard) }
        let heard = left
        let (short, long) = heard.count < own.count ? (heard, own) : (own, heard)
        // « code » et « codex » : la fin de plus s'entend. « note » et « notes », non.
        if long.hasPrefix(short), !Self.silentEndings.contains(String(long.dropFirst(short.count))) { return isWord(short) }
        let sounds = (PhoneticKey.key([heard]), PhoneticKey.key([own]))
        let isClose = CorrectionLearner.levenshtein(sounds.0, sounds.1) * 3 <= max(sounds.0.count, sounds.1.count)
            || CorrectionLearner.levenshtein(heard, own) * (inContext ? 2 : 4) <= long.count
        return !isClose && isWord(heard)
    }

    /// Ce qui distingue les deux noms, une fois leurs mots communs retirés. Nil s'ils n'en partagent aucun, ou si le reste ne se
    /// compare pas : un sigle, un chiffre, une ou deux lettres.
    private func rest(of heard: String) -> (heard: String, own: String)? {
        var heard = heard[...], parts = parts[...]
        while parts.count > 1, let first = parts.first, first.key.count >= Self.shared, heard.hasPrefix(first.key) {
            heard = heard.dropFirst(first.key.count)
            parts = parts.dropFirst()
        }
        while parts.count > 1, let last = parts.last, last.key.count >= Self.shared, heard.hasSuffix(last.key) {
            heard = heard.dropLast(last.key.count)
            parts = parts.dropLast()
        }
        let own = parts.map(\.key).joined()
        guard parts.count < self.parts.count, !parts.contains(where: \.isAcronym), heard.isEmpty || heard.count >= Self.shared, own.count >= Self.shared,
              heard != own, !(heard + own).contains(where: \.isNumber) else { return nil }
        return (String(heard), own)
    }

    private static let shared = 3
    private static let silentEndings: Set<String> = ["s", "e", "es", "t", "nt", "ent"]

    /// « OpenCodex » → « Open », « Codex » ; « Jean-Pierre Martin » → trois mots ; « ChatGPT » → « Chat », « GPT ».
    private static func split(_ term: String) -> [String] {
        var parts: [String] = [], previous: Character?
        for character in term {
            if !character.isLetter, !character.isNumber {
                previous = nil
            } else {
                if let last = previous, !(character.isUppercase && last.isLowercase) { parts[parts.count - 1].append(character) } else { parts.append(String(character)) }
                previous = character
            }
        }
        return parts
    }
}
