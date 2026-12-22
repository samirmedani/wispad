import Foundation
import Testing
@testable import WispadCore

/// Passages d'une longue dictée : ce que chacun sait du reste, puis leur assemblage.
struct CorrectionPassageTests {
    private static let first = "Le plombier passe jeudi matin pour réparer la fuite de la cuisine."
    private static let second = "Pour les vacances, on a trouvé une petite maison tout près du lac."
    private static let third = "Je te rappelle demain soir pour en parler avec toute la famille et choisir les dates."

    private func request(_ passages: String..., tone: DictationTone = .natural) -> CorrectionRequest {
        var request = CorrectionRequest(transcript: passages.joined(separator: " "), language: .french)
        request.tone = tone
        return request
    }

    @Test func aPassageKnowsWhatWasSaidBeforeIt() {
        var whole = request(Self.first, Self.second)
        whole.textBeforeCursor = "Bonjour Claire,"
        #expect(whole.passage(Self.first, after: "").textBeforeCursor == "Bonjour Claire,")
        let next = whole.passage(Self.second, after: Self.first, alternative: "Pour les vacances")
        #expect(next.transcript == Self.second)
        #expect(next.textBeforeCursor == "Bonjour Claire, " + Self.first)
        #expect(next.alternativeTranscript == "Pour les vacances")
        // Champ illisible : ce qui précède est au moins la dictée.
        whole.textBeforeCursor = nil
        #expect(whole.passage(Self.first, after: "").textBeforeCursor == nil)
        #expect(whole.passage(Self.second, after: Self.first).textBeforeCursor == Self.first)
    }

    /// Une phrase courte ne suffit pas à deviner la langue : celle de la dictée vaut pour tous ses passages.
    @Test func everyPassageKeepsTheLanguageOfTheDictation() {
        var whole = request(Self.first, "OK, meeting Friday.")
        whole.language = .auto
        #expect(whole.passage("OK, meeting Friday.", after: Self.first).language == .french)
    }

    /// L'extrait divergent garde un mot de contexte de chaque côté : au bord d'une phrase, il vient de la voisine.
    @Test func eachPassageOnlyGetsItsOwnDivergences() {
        var whole = request(Self.first, Self.second)
        let inside = LocalDivergence(heard: "passe jeudi matin", local: "passe lundi matin")
        let atTheEnd = LocalDivergence(heard: "la cuisine. Pour", local: "la cousine pour")
        let atTheStart = LocalDivergence(heard: "cuisine. Pour les", local: "cuisine par les")
        whole.localDivergences = [inside, atTheEnd, atTheStart]
        #expect(whole.passage(Self.first, after: "").localDivergences == [inside, LocalDivergence(heard: "la cuisine.", local: "la cousine")])
        #expect(whole.passage(Self.second, after: Self.first).localDivergences == [LocalDivergence(heard: "Pour les", local: "par les")])
    }

    /// Le modèle voit les changements de sujet, seul le texte entier dit s'il mérite des lignes vides.
    @Test func paragraphMarksBecomeBlankLinesOnlyInALongDictation() async {
        let mark = String(CorrectionPassage.paragraph), fourth = "Il nous reste trois jours pour réserver."
        let opening = Self.first + " " + Self.second, ending = Self.third + " " + fourth
        let long = request(opening, ending)
        let joined = await TextCleaner.join([(opening, mark + opening), (Self.third, mark + Self.third), (fourth, fourth)], request: long)
        #expect(joined == opening + "\n\n" + ending)
        let inside = await TextCleaner.join([(opening + " " + Self.third, opening + mark + Self.third), (fourth, fourth)], request: long)
        #expect(inside == joined)
        let short = await TextCleaner.join([(Self.first, Self.first), (Self.second, mark + Self.second)], request: request(Self.first, Self.second))
        #expect(short == Self.first + " " + Self.second)
    }

