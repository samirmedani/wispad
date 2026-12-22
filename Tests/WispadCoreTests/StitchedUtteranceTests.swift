import Foundation
import Testing
@testable import WispadCore

extension XAIEvent {
    /// Segment dont seule la fin est connue : l'assemblage se décide sur les mots.
    static func partial(text: String, isFinal: Bool, speechFinal: Bool, endSeconds: Double?) -> XAIEvent {
        .partial(text: text, isFinal: isFinal, speechFinal: speechFinal, span: endSeconds.map { SpeechSpan(start: nil, end: $0) })
    }
}

/// Le flux xAI envoie des morceaux (`is_final`), puis l'énoncé entier recousu (`speech_final`) : le second remplace les
/// premiers. Mis à la suite, il doublait une dictée sur onze.
@Suite struct StitchedUtteranceTests {
    static func run(_ events: [(String, Bool, Bool)]) -> String {
        var a = TranscriptAssembler(); var end = 0.0
        for (t, f, s) in events { end += 3; a.apply(.partial(text: t, isFinal: f, speechFinal: s, endSeconds: end)) }
        return a.bestText
    }

    /// Doc xAI : « speech_final » porte l'énoncé complet recousu ; ses morceaux ne comptent pas une seconde fois.
    @Test(arguments: ["Demain je passe chercher les planches", "Demain je passe chercher les planches.", "Demain, je passe chercher les planches.", "demain je passe chercher la planche."])
    func stitchedUtteranceReplacesItsPieces(_ whole: String) {
        #expect(Self.run([("Demain je passe", true, false), ("chercher les planches", true, false), (whole, true, true)]) == whole)
        #expect(Self.run([("Bonjour Paul.", true, true), ("Demain je passe", true, false), ("chercher les planches", true, false), (whole, true, true)]) == "Bonjour Paul. " + whole)
    }

    @Test func aFinalWithOnlyTheLastPieceLosesNothing() {
        #expect(Self.run([("Demain je passe chercher", true, false), ("les planches au dépôt.", true, true)]) == "Demain je passe chercher les planches au dépôt.")
        #expect(Self.run([("Demain je passe chercher", true, false), ("les planches", true, false), ("au dépôt.", true, true)]) == "Demain je passe chercher les planches au dépôt.")
        #expect(Self.run([("Bonjour tout le monde.", true, true), ("Bonjour tout le monde.", true, true)]) == "Bonjour tout le monde.")
    }

    /// Premier morceau d'un ou deux mots relu autrement : l'énoncé recousu le remplace quand même.
    @Test func shortHeadHeardDifferentlyIsReplaced() {
        #expect(Self.run([("Jardin", true, false), ("porte rouge demain", true, false), ("Jasmin, porte rouge demain.", true, true)]) == "Jasmin, porte rouge demain.")
        #expect(Self.run([("Demain", true, false), ("les planches au dépôt.", true, true)]) == "Demain les planches au dépôt.")
    }

    // MARK: Avec les horaires des segments

    /// (texte, début, fin, énoncé recousu)
    static func timed(_ events: [(String, Double, Double, Bool)]) -> String {
        var a = TranscriptAssembler()
        for (text, start, end, whole) in events {
            a.apply(.partial(text: text, isFinal: true, speechFinal: whole, span: SpeechSpan(start: start, end: end)))
        }
        return a.bestText
    }

