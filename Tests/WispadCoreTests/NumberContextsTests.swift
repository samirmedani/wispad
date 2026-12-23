import Foundation
import Testing
@testable import WispadCore

/// Nombres, dates, prix, mesures, scores et signes dits à voix haute, de la transcription au texte écrit. `Fixtures/finitions/nombres.json` :
/// phrases inventées et relues une à une, pièges compris (« deux sans trois », « Demande à Louis deux ou trois idées »). Sans
/// « written », le texte ne doit pas bouger.
struct NumberContextsTests {
    private struct Case: Decodable {
        var heard: String, written: String?, language: String?
        var expected: String { written ?? heard }
        var isEnglish: Bool { language == "en" }
    }

    private static let cases: [Case] = {
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let data = try? Data(contentsOf: folder.appendingPathComponent("Fixtures/finitions/nombres.json"))
        return data.flatMap { try? JSONDecoder().decode([Case].self, from: $0) } ?? []
    }()

    private func finish(_ text: String, english: Bool = false, words: Bool = true, from source: LocalFinish.Source = .transcript) -> String {
        var request = CorrectionRequest(transcript: text, dictionary: [], language: english ? .english : .french)
        request.dateFormat = DictationDateFormat(timeStyle: .compact)
        request.numberFormat = DictationNumberFormat(smallNumbersInWords: words)
        return LocalFinish.apply(text, from: source, request: request)
    }

    @Test(arguments: 0..<4)
    func sentencesAreWrittenAsExpected(part: Int) {
        #expect(Self.cases.count > 500)
        for (index, item) in Self.cases.enumerated() where index % 4 == part {
            #expect(finish(item.heard, english: item.isEnglish) == item.expected, "« \(item.heard) »")
        }
    }

    @Test(arguments: 0..<4)
    func finishingTwiceChangesNothing(part: Int) {
        for (index, item) in Self.cases.enumerated() where index % 4 == part {
            #expect(finish(item.expected, english: item.isEnglish) == item.expected, "« \(item.expected) »")
        }
    }

    /// Un nombre que la relecture a laissé en lettres reçoit la même écriture.
    @Test(arguments: [
        ("Ça coûte trois euros et cinquante centimes.", "Ça coûte 3,50\u{00A0}€."),
        ("Mon fils a huit ans.", "Mon fils a 8 ans."),
        ("C'est au quinzième étage.", "C'est au 15e étage."),
    ])
    func numbersLeftByTheProofreadingAreWritten(text: String, written: String) {
        #expect(finish(text, from: .correction) == written)
    }

    /// Réglages › Petits nombres › En chiffres.
    @Test(arguments: [
        ("On a deux options et trois idées.", "On a 2 options et 3 idées."),
        ("Les deux sont bien.", "Les deux sont bien."),
        ("Trois personnes sont venues.", "3 personnes sont venues."),
        ("Les dix premières pages.", "Les 10 premières pages."),
        ("On fait une pause.", "On fait une pause."),
    ])
    func everyNumberInDigits(said: String, written: String) {
        #expect(finish(said, words: false) == written)
    }

    /// Symboles coupés : les nouvelles unités ont leurs mots.
    @Test func unitsInWords() {
        let words = DictationNumberFormat(symbols: false)
        #expect(NumberWriter.apply("Une batterie de 5000 mAh, 200 ms, 60 dB.", format: words, english: false).replacingOccurrences(of: "\u{202F}", with: " ")
                == "Une batterie de 5 000 milliampères-heures, 200 millisecondes, 60 décibels.")
    }
}