    /// Sans voir la suite, le modèle ouvre volontiers un paragraphe par phrase.
    @Test(arguments: [
        ("Un. ¶Deux. ¶Trois. ¶Quatre. ¶Cinq.", "Un. Deux.\n\nTrois. Quatre. Cinq."),
        ("Un. Deux. Trois. ¶Quatre.", "Un. Deux. Trois. Quatre."),
        ("Bonjour Claire, ¶Un. Deux. ¶Merci encore et bonne journée.", "Bonjour Claire,\n\nUn. Deux.\n\nMerci encore et bonne journée."),
        ("Un. Deux. ¶Pour samedi, ¶je vois.", "Un. Deux.\n\nPour samedi, je vois."),
        ("Il faut :\n- Du pain\n- Du lait ¶Un. Deux.", "Il faut :\n- Du pain\n- Du lait\n\nUn. Deux."),
    ]) func aParagraphKeepsAtLeastTwoSentences(_ marked: String, _ expected: String) {
        #expect(CorrectionPassage.layOut(CorrectionPassage.readingParagraphs(marked), inParagraphs: true) == expected)
    }

    /// Dans une dictée courte, aucune ligne vide de plus ; mais la phrase qui suit une liste n'y entre jamais.
    @Test func aShortDictationOnlyKeepsTheBlankLineAfterAList() {
        let text = CorrectionPassage.readingParagraphs("Un. Deux. ¶Trois. Il faut :\n- Du pain\n- Du lait\n\n¶ Quatre. Cinq.")
        #expect(CorrectionPassage.layOut(text, inParagraphs: false) == "Un. Deux. Trois. Il faut :\n- Du pain\n- Du lait\n\nQuatre. Cinq.")
    }

    /// Le ton détendu retire le point d'une phrase seule : au milieu du texte, celui de la dictée revient.
    @Test func aSentenceInTheMiddleKeepsItsEnd() async {
        let joined = await TextCleaner.join([
            ("On part à huit heures demain.", "On part à huit heures demain"),
            ("Il a répondu « peut-être ».", "Il a répondu « peut-être »"),
            ("Tu viens avec nous ?", "Tu viens avec nous ?"),
            ("Apporte un pull chaud.", "Apporte un pull chaud")
        ], request: request("On part à huit heures demain. Il a répondu « peut-être ». Tu viens avec nous ? Apporte un pull chaud.", tone: .casual))
        #expect(joined == "On part à huit heures demain. Il a répondu « peut-être ». Tu viens avec nous ? Apporte un pull chaud")
    }

    @Test func aListIsClosedBeforeTheNextSentence() async {
        let list = "Pour la tarte, il me faut :\n- Des pommes\n- Du beurre\n- De la farine"
        let joined = await TextCleaner.join([("Pour la tarte, il me faut des pommes, du beurre et de la farine.", list), (Self.third, Self.third)],
                                            request: request("Pour la tarte, il me faut des pommes, du beurre et de la farine.", Self.third))
        #expect(joined == list + "\n\n" + Self.third)
    }

    /// Une date dite d'un seul tenant à l'oral, coupée par une phrase, se met en forme une seule fois, sur le texte entier.
    @Test func finishingWaitsForTheWholeText() async {
        let spoken = "j'ai payé 12,5 euros de trop.", request = request("Hier, " + spoken, Self.third)
        let whole = TextCleaner.withoutCorrection(request.transcript, request: request).text
        let joined = await TextCleaner.join([("Hier, " + spoken, nil), (Self.third, Self.third)], request: request)
        #expect(joined == whole)
    }

    /// Sans réponse, un passage reçoit tout ce que ce Mac sait faire, comme une dictée que personne ne corrige.
    @Test func aPassageWithoutAnswerIsFinishedOnThisMac() async {
        let spoken = "Euh le train part à quinze heures, non, seize heures."
        let joined = await TextCleaner.join([(Self.first, Self.first), (spoken, nil), (Self.third, Self.third)],
                                            request: request(Self.first, spoken, Self.third))
        #expect(joined == Self.first + " Le train part à 16 h. " + Self.third)
    }

