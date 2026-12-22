import Testing
@testable import WispadCore

/// Le diff mot à mot compare des numéros au lieu des mots : mêmes blocs qu'un calcul direct, et plus de limite à 500 mots.
struct WordDiffTests {
    /// Calcul de référence, case par case.
    static func reference(_ old: [String], _ new: [String]) -> [CorrectionLearner.Hunk] {
        var table = Array(repeating: Array(repeating: 0, count: new.count + 1), count: old.count + 1)
        for i in old.indices.reversed() {
            for j in new.indices.reversed() {
                table[i][j] = old[i] == new[j] ? table[i + 1][j + 1] + 1 : max(table[i + 1][j], table[i][j + 1])
            }
        }
        var hunks: [CorrectionLearner.Hunk] = [], current: CorrectionLearner.Hunk?, i = 0, j = 0
        func flush() { if let hunk = current { hunks.append(hunk) }; current = nil }
        while i < old.count || j < new.count {
            if i < old.count, j < new.count, old[i] == new[j] {
                flush(); i += 1; j += 1
                continue
            }
            if current == nil { current = CorrectionLearner.Hunk(oldStart: i, oldEnd: i, oldWords: [], newWords: [], newStart: j) }
            if j < new.count, i == old.count || table[i][j + 1] >= table[i + 1][j] {
                current?.newWords.append(new[j]); j += 1
            } else {
                current?.oldWords.append(old[i]); i += 1
                current?.oldEnd = i
            }
        }
        flush()
        return hunks
    }

    @Test func sameBlocksAsTheDirectComputation() {
        var g = SeededGenerator(seed: 61)
        let words = ["le", "la", "petit", "train", "part", "ce", "soir", "à", "Lyon", "été"]
        for _ in 0..<400 {
            let old = (0..<g.int(1...14)).map { _ in g.pick(words) }
            // Tantôt la même phrase retouchée (début commun), tantôt une autre.
            var new = g.chance(60) ? old : (0..<g.int(1...14)).map { _ in g.pick(words) }
            for _ in 0..<g.int(0...3) where !new.isEmpty { new[g.int(0...(new.count - 1))] = g.pick(words) }
            #expect(CorrectionLearner.replacements(old, new, oneSided: true) == Self.reference(old, new))
        }
    }

    /// Une dictée de 1 500 mots avait trop de paires à comparer : ses mots traduits n'étaient plus rétablis.
    @Test func longTextsAreCompared() {
        let old = (0..<1_500).map { "mot\($0 % 97)" }
        var new = old
        new[3] = "autre"
        new[1_200] = "ailleurs"
        #expect(CorrectionLearner.replacements(old, new).map(\.newWords) == [["autre"], ["ailleurs"]])
    }
}
