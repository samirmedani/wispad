import Foundation

/// Mots familiers du français parlé, mal entendus d'une seule voyelle : « géga » → « giga ». Sans relecture, personne d'autre
/// ne les rattrape, et ils sont trop courts pour la comparaison à l'oreille de `PersonalTerms`.
/// Un mot ne change que s'il n'existe ni en français ni en anglais, s'écrit en minuscules et ne ressemble qu'à un seul d'entre eux.
enum FamiliarWords {
    /// « méga » n’y est pas : « maga » ou « mégo » (mégot) sont d’autres mots.
    static let words = ["giga", "ultra", "hyper", "archi", "chelou", "relou", "dinguerie", "flemme", "vénère", "seum", "kiffer", "kiffé"]

    static func apply(_ text: String, dictionary: [String]) -> String {
        // Sans les mots de macOS, `WordLexicon` répond « courant » : rien ne change.
        let kept = Set(dictionary.flatMap { $0.split { !$0.isLetter } }.map { fold(String($0)) })
        let lexicon = WordLexicon(), output = NSMutableString(string: text)
        for match in pattern.matches(in: text, range: NSRange(text.startIndex..., in: text)).reversed() {
            let word = (text as NSString).substring(with: match.range), folded = fold(word)
            guard !kept.contains(folded) else { continue }
            let near = targets.filter { isOneVowelAway(folded, $0.folded) }
            guard near.count == 1, lexicon.kind(of: word, english: false) == .unknown, lexicon.kind(of: word, english: true) == .unknown else { continue }
            output.replaceCharacters(in: match.range, with: near[0].word)
        }
        return output as String
    }

    /// Même longueur, mêmes consonnes, une seule voyelle différente. Un simple accent en trop n'est pas une autre écoute.
    private static func isOneVowelAway(_ a: String, _ b: String) -> Bool {
        guard a.count == b.count else { return false }
        let gaps = zip(a, b).filter { $0 != $1 }
        return gaps.count == 1 && vowels.contains(gaps[0].0) && vowels.contains(gaps[0].1)
    }

    private static func fold(_ word: String) -> String { word.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil) }

    private static let vowels = Set("aeiouy")
    private static let targets = words.map { (word: $0, folded: fold($0)) }
    /// Mot en minuscules, hors d'une adresse, d'un chemin ou d'un nom de fichier.
    private static let pattern = try! NSRegularExpression(pattern: #"(?<![\p{L}\p{M}\p{N}@/\\_#~$=&`.'’-])\p{Ll}{4,9}(?![\p{L}\p{M}\p{N}@/\\_=&`'’-]|[.:][\p{L}\p{N}])"#)
}
