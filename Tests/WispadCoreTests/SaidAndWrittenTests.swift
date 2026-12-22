import Foundation
import Testing
@testable import WispadCore

@Suite("Dit et écrit")
struct SaidAndWrittenTests {
    private func changed(_ pieces: [SaidAndWritten.Piece]) -> [String] {
        pieces.filter(\.changed).map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }
    }

    @Test("Un mot remplacé se voit des deux côtés, le reste est identique")
    func replacedWord() {
        let diff = SaidAndWritten(said: "on se retrouve au café du por demain", written: "On se retrouve au café du port demain.")
        #expect(changed(diff.said) == ["por"])
        #expect(changed(diff.written) == ["port"])
        #expect(diff.changes == 1)
    }

    @Test("Majuscules, ponctuation et apostrophes ne sont pas des changements")
    func quietDifferences() {
        let diff = SaidAndWritten(said: "bonjour, l'atelier ouvre à neuf heures", written: "Bonjour ! L’atelier ouvre à neuf heures.")
        #expect(diff.isSame)
        #expect(changed(diff.written).isEmpty)
    }

    @Test("Les hésitations retirées sont les seuls mots marqués")
    func droppedHesitations() {
        let diff = SaidAndWritten(said: "euh la livraison euh arrive mardi", written: "La livraison arrive mardi.")
        #expect(changed(diff.said) == ["euh", "euh"])
        #expect(changed(diff.written).isEmpty)
        #expect(diff.changes == 2)
    }

    @Test("Les morceaux mis bout à bout redonnent les textes exacts, espaces et retours compris", arguments: [
        ("  deux  espaces\net un retour ", "Deux espaces\n\n- et un retour"),
        ("", "Texte seul"),
        ("Texte seul", ""),
        ("…", "?"),
    ])
    func roundTrip(said: String, written: String) {
        let diff = SaidAndWritten(said: said, written: written)
        #expect(diff.said.map(\.text).joined() == said)
        #expect(diff.written.map(\.text).joined() == written)
    }

    @Test("Une longue dictée se compare vite")
    func longDictation() {
        let words = (0..<3_000).map { "mot\($0 % 700)" }
        var edited = words
        for index in stride(from: 0, to: edited.count, by: 40) { edited[index] = "autre" }
        let start = ContinuousClock.now
        let diff = SaidAndWritten(said: words.joined(separator: " "), written: edited.joined(separator: " "))
        #expect(diff.changes == 75)
        #expect(ContinuousClock.now - start < .seconds(2))
    }
}
