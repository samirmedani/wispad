import Testing
@testable import WispadCore

/// Paragraphes automatiques : la consigne de découpage n'arrive qu'avec le réglage, sur une dictée longue.
struct ParagraphPolicyTests {
    private static let long = Array(repeating: "Je te fais un point rapide sur le projet.", count: 6).joined(separator: " ")
    private static let short = "On se voit demain à 14h, je t'apporte les documents."

    @Test(arguments: [DictationLanguage.french, .english])
    func longDictationGetsTheParagraphRuleLast(language: DictationLanguage) {
        let request = CorrectionRequest(transcript: Self.long, language: language)
        let system = CorrectionPrompt.system(for: request)
        let marker = language == .english ? "- paragraphs=on: a blank line at each change of topic" : "- paragraphes=oui : une ligne vide à chaque changement de sujet"
        #expect(system.contains(marker))
        let user = CorrectionPrompt.userText(request)
        #expect(user.contains(language == .english ? "paragraphs=on" : "paragraphes=oui"))
    }

    @Test func shortDictationStaysInOneBlock() {
        let request = CorrectionRequest(transcript: Self.short)
        let user = CorrectionPrompt.userText(request)
        #expect(user.contains("paragraphes=non"))
        #expect(!user.contains("paragraphes=oui"))
        #expect(CorrectionPrompt.system(for: request).contains("paragraphes=non : n'ajoute aucune coupure."))
    }

    @Test(arguments: [true, false])
    func settingOffNeverAsksForParagraphs(structure: Bool) {
        var request = CorrectionRequest(transcript: Self.long, structureDictation: structure)
        request.autoParagraphs = false
        let user = CorrectionPrompt.userText(request)
        #expect(user.contains("paragraphes=non"))
        #expect(!user.contains("paragraphes=oui"))
        // Le préfixe système reste identique quelle que soit la longueur ou le réglage paragraphes.
        #expect(CorrectionPrompt.system(for: request) == CorrectionPrompt.system(for: CorrectionRequest(transcript: Self.short)))
    }

    @Test func selectionCommandIgnoresParagraphs() {
        var request = CorrectionRequest(transcript: Self.long)
        request.commandSelection = "Un texte sélectionné."
        #expect(!ParagraphPolicy.applies(to: request))
    }

    @Test func thresholdCountsWords() {
        let below = Array(repeating: "mot", count: ParagraphPolicy.minimumWords - 1).joined(separator: " ")
        let at = below + " mot"
        #expect(!ParagraphPolicy.applies(to: CorrectionRequest(transcript: below)))
        #expect(ParagraphPolicy.applies(to: CorrectionRequest(transcript: at)))
    }
}
