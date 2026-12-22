import Foundation

/// Le modèle voit le texte placé avant le curseur, et recopie parfois ses derniers mots en tête de sa réponse. Le garde-fou ne les
/// retirerait qu'en partie : il en croit certains dits (« on », « c'est »).
enum CopiedContext {
    /// En dessous, une suite ordinaire (« Et puis… »).
    private static let shortest = 3

    /// Réponse sans ces mots, sauf quand la dictée commence aussi par eux.
    static func removed(from answer: String, before: String?, transcript: String) -> String {
        guard let before, !before.isEmpty else { return answer }
        let written = words(answer), around = words(String(before.suffix(1_500))).map(\.key)
        guard written.count > shortest, around.count >= shortest else { return answer }
        // Les mots se comparent collés : « use effect » recopié « useEffect ».
        let tail = around.joined()
        var starts: Set<Int> = [], length = 0
        for key in around.reversed() { length += key.count; starts.insert(length) }
        for count in stride(from: written.count - 1, through: shortest, by: -1) {
            let copy = written.prefix(count).map(\.key), joined = copy.joined()
            guard starts.contains(joined.count), tail.hasSuffix(joined) else { continue }
            let said = words(transcript).map(\.key).filter { !TranscriptEquivalence.fillers.contains($0) }.prefix(count + 2)
            guard FidelityGuard.commonSubsequence(copy, Array(said)) * 2 <= count else { return answer }
            let rest = (answer as NSString).substring(from: written[count - 1].end)
            return String(rest.drop { MeaningGuard.closingMarks.contains($0) || $0 != CorrectionPassage.paragraph && $0.isWhitespace })
        }
        return answer
    }

    private static func words(_ text: String) -> [(key: String, end: Int)] {
        FidelityGuard.locatedWords(in: text).map { (CorrectionLearner.key($0.text), NSMaxRange($0.range)) }.filter { !$0.0.isEmpty }
    }
}
