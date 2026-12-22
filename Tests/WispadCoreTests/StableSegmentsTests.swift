import Foundation
import Testing
@testable import WispadCore

/// Phrases corrigées pendant la parole : rien n'est figé trop tôt, rien ne se perd à la fin.
struct StableSegmentsTests {
    /// Rejoue les morceaux que le flux fige l'un après l'autre ; chaque phrase envoyée revient aussitôt corrigée.
    private func play(_ finals: [String]) -> (stable: StableSegments, text: String, sent: [String]) {
        var stable = StableSegments(), assembler = TranscriptAssembler(), sent: [String] = [], end = 0.0
        for final in finals {
            end += 1
            assembler.apply(.partial(text: final, isFinal: true, speechFinal: true, endSeconds: end))
            if let segment = stable.settle(assembler.bestText) {
                sent.append(segment.source)
                stable.confirm(segment.id)
            }
        }
        return (stable, assembler.bestText, sent)
    }

    private func texts(_ pieces: [StableSegments.Piece]) -> [String] {
        pieces.map { if case .frozen(let segment) = $0 { segment.source } else if case .fresh(let text) = $0 { text } else { "" } }
    }

    private func fresh(_ pieces: [StableSegments.Piece]) -> [String] {
        pieces.compactMap { if case .fresh(let text) = $0 { text } else { nil } }
    }

    private let dictation = [
        "Demain matin je passe chercher les planches au dépôt avec mon frère.", "Ensuite on monte l'étagère du garage avant midi.",
        "Tu peux prendre la perceuse et les vis longues",
    ]

    @Test func aShortDictationIsNeverCut() {
        let (_, _, sent) = play(["Je passe chercher les planches au dépôt avec mon frère.", "Tu peux prendre la perceuse."])
        #expect(sent.isEmpty)
    }

    @Test func onlyFinishedSentencesAreFrozen() {
        let (stable, text, sent) = play(dictation)
        #expect(sent == ["Demain matin je passe chercher les planches au dépôt avec mon frère. Ensuite on monte l'étagère du garage avant midi."])
        let pieces = stable.pieces(of: text)
        #expect(fresh(pieces) == ["Tu peux prendre la perceuse et les vis longues"])
        #expect(texts(pieces).joined(separator: " ") == text)
    }

    /// La phrase et sa reprise vont ensemble au modèle, dans la fin ou dans le même morceau.
    @Test(arguments: [
        "Non, mercredi plutôt, vers dix heures.", "Euh non, mercredi vers dix heures.", "Pardon, je voulais dire mercredi matin.",
        "Pas mardi, mercredi matin.", "Finalement, mercredi matin.", "Ah zut. Non, mercredi matin vers dix heures.",
    ], ["", "Apporte le dossier bleu et un stylo pour remplir le formulaire de la mairie."])
    func aRepairIsNeverCutFromItsSentence(_ repair: String, _ next: String) {
        let sentence = "Bonjour à tous, on se retrouve mardi matin devant la grande mairie du quartier pour signer les papiers de la vente."
        let (stable, text, _) = play([sentence, repair, next].filter { !$0.isEmpty })
        let pieces = texts(stable.pieces(of: text))
        #expect(pieces.contains { $0.contains("mardi matin devant") && $0.contains(repair) })
        #expect(pieces.joined(separator: " ") == text)
    }

    /// L'enregistrement révèle une reprise que le flux n'avait pas : la phrase déjà figée repart avec elle.
    @Test func aRepairFoundByTheRecordingThawsTheSentence() throws {
        var stable = StableSegments()
        let first = "Bonjour à tous, on se retrouve mardi matin devant la grande mairie du quartier pour signer les papiers de la vente."
        let sent = stable.settle(first + " Apporte aussi le dossier bleu et un stylo.")
        let segment = try #require(sent)
        #expect(segment.source == first)
        stable.confirm(segment.id)
        let file = first + " Non, mercredi. Apporte aussi le dossier bleu et un stylo."
        #expect(stable.pieces(of: file) == [.fresh(file)])
    }

