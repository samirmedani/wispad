import Testing
@testable import WispadCore

/// Ce que la relecture lisse et que la personne n'a pas dit ainsi repart.
@Suite struct SpokenTurnsTests {
    private func finish(_ said: String, _ written: String, _ tone: DictationTone = .casual, words: Bool = true) -> String {
        var request = CorrectionRequest(transcript: said, language: .french)
        request.tone = tone
        request.numberFormat.smallNumbersInWords = words
        return LocalFinish.apply(written, from: .correction, request: request)
    }

    @Test(arguments: [
        ("bon y a encore du monde au marché. On rentre.", "Bon, il y a encore du monde au marché. On rentre.", "Bon, y a encore du monde au marché. On rentre."),
        ("y a pas de pain. On rentre.", "Il n'y a pas de pain. On rentre.", "Y a pas de pain. On rentre."),
        ("faut ranger le garage. On rentre.", "Il faut ranger le garage. On rentre.", "Faut ranger le garage. On rentre."),
        ("je vais pas courir ce soir. On rentre.", "Je ne vais pas courir ce soir. On rentre.", "Je vais pas courir ce soir. On rentre."),
        ("j'ai pas vu le chat. C'est pas grave.", "Je n'ai pas vu le chat. Ce n'est pas grave.", "J'ai pas vu le chat. C'est pas grave."),
        ("alors t'as pas froid. On rentre.", "Alors tu n'as pas froid. On rentre.", "Alors t'as pas froid. On rentre."),
        ("on a pas fini, y a rien à voir. On rentre.", "On n'a pas fini, il n'y a rien à voir. On rentre.", "On a pas fini, y a rien à voir. On rentre."),
    ]) func casualKeepsTheSpokenTurn(_ said: String, _ written: String, _ expected: String) {
        #expect(finish(said, written) == expected)
        #expect(finish(said, expected) == expected)
    }

    @Test(arguments: [
        "Il y a du monde. Il ne faut pas courir.", "Je n'ai pas vu le chat. Il n'y a rien.", "Il vient demain. Ce n'est pas grave.",
    ]) func whatWasSaidInFullStays(_ text: String) {
        #expect(finish(text, text) == text)
    }

    /// « Il y a » entendu, « y a » écrit par la relecture : le Détendu l'accepte, les autres tons écrivent la forme pleine.
    @Test(arguments: ["Bon il y a encore du monde au marché. On rentre.", "Bon, il y a encore du monde au marché. On rentre."])
    func aDroppedImpersonalSubjectNeverLandsBeforeTheComma(_ said: String) {
        let kept = FidelityGuard.check(transcript: said, corrected: "Bon, y a encore du monde au marché. On rentre.")
        #expect(finish(said, kept) == "Bon, y a encore du monde au marché. On rentre.")
        #expect(finish(said, kept, .natural) == "Bon, il y a encore du monde au marché. On rentre.")
    }

    @Test func theOtherTonesStillWriteTheFullForm() {
        #expect(finish("y a du monde. Je vais pas courir.", "Il y a du monde. Je ne vais pas courir.", .natural) == "Il y a du monde. Je ne vais pas courir.")
    }

    @Test func anApproximationStaysInWords() {
        let said = "Il reste deux ou trois cartons. On rentre."
        for tone in DictationTone.allCases { #expect(finish(said, "Il reste 2 ou 3 cartons. On rentre.", tone) == said) }
        #expect(finish(said, "Il reste 2 ou 3 cartons. On rentre.", words: false) == "Il reste 2 ou 3 cartons. On rentre.")
        for (heard, text) in [("Il faut deux ou trois gigas. On rentre.", "Il faut 2 ou 3\u{00A0}Go. On rentre."), ("Voir la version 2 ou 3 avant midi. On rentre.", "Voir la version 2 ou 3 avant midi. On rentre.")] {
            #expect(finish(heard, text) == text)
        }
    }
}
