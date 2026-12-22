import Foundation
import Testing
@testable import WispadCore

/// Un dictionnaire de plus de 100 mots : les plus utiles partent, pas les premiers de l'alphabet.
@Suite struct DictionaryChoiceTests {
    /// 150 mots dans l'ordre du dictionnaire, « Firecrawl » vers le début et « Three.js », « Zustand » à la fin.
    private static let words = ((0..<148).map { "Mot\(String(format: "%03d", $0))" } + ["Firecrawl", "Three.js", "Zustand"])
        .sorted { $0.lowercased() < $1.lowercased() }
    private static let now = Date(timeIntervalSince1970: 1_800_000_000)
    private static let entries = words.map { DictionaryEntry(id: $0, term: $0, createdAt: now.addingTimeInterval(-400 * 86_400)) }

    @Test func theWordTheDictationCallsIsAlwaysSent() {
        for heard in ["Le globe tourne avec FreeJS.", "Le globe tourne avec free js.", "Le globe tourne avec Three.js."] {
            let prompt = CorrectionPrompt.userText(CorrectionRequest(transcript: heard, dictionary: Self.words))
            #expect(prompt.contains(", Three.js\n"), "\(heard)")
        }
        #expect(RecognitionHints.keyterms(dictionary: Self.words, context: ["Zustand"]).contains("Zustand"))
    }

    @Test func oftenSaidAndRecentWordsComeFirst() {
        var entries = Self.entries
        entries[entries.firstIndex { $0.term == "Zustand" }!].createdAt = Self.now.addingTimeInterval(-86_400)
        let scores = DictionaryChoice.scores(for: entries, usage: ["Three.js": 12, "Mot147": 3], now: Self.now)
        let kept = RecognitionHints.keyterms(dictionary: Self.words, context: [], scores: scores)
        #expect(kept.count == 100)
        for word in ["Three.js", "Zustand", "Mot147"] { #expect(kept.contains(word), "\(word)") }
        let prompt = CorrectionPrompt.userText({ var request = CorrectionRequest(transcript: "On avance.", dictionary: Self.words); request.termScores = scores; return request }())
        #expect(prompt.contains("Three.js, Zustand"))
    }

    @Test func theChoiceKeepsItsOrderAndASmallDictionaryLeavesWhole() {
        let kept = DictionaryChoice.pick(Self.words, scores: ["Zustand": 5, "Mot140": 9])
        #expect(kept == Self.words.filter(Set(kept).contains))
        #expect(DictionaryChoice.pick(Array(Self.words.suffix(100))) == Array(Self.words.suffix(100)))
    }

    @Test func aHugeDictionaryStaysFast() {
        let words = (0..<3_000).map { "Terme\($0 * 7_919 % 100_003)" }, text = (0..<400).map { "mot\($0) de passage" }.joined(separator: " ")
        let start = ContinuousClock.now
        #expect(DictionaryChoice.pick(words, near: [text]).count == 100)
        #expect(ContinuousClock.now - start < .seconds(2))
    }
}