    /// Le flux met un point à chaque pause : une phrase coupée en deux reste entière.
    @Test func aSentenceIsNotCutFromItsContinuation() {
        let (_, _, sent) = play([
            "Je voulais te parler de la grande serre du fond du jardin.", "Parce que la vitre de gauche est fendue depuis dimanche.",
            "Le vitrier peut passer jeudi matin.",
        ])
        #expect(sent == ["Je voulais te parler de la grande serre du fond du jardin. Parce que la vitre de gauche est fendue depuis dimanche."])
    }

    /// Annoncée par un mot, ou faite d'éléments très courts : la liste va d'un bloc au modèle, avec ce qui l'annonce.
    @Test(arguments: [
        ["Premièrement, les bottes de pluie et les manteaux.", "Deuxièmement, les jeux de société et les livres."],
        ["Des bottes de pluie.", "Un gros pull.", "Deux jeux de société."],
        ["Tomates.", "Yaourts.", "Pain complet."],
    ], ["", "On se retrouve ensuite devant la gare à midi."])
    func aListKeepsTheSentenceThatAnnouncesIt(_ list: [String], _ after: String) {
        let opening = "Bonjour à tous, je vous écris pour préparer le week-end à la campagne avec les enfants."
        let announce = "Chacun apporte ses affaires dans un petit sac à dos souple"
        let (stable, text, sent) = play([opening, announce + "."] + list + [after].filter { !$0.isEmpty })
        #expect(sent.first == opening)
        let pieces = texts(stable.pieces(of: text))
        #expect(pieces.contains { $0.contains(announce) && $0.contains(list[1]) && $0.contains(list.last!) })
        #expect(pieces.joined(separator: " ") == text)
    }

    @Test func erasingGivesTheWholeDictationBack() {
        let (stable, text, sent) = play(dictation + [".", "Oublie tout ce que je viens de dire, on annule."])
        #expect(!sent.isEmpty)
        #expect(stable.hold == .erased)
        #expect(stable.pieces(of: text) == [.fresh(text)])
    }

    /// L'enregistrement ne dit pas pareil : seules les phrases changées repartent, avec ce que le flux y avait entendu.
    @Test func onlyWhatTheRecordingChangesIsCorrectedAgain() {
        let sentences = [
            "Le jardinier passe lundi matin pour tailler la haie du fond du terrain et ramasser toutes les feuilles mortes de la terrasse.",
            "Il faudra lui laisser la clef du portail sous le pot de fleurs rouge.",
            "Le plombier vient jeudi pour changer le robinet de la cuisine et le joint.", "Merci de lui préparer un café.",
        ]
        let (stable, text, sent) = play(sentences)
        #expect(sent == Array(sentences.prefix(3)))
        let file = text.replacingOccurrences(of: "fleurs rouge", with: "fleurs rose")
        let pieces = stable.pieces(of: file)
        #expect(fresh(pieces) == ["Il faudra lui laisser la clef du portail sous le pot de fleurs rose.", "Merci de lui préparer un café."])
        #expect(texts(pieces).joined(separator: " ") == file)
        #expect(stable.facing(pieces, in: text) == [nil, sentences[1], nil, sentences[3]])
        // Mêmes mots, autre fin de phrase : elle est relue.
        let question = text.replacingOccurrences(of: "pot de fleurs rouge.", with: "pot de fleurs rouge ?")
        #expect(fresh(stable.pieces(of: question)).first == "Il faudra lui laisser la clef du portail sous le pot de fleurs rouge ?")
    }

