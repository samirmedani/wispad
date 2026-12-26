import Foundation
import Testing
@testable import WispadCore

/// Finitions sans modèle, du texte de la reconnaissance vocale au texte écrit. `Fixtures/finitions/cas.json` : dictées inventées et
/// relues une à une, dont les sorties du moteur du Mac sur des voix de synthèse ; `parole.json` : pièges du français parlé, du code et des
/// nombres. Sans « written », le texte ne doit pas bouger.
struct LocalFinishTests {
    struct Case: Decodable {
        var theme: String, heard: String
        var written: String?, language: String?, tone: String?, dictionary: [String]?, before: String?
        /// Lecture que seul le Mac fait (« four oh one k ») : le garde-fou garderait les mots dits.
        var unreviewed: Bool?

        var isEnglish: Bool { language == "en" }
        var expected: String { written ?? heard }

        /// Réglages d'une installation neuve.
        func request(_ text: String) -> CorrectionRequest {
            var request = CorrectionRequest(transcript: text, dictionary: dictionary ?? [], language: isEnglish ? .english : .french)
            request.tone = tone.flatMap(DictationTone.init(rawValue:)) ?? .natural
            request.dateFormat = DictationDateFormat(timeStyle: .compact)
            request.textBeforeCursor = before
            return request
        }

        func finish(_ text: String, from source: LocalFinish.Source = .transcript) -> String {
            LocalFinish.apply(text, from: source, request: request(text))
        }
    }

    private static func load<T: Decodable>(_ path: String) -> [T] {
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let data = try? Data(contentsOf: folder.appendingPathComponent("Fixtures/" + path))
        return data.flatMap { try? JSONDecoder().decode([T].self, from: $0) } ?? []
    }

    private static let cases: [Case] = load("finitions/cas.json") + load("finitions/parole.json")
    private struct Dictation: Decodable { var id: String, language: String, tone: String, heard: String, corrected: String }
    private static let dictations: [Dictation] = load("fidelite/corrections.json")
    private static let themes = Set(cases.map(\.theme)).sorted()

    // MARK: Jeu d'essai

    @Test func theFixtureIsComplete() {
        #expect(Self.cases.count > 700)
        #expect(Self.themes.count == 10)
    }

