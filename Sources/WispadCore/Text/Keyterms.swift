import Foundation

public enum KeytermList {
    public static func sanitize(_ terms: [String], limit: Int = 100, maxCharacters: Int = 50) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for raw in terms {
            var term = cleaned(raw).trimmingCharacters(in: .whitespacesAndNewlines)
            if term.count > maxCharacters {
                term = String(term.prefix(maxCharacters)).trimmingCharacters(in: .whitespacesAndNewlines)
            }
            let key = term.lowercased()
            guard !term.isEmpty, !seen.contains(key) else { continue }
            seen.insert(key)
            result.append(term)
            if result.count >= limit { break }
        }
        return result
    }

    /// Point de code par point de code : un retour à la ligne suivi d'un accent combinant forme un seul caractère, que
    /// la recherche de « \n » laissait passer. Retours à la ligne et caractères de contrôle deviennent des espaces,
    /// les chevrons disparaissent ; les caractères de format (liant des emojis, marques de sens d'écriture) restent.
    static func cleaned(_ raw: String) -> String {
        var scalars = String.UnicodeScalarView()
        for scalar in raw.unicodeScalars where scalar != "<" && scalar != ">" {
            let breaks = scalar.properties.generalCategory == .control || CharacterSet.newlines.contains(scalar)
            scalars.append(breaks ? " " : scalar)
        }
        return String(scalars)
    }
}

public enum ContextTerms {
    /// Proper nouns and technical tokens from nearby text, used as recognition hints.
    /// `language` : en allemand, chaque nom commun a sa majuscule ; elle n'y dit rien.
    public static func hints(from text: String?, language: DictationLanguage = .french) -> [String] {
        guard let text, !text.isEmpty else { return [] }
        let hasCommonCapitals = language.spoken(in: text) == .german
        let tokens = text.components(separatedBy: CharacterSet.alphanumerics.inverted)
        return tokens.filter { token in
            guard (2...40).contains(token.count) else { return false }
            let internalCaps = token.dropFirst().contains { $0.isUppercase }
            let hasDigit = token.contains { $0.isNumber }
            let startsUpper = token.first?.isUppercase == true
            if internalCaps || hasDigit { return true }
            return startsUpper && token.count >= 4 && !hasCommonCapitals
        }
    }
}