    @Test func aFailedSentenceGoesBackToTheRest() throws {
        var stable = StableSegments()
        let text = "Le facteur a laissé un avis de passage dans la boîte aux lettres hier après-midi vers quatre heures, juste avant la pluie. Il repasse demain avant midi avec le colis."
        let sent = stable.settle(text)
        let segment = try #require(sent)
        stable.release(segment.id)
        #expect(stable.pieces(of: text) == [.fresh(text)])
        // Elle repart dès le texte suivant, avec un autre numéro.
        let again = stable.settle(text)
        #expect(again?.source == segment.source)
        #expect(again?.id != segment.id)
    }

    @Test func atMostTwoSentencesAreInFlight() {
        var stable = StableSegments()
        let sentence = "Le train de nuit part de la grande gare vers onze heures du soir avec trois wagons."
        var text = "", sent = 0
        for _ in 0..<5 {
            text += (text.isEmpty ? "" : " ") + sentence
            if stable.settle(text) != nil { sent += 1 }
        }
        #expect(sent == 2)
        stable.segments.forEach { stable.confirm($0.id) }
        let next = stable.settle(text)
        #expect(next != nil)
    }

    @Test(arguments: [
        "Le rendez-vous avec le Dr. Martin est prévu demain matin à la clinique du centre",
        "Il a dit « On part. Tout de suite. » puis il a fermé la porte du garage",
        "J'ai vu M. Bernard et Mme. Petit hier soir au théâtre municipal",
    ])
    func abbreviationsQuotesAndInitialsAreNotSentenceEnds(_ text: String) {
        #expect(StableSegments.sentenceEnds(in: text).isEmpty)
    }

    /// Tirages répétables : un échec se rejoue à l'identique.
    private struct Seeded: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var mixed = state
            mixed = (mixed ^ (mixed >> 30)) &* 0xBF58_476D_1CE4_E5B9
            mixed = (mixed ^ (mixed >> 27)) &* 0x94D0_49BB_1331_11EB
            return mixed ^ (mixed >> 31)
        }
    }

    /// Phrases inventées tirées au hasard, coupées au hasard, reprises comprises : aucun mot perdu, ajouté ou déplacé, aucune
    /// phrase envoyée deux fois, et l'essentiel est déjà corrigé à la fin.
    @Test func nothingIsLostOrRepeatedOnRandomDictations() {
        var generator = Seeded(state: 22)
        let vocabulary = "le jardin la porte rouge demain nous prenons un train vers Lyon avec trois amis du pain frais elle ferme doucement ce volet bleu"
            .split(separator: " ").map(String.init)
        var total = 0, remaining = 0
        for _ in 0..<300 {
            var finals: [String] = [], final: [String] = []
            for _ in 0..<Int.random(in: 1...14, using: &generator) {
                var words = (0..<Int.random(in: 3...20, using: &generator)).map { _ in vocabulary.randomElement(using: &generator)! }
                if Int.random(in: 0..<10, using: &generator) == 0 { words.insert(["non", "pardon", "euh non"].randomElement(using: &generator)!, at: 0) }
                let sentence = words.joined(separator: " ")
                final.append(sentence.prefix(1).uppercased() + sentence.dropFirst() + [".", ".", ".", " ?", " !"].randomElement(using: &generator)!)
                // Un morceau figé réunit une à trois phrases.
                if Int.random(in: 0..<2, using: &generator) == 0 { finals.append(final.joined(separator: " ")); final = [] }
            }
            if !final.isEmpty { finals.append(final.joined(separator: " ")) }
            let (stable, text, sent) = play(finals)
            let pieces = stable.pieces(of: text)
            #expect(texts(pieces).joined(separator: " ") == text)
            #expect(Set(sent).count == sent.count)
            #expect(sent.count <= StableSegments.Limits().maximumSegments)
            let count = StableSegments.words(text).count
            if count >= 60 {
                total += count
                remaining += fresh(pieces).reduce(0) { $0 + StableSegments.words($1).count }
            }
        }
        #expect(remaining * 100 < total * 35, "\(remaining) mots sur \(total) restent à corriger à la fin")
    }
}