    @Test(arguments: themes)
    func dictationsAreWrittenAsExpected(theme: String) {
        for item in Self.cases where item.theme == theme { #expect(item.finish(item.heard) == item.expected, "« \(item.heard) »") }
    }

    /// Un texte déjà fini ne change plus : la correction préparée pendant l'écoute et celle de la fin peuvent se suivre.
    @Test(arguments: themes)
    func finishingTwiceChangesNothing(theme: String) {
        for item in Self.cases where item.theme == theme { #expect(item.finish(item.expected) == item.expected, "« \(item.expected) »") }
    }

    /// Le garde-fou, qui compare le sens mot à mot, n'a rien à reprendre dans une finition.
    @Test(arguments: themes)
    func theGuardFindsNothingLost(theme: String) {
        for item in Self.cases where item.theme == theme && item.unreviewed != true {
            let checked = FidelityGuard.check(transcript: item.heard, corrected: item.expected, dictionary: item.dictionary ?? [],
                                              language: item.isEnglish ? .english : .french, keepRegister: item.tone != "polished")
            #expect(checked == item.expected, "« \(item.heard) »")
        }
    }

    /// Longues dictées avec hésitations, reprises et nombres : rien ne se perd, et un second passage n'y change rien.
    @Test(arguments: 0..<6)
    func longDictationsKeepTheirMeaning(part: Int) {
        #expect(Self.dictations.count > 300)
        for (index, item) in Self.dictations.enumerated() where index % 6 == part {
            let dictation = Case(theme: "", heard: item.heard, language: item.language, tone: item.tone)
            let finished = dictation.finish(item.heard)
            #expect(dictation.finish(finished) == finished, "\(item.id)")
            let checked = FidelityGuard.check(transcript: item.heard, corrected: finished, language: item.language == "en" ? .english : .french,
                                              keepRegister: item.tone != "polished")
            #expect(checked == finished, "\(item.id)")
        }
    }

    /// Une règle qui relisait toute la dictée à chaque mot prenait une minute et demie sur 6 000 mots.
    @Test(.timeLimit(.minutes(1)))
    func aLongDictationWithCodeStaysQuick() {
        let heard = String(repeating: "Le test d'hier s'est bien passé et la colonne user underscore id est en place, lance git commit tiret m puis va voir source slash app. ", count: 200)
        #expect(Case(theme: "", heard: heard).finish(heard).contains("la colonne user_id est en place, lance git commit -m"))
    }

    /// Le modèle remet parfois le point que le ton Détendu n'écrit pas.
    @Test func aShortCasualMessageEndsWithoutPeriod() {
        for source in [LocalFinish.Source.transcript, .correction] {
            func finish(_ text: String, tone: String) -> String { Case(theme: "", heard: text, tone: tone).finish(text, from: source) }
            #expect(finish("On se retrouve devant le cinéma.", tone: "casual") == "On se retrouve devant le cinéma")
            #expect(finish("Je suis en retard. Commencez sans moi.", tone: "casual") == "Je suis en retard. Commencez sans moi.")
            #expect(finish("Tu viens ?", tone: "casual") == "Tu viens ?")
            #expect(finish("On se retrouve devant le cinéma.", tone: "natural") == "On se retrouve devant le cinéma.")
        }
    }

    // MARK: Propriétés

    /// Morceaux de phrase tirés au hasard, dans n'importe quel ordre : nombres, reprises, commandes et négations se croisent.
    private static let pieces = [
        "on se voit mardi", "non", "mercredi", "euh", "à quinze heures trente", "vers huit heures", "virgule", "point", "à la ligne", "nouveau paragraphe",
        "je sais pas", "y a pas", "faut", "trois euros cinquante", "vingt pour cent", "deux virgule cinq", "le vingt-quatre octobre", "deux mille vingt-six",
        "un", "deux", "trois", "zéro six douze", "ouvrez les guillemets", "fermez les guillemets", "point d'interrogation", "versel", "git hub", "Sara",
        "exemple point com", "premièrement", "deuxièmement", "pardon", "enfin", "que on", "je veux dire", "il me faut :", "des pommes,", "du pain", "et du lait.", "moins",
        "un mètre vingt", "l'étape trois", "seize go", "1.", "2.", "« oui »", "(voir annexe)", "?", ".", ",", "\n", "c'est", "le", "de", "à", "14h30", "3/11", "250000", "-", "$",
    ]

    @Test func aSecondPassNeverChangesAnything() {
        for (seed, tone) in [(UInt64(1), DictationTone.natural), (2, .polished), (3, .casual)] {
            forAll(600, seed: seed) { generator -> String in
                (0..<generator.int(1...12)).map { _ in generator.pick(Self.pieces) }.joined(separator: " ")
            } _: { text in
                let item = Case(theme: "", heard: text, tone: tone.rawValue, dictionary: ["Vercel", "Sarah"])
                let once = item.finish(text), twice = item.finish(once)
                return once == twice ? nil : "« \(text) » → « \(once) » → « \(twice) »"
            }
        }
    }

    // MARK: Les deux chemins

    /// Après un modèle, les mots sont déjà choisis : seuls les formats et la grammaire passent.
    @Test func aCorrectionOnlyReceivesFormatsAndGrammar() {
        let item = Case(theme: "", heard: "", dictionary: ["Vercel"])
        #expect(item.finish("On se voit mardi, non, mercredi à 15 h 30.", from: .correction) == "On se voit mardi, non, mercredi à 15h30.")
        #expect(item.finish("J'ai trois choses à faire : ranger, laver et partir.", from: .correction) == "J'ai trois choses à faire : ranger, laver et partir.")
        #expect(item.finish("On déploie sur versel.", from: .correction) == "On déploie sur versel.")
        #expect(item.finish("y a pas de souci, je sais pas.", from: .correction) == "Il n'y a pas de souci, je ne sais pas.")
    }

    @Test func theStructureSettingIsRespected() {
        var request = CorrectionRequest(transcript: "Bonjour à la ligne merci point", language: .french)
        request.structureDictation = false
        #expect(LocalFinish.apply(request.transcript, from: .transcript, request: request) == "Bonjour à la ligne merci.")
        request.transcript = "Il me faut pour samedi : du pain, du lait et des œufs."
        #expect(LocalFinish.apply(request.transcript, from: .transcript, request: request) == request.transcript)
    }

    @Test func theChosenFormatsAreApplied() {
        var request = CorrectionRequest(transcript: "On se voit le trois novembre à quinze heures trente avec trois amis.", language: .french)
        request.dateFormat = DictationDateFormat(monthInWords: true, clock: .twelveHour)
        request.numberFormat = DictationNumberFormat(smallNumbersInWords: false)
        #expect(LocalFinish.apply(request.transcript, from: .transcript, request: request) == "On se voit le 3 novembre à 3:30 PM avec 3 amis.")
    }

    @Test func aTextWithoutWordsIsLeftAlone() {
        for text in ["", "…", " \n", "?"] {
            #expect(LocalFinish.apply(text, from: .transcript, request: CorrectionRequest(transcript: text, language: .french)) == text)
        }
    }
}