    @Test func theStitchedUtteranceReplacesWhatItsTimesCover() {
        #expect(Self.timed([("Demain je passe", 0.2, 1.4, false), ("chercher l'échelle", 1.9, 3, false), ("Demain, je passe chercher les chaises.", 0.001, 3.02, true)])
            == "Demain, je passe chercher les chaises.")
        // Un seul mot, entendu autrement.
        #expect(Self.timed([("Jardin", 0.2, 0.9, false), ("Jasmin.", 0.2, 0.95, true)]) == "Jasmin.")
        // L'énoncé d'avant reste.
        #expect(Self.timed([("Bonjour Paul.", 0.1, 1, true), ("Je passe", 2, 2.6, false), ("demain", 2.7, 3.1, false), ("Je passe demain.", 2, 3.1, true)])
            == "Bonjour Paul. Je passe demain.")
    }

    /// Un mot redit est une autre parole, pas une répétition du serveur.
    @Test func aWordSaidAgainIsKept() {
        #expect(Self.timed([("Le code est le 4 12", 0.1, 2, false), ("12", 2.4, 2.9, false)]) == "Le code est le 4 12 12")
        #expect(Self.timed([("Oui.", 0.1, 0.5, true), ("Oui.", 1.2, 1.6, true)]) == "Oui. Oui.")
        #expect(Self.timed([("Oui.", 0.1, 0.5, true), ("Oui.", 0.1, 0.52, true)]) == "Oui.")
    }

    @Test func aLatePieceOfAFinishedUtteranceIsIgnored() {
        #expect(Self.timed([("Je passe demain matin.", 0.1, 2, true), ("demain matin", 1.1, 2, false)]) == "Je passe demain matin.")
    }

    /// Le point posé par une pause s'adoucit aussi dans l'énoncé recousu, tant qu'il a les mêmes mots.
    @Test func theStitchedUtteranceKeepsItsSoftenedJoins() {
        let pieces: [(String, Double, Double, Bool)] = [("Il faudrait un dossier.", 0.1, 1.4, false), ("Ou pas.", 2, 2.6, false)]
        #expect(Self.timed(pieces) == "Il faudrait un dossier, ou pas.")
        #expect(Self.timed(pieces + [("Il faudrait un dossier. Ou pas.", 0.1, 2.6, true)]) == "Il faudrait un dossier, ou pas.")
        #expect(Self.timed(pieces + [("Il faudrait un classeur. Ou pas.", 0.1, 2.6, true)]) == "Il faudrait un classeur. Ou pas.")
        #expect(Self.timed([("Tu viens demain ?", 0.1, 1, false), ("Ou pas.", 2, 2.6, false), ("Tu viens demain ? Ou pas.", 0.1, 2.6, true)]) == "Tu viens demain ? Ou pas.")
    }

    /// Un serveur qui donnerait le même intervalle à tous ses segments ne fait rien perdre.
    @Test func wrongTimesNeverEraseAnotherSentence() {
        #expect(Self.timed([("Le plombier passe lundi.", 0, 3, true), ("Rappelle ton frère ce soir.", 0, 3, true)])
            == "Le plombier passe lundi. Rappelle ton frère ce soir.")
    }

    @Test func randomTimedUtterancesAreNeverDoubledNorLost() {
        forAll(400, seed: 0x4431_4439, { g in Self.timedUtterances(&g) }) { sample in
            let words = { (t: String) in CorrectionPatch.words(in: t).map(\.key) }
            let text = Self.timed(sample.events)
            return words(text) == words(sample.expected) ? nil : "« \(sample.expected) » → « \(text) »"
        }
    }

    /// Peu de mots, donc beaucoup de redites d'un segment à l'autre ; l'énoncé recousu change parfois un mot.
    private static func timedUtterances(_ g: inout SeededGenerator) -> (events: [(String, Double, Double, Bool)], expected: String) {
        let vocabulary = ["oui", "douze", "non", "demain", "porte", "le", "code"]
        var events: [(String, Double, Double, Bool)] = [], expected: [String] = [], clock = 0.0
        for _ in 0..<g.int(1...4) {
            var words = (0..<g.int(1...12)).map { _ in g.pick(vocabulary) }
            let start = clock
            var index = 0
            while index < words.count {
                let count = min(words.count - index, g.int(1...5)), length = Double(count) * 0.3
                events.append((words[index..<(index + count)].joined(separator: " "), clock, clock + length, false))
                clock += length + g.double(0.1...0.8)
                index += count
            }
            if g.chance(50) { words[g.int(0...(words.count - 1))] = "autrement" }
            events.append((words.joined(separator: " ") + ".", max(0.001, start - 0.04), events[events.count - 1].2 + 0.04, true))
            expected.append(words.joined(separator: " "))
        }
        return (events, expected.joined(separator: " "))
    }

    @Test func randomUtterancesAreNeverDoubledNorLost() {
        var g = SystemRandomNumberGenerator()
        let v = "jardin porte rouge demain nous prenons train vers Lyon avec trois amis pain frais manger route puis elle ferme doucement volet bleu lampe table chaise fenêtre marché panier facture colis gare bureau dossier cahier stylo montagne rivière".split(separator: " ").map(String.init)
        var wrong = 0
        for _ in 0..<600 {
            var events: [(String, Bool, Bool)] = [], expected: [String] = []
            for _ in 0..<Int.random(in: 1...3, using: &g) {
                let words = (0..<Int.random(in: 4...40, using: &g)).map { _ in v.randomElement(using: &g)! }
                var i = 0
                while i < words.count { let n = min(words.count - i, Int.random(in: 1...12, using: &g)); events.append((words[i..<i + n].joined(separator: " "), true, false)); i += n }
                var whole = words
                switch Int.random(in: 0..<4, using: &g) {
                case 0: whole[0] += ","
                case 1: whole[0] = whole[0].uppercased()
                case 2: whole[Int.random(in: 0..<whole.count, using: &g)] = "autrement"
                default: break
                }
                let text = whole.joined(separator: " ") + "."
                events.append((text, true, true)); expected.append(text)
            }
            let words = { (t: String) in CorrectionPatch.words(in: t).map(\.key) }
            if words(Self.run(events)) != words(expected.joined(separator: " ")) { wrong += 1 }
        }
        #expect(wrong == 0)
    }
}
