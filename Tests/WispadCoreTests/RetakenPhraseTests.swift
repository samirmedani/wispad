import Testing
@testable import WispadCore

/// Un morceau redit parce que la personne se reprend ne s'écrit qu'une fois ; une question suivie de sa réponse garde les deux.
@Suite struct RetakenPhraseTests {
    private func finish(_ text: String, from source: LocalFinish.Source, tone: DictationTone = .natural, language: DictationLanguage = .french) -> String {
        var request = CorrectionRequest(transcript: text, language: language)
        request.tone = tone
        return LocalFinish.apply(text, from: source, request: request)
    }

    @Test(arguments: [
        ("Il reste la peinture, une porte qui grince dehors et une porte qui grince dehors.", "Il reste la peinture, une porte qui grince dehors."),
        ("Je prends le train du matin je prends le train du matin avec Claire.", "Je prends le train du matin avec Claire."),
    ]) func aPhraseSaidTwiceInARowIsWrittenOnce(_ said: String, _ written: String) {
        for tone in DictationTone.allCases {
            for source in [LocalFinish.Source.transcript, .correction] {
                #expect(finish(said, from: source, tone: tone).hasPrefix(written.dropLast()), "\(tone)")
            }
        }
    }

    @Test func englishToo() {
        #expect(finish("We need paint, a door that opens outside and a door that opens outside.", from: .correction, language: .english)
            == "We need paint, a door that opens outside.")
    }

    /// Un code redit garde tous ses chiffres.
    @Test func aRepeatedCodeKeepsItsDigits() {
        #expect(finish("Le code est quatre deux six un quatre deux six un.", from: .correction) == "Le code est 42614261.")
    }

    @Test(arguments: [
        "Il avance encore et encore et encore.", "Une porte qui grince dehors et une porte qui grince dedans.",
        "Il pleut sur la ville. Il pleut sur la ville.",
        "Il faut y aller maintenant, il faut y aller maintenant.", "Elle chante « une porte qui grince dehors et une porte qui grince dehors ».",
        "Les verres de la cuisine et les verres de la cuisine d'été.",
    ]) func whatIsNotARetakeStays(_ text: String) {
        #expect(finish(text, from: .correction) == text)
    }

    private func checked(_ said: String, _ written: String) -> String { FidelityGuard.check(transcript: said, corrected: written) }

    @Test func aQuestionAndItsAnswerBothStay() {
        #expect(checked("On ferme le magasin ? On ferme le magasin.", "On ferme le magasin ?") == "On ferme le magasin ? On ferme le magasin.")
        #expect(checked("On ferme le magasin ? On ferme le magasin. Claire prend les clés.", "On ferme le magasin ? Claire prend les clés.")
            == "On ferme le magasin ? On ferme le magasin. Claire prend les clés.")
        #expect(checked("On ferme le magasin ? On ferme le magasin.", "On ferme le magasin.") == "On ferme le magasin ? On ferme le magasin.")
    }

    @Test func aSentenceSimplyRepeatedMayGo() {
        #expect(checked("On ferme le magasin. On ferme le magasin.", "On ferme le magasin.") == "On ferme le magasin.")
    }
}