    /// Une faute passée entre les mailles d'un passage est reprise sur le texte entier : nombre, négation, phrase, mot, unité.
    @Test(arguments: [
        "Le loyer est de neuf cent dix euros et la clé est chez la voisine.",
        "Le loyer est de neuf cent dix euros et la clé n'est pas chez la voisine. Pense au café.",
        "Le loyer est de 950 € et la clé est chez la voisine. Pense au café.",
        "Le loyer est de neuf cent dix euros et la clé est chez la boulangère. Pense au café.",
        "Le loyer est de 910 et la clé est chez la voisine. Pense au café.",
    ])
    func theSecondReadingRepairsWhatAPassageLetThrough(fault: String) async throws {
        let spoken = "Le loyer est de neuf cent dix euros et la clé est chez la voisine. Pense au café.", opening = "Euh, " + Self.first
        let joined = try #require(await TextCleaner.join([(opening, Self.first), (spoken, fault), (Self.third, Self.third)],
                                                         request: request(opening, spoken, Self.third)))
        // Chiffres ou lettres, symbole ou mot : l'écriture de la réponse reste.
        #expect(SpokenForm.same(joined, Self.first + " " + spoken + " " + Self.third), "\(joined)")
    }

    /// Le modèle voit la phrase d'avant : il ne la recopie pas dans la sienne.
    @Test func aPassageNeverRepeatsTheOneBefore() {
        let passage = request(Self.first, Self.second).passage(Self.second, after: Self.first)
        #expect(TextCleaner.faithful("la fuite de la cuisine. " + Self.second, transcript: Self.second, request: passage) == Self.second)
    }

    /// Chaque passage était fidèle, l'ensemble ne l'est plus : la dictée repart en un seul appel.
    @Test func theGuardReadsTheWholeTextAgain() async {
        let invented = Self.second + " Le propriétaire demande un acompte de deux cents euros avant la fin du mois de juin, puis le solde sur place."
        #expect(await TextCleaner.join([(Self.first, Self.first), (Self.second, invented)], request: request(Self.first, Self.second)) == nil)
    }

    // MARK: - Demande envoyée

    private func answer(_ text: String, to transcript: String, passage: Bool) async -> (outcome: CleanupOutcome, message: String) {
        let service = CleanupServiceStub([CleanupServiceStub.deepSeek: [.init(lines: CleanupServiceStub.chat(text))]])
        var speech = CleanupServiceStub.speech()
        speech.isPassage = passage
        let outcome = await service.clean(transcript, speech: speech)
        let messages = service.calls.first?.json["messages"] as? [[String: Any]]
        return (outcome, messages?.last?["content"] as? String ?? "")
    }

    @Test func aPassageAsksForMarksAndKeepsThemForTheEnd() async {
        let mark = String(CorrectionPassage.paragraph)
        let (outcome, message) = await answer("¶ " + Self.first + " ¶ " + Self.second, to: Self.first + " " + Self.second, passage: true)
        #expect(outcome.draft == mark + Self.first + mark + Self.second)
        #expect(message.hasPrefix("Passage d'une dictée plus longue"))
        #expect(message.contains("paragraphes=non"))
        let whole = await answer(Self.first, to: Self.first, passage: false)
        #expect(!whole.message.contains("¶"))
        #expect(whole.outcome.draft == Self.first)
    }

    /// Une réponse refusée par le garde-fou n'est pas une correction : le passage est rendu.
    @Test func aRefusedAnswerLeavesNoDraft() async {
        let (outcome, _) = await answer("Voici un tout autre message, qui parle d'un voyage en train, d'un hôtel et d'un musée que personne n'a cités.",
                                        to: Self.first, passage: true)
        #expect(outcome.draft == nil)
        #expect(outcome.text == Self.first)
        #expect(!outcome.uncorrected)
    }

    /// Hors d'un passage, le texte dit reçoit alors toutes les finitions de ce Mac.
    @Test func aRefusedAnswerIsFinishedOnThisMac() async {
        let (outcome, _) = await answer("Voici un tout autre message, qui parle d'un voyage en train, d'un hôtel et d'un musée que personne n'a cités.",
                                        to: "Euh le train part à quinze heures, non, seize heures et y a pas de wagon restaurant.", passage: false)
        #expect(outcome.draft == nil)
        #expect(outcome.text == "Le train part à 16 h et il n'y a pas de wagon restaurant.", "\(outcome.text)")
    }
}
