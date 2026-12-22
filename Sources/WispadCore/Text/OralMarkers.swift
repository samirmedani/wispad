import Foundation

/// Ce que l'oral ajoute sans rien dire (« du coup », « tu vois », « comment dire ») et qu'un texte écrit laisse tomber. Beaucoup
/// de ces mots en sont aussi de vrais (« un bon début », « tu vois le pont », « I like it ») : leur entourage tranche.
enum OralMarkers {
    /// Places des marqueurs dans `range`. `breakBefore` : une ponctuation précède le mot, ou il ouvre le texte.
    static func indices(in keys: [String], range: Range<Int>, breakBefore: (Int) -> Bool) -> Set<Int> {
        var found = Set<Int>()
        func opens(_ index: Int) -> Bool {
            index == 0 || breakBefore(index) || found.contains(index - 1) || joints.contains(keys[index - 1])
        }
        func closes(_ end: Int) -> Bool { end >= keys.count || breakBefore(end) }
        func isMarker(_ kind: Kind, _ start: Int, _ end: Int) -> Bool {
            let previous = start > 0 && !breakBefore(start) ? keys[start - 1] : "", next = closes(end) ? "" : keys[end]
            switch kind {
            case .always: return true
            // « Bon, on y va », « et bon la suite » ; « Bon courage » et « un bon début » se gardent.
            case .opening(let after): return opens(start) && !after.contains(next)
            // « Tu vois, ça marche », « attends je regarde », « we should you know wait » ; « si tu vois Paul » et « attends-moi » se gardent.
            case .hanging:
                return !governors.contains(previous)
                    && (next.isEmpty || isSubject(end) || joints.contains(next) || unfinished.contains(previous))
            case .filling(let before, let after): return !before.contains(previous) && !after.contains(next)
            }
        }
        func isSubject(_ index: Int) -> Bool {
            guard index < keys.count else { return false }
            if ["ce", "c"].contains(keys[index]) { return index + 1 < keys.count && ["est", "etait", "sera"].contains(keys[index + 1]) }
            return FidelityGuard.subjectPronouns.contains(keys[index]) && keys[index] != "nous" || contracted.contains(keys[index])
        }
        for marker in phrases where marker.words.count <= range.count {
            for start in range.lowerBound...(range.upperBound - marker.words.count) {
                let end = start + marker.words.count
                guard keys[start..<end].elementsEqual(marker.words), isMarker(marker.kind, start, end) else { continue }
                found.formUnion(start..<end)
            }
        }
        return found
    }

    enum Kind {
        case always
        /// En tête d'une proposition, sauf devant certains mots.
        case opening(notBefore: Set<String>)
        /// Sans complément.
        case hanging
        /// Partout, sauf après ou avant certains mots.
        case filling(notAfter: Set<String>, notBefore: Set<String>)
    }

    /// Les plus longs d'abord.
    static let phrases: [(words: [String], kind: Kind)] = {
        func list(_ kind: Kind, _ texts: [String]) -> [(words: [String], kind: Kind)] {
            texts.map { ($0.split(separator: " ").map(String.init), kind) }
        }
        func set(_ text: String) -> Set<String> { Set(text.split(separator: " ").map(String.init)) }
        return (list(.always, [
            "en gros", "en fait", "du coup", "donc", "alors", "hein", "frerot", "et cetera", "et etc", "ah", "oh", "eh", "ha", "bam", "nanana",
            "nanani", "blabla", "bla", "enfin bref", "eh bien", "non mais", "je sais pas moi", "tu vois ce que je veux dire", "basically", "anyway",
            "actually", "okay so", "let us see",
        ]) + list(.opening(notBefore: []), ["bref", "ok", "ouais", "yeah"])
            + list(.opening(notBefore: set("courage appetit anniversaire weekend week voyage retour travail vent debarras retablissement sejour")), ["bon"])
            + list(.opening(notBefore: set("le la les l un une des ce mon ma mes ton ta tes son sa ses notre nos votre vos leur leurs qui pourquoi comment")),
                   ["voila"])
            + list(.opening(notBefore: set("done known played said made deserved")), ["well"])
            + list(.opening(notBefore: set("far much many long sorry glad happy good")), ["so"])
            + list(.opening(notBefore: set("now here there away side click after before")), ["right"])
            + list(.hanging, [
                "tu vois", "tu sais", "vous voyez", "vous savez", "je veux dire", "comment dire", "comment on dit", "on va dire", "disons", "et tout",
                "et tout ca", "attends", "attendez", "ecoute", "ecoutez", "tiens", "tenez", "allez", "you know", "you see", "i mean", "wait", "look", "listen",
            ])
            + list(.filling(notAfter: set("est pas sais de a sur en pour avec par dans ou"), notBefore: ["que"]), ["quoi"])
            + list(.filling(notAfter: set("un le les ce du de des quel mon ton son meme aucun autre chaque au"), notBefore: ["de", "d", "du"]), ["genre"])
            + list(.filling(notAfter: set("i you we they would d do not to look looks looked feel feels felt sound sounds something anything nothing "
                                          + "just people much more really also"),
                            notBefore: set("a an the this that these those my your his her our their it me him us them to")), ["like"])
            + list(.filling(notAfter: set("a an the what this that some any which every each other same all one these those no"), notBefore: []),
                   ["kind of", "sort of"]))
            .sorted { $0.words.count > $1.words.count }
    }()

    static let words: Set<String> = Set(phrases.flatMap(\.words))
    static func isPhrase(_ keys: [String]) -> Bool { phrases.contains { $0.words == keys } }

    /// Mots après lesquels une proposition commence.
    private static let joints = FidelityGuard.coordinators.union(["donc", "alors", "puis", "because", "then", "so"]).union(TranscriptEquivalence.fillers)
    /// Mots dont le marqueur serait le verbe ou le complément : « si tu vois », « je t'attends », « what I mean ».
    private static let governors: Set<String> = FidelityGuard.subjectPronouns.union([
        "si", "que", "qu", "quand", "comme", "ce", "ne", "n", "de", "a", "pas", "te", "me", "se", "t", "m", "s", "ou", "comment", "pourquoi", "qui", "sais",
        "do", "did", "if", "what", "as", "to", "not", "when", "how", "that", "please", "dont", "cant", "will", "can",
    ])
    /// Mots qui attendent leur suite : ce qui les coupe est une parenthèse.
    private static let unfinished: Set<String> = [
        "should", "could", "would", "must", "might", "have", "has", "is", "are", "was", "were", "be", "been", "the", "a", "an", "very", "really",
        "est", "sont", "etait", "ont", "va", "vais", "peut", "peux", "doit", "dois", "faut", "tres", "vraiment", "un", "une", "le", "la", "les", "des",
    ]
    /// Sujet et verbe d'un seul tenant, selon les clés de `CorrectionLearner`.
    private static let contracted: Set<String> = ["jai", "cest", "cetait", "ya", "tas", "tes", "jsuis", "jsais", "jvais", "im", "its", "thats", "theres", "lets"]
}
