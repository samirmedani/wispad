import Testing
@testable import WispadCore

@Suite struct VoiceReadingTests {
    private func misses(_ expected: String, _ heard: String, dictionary: [String] = []) -> [VoiceReading.Miss] {
        VoiceReading(expected: [expected], heard: heard, dictionary: dictionary).misses
    }

    @Test func aPerfectReadingTeachesNothing() {
        let reading = VoiceReading(expected: ["Le chat dort.", "Peux-tu fermer l'atelier ?"], heard: "le chat dort peux tu fermer l’atelier")
        #expect(reading.misses.isEmpty && reading.coverage == 1)
    }

    @Test(arguments: [
        ("Le site tourne sur Vercel ce matin.", "Le site tourne sur Versel ce matin.", "Vercel", "Versel"),
        ("Le site tourne sur Vercel ce matin.", "Le site tourne sur ver celle ce matin.", "Vercel", "ver celle"),
        ("Ce gâteau est giga bon.", "Ce gâteau est géga bon.", "giga", "géga"),
        ("J'ai push le code ce matin.", "J’épouche le code ce matin.", "j'ai push", "J'épouche"),
        ("On passe sur Next.js demain.", "On passe sur nextgs demain.", "Next.js", "nextgs"),
    ])
    func aMissIsFoundInItsPlace(expected: String, heard: String, word: String, wrong: String) {
        let found = misses(expected, heard)
        #expect(found.map(\.meant) == [word] && found.map(\.heard) == [wrong])
        #expect(found.first?.sentence == expected)
    }

    @Test func anExtraWordIsNotPartOfTheMiss() {
        #expect(misses("Je regarde les logs.", "Je regarde l les logs.").isEmpty)
        #expect(VoiceFix.apply([VoiceFix(heard: "j'épouche", meant: "j'ai push")], to: "J’épouche le code. Hier, j'épouche aussi.") == "J'ai push le code. Hier, j'ai push aussi.")
    }

    @Test func onlyAWordThatDoesNotExistIsFixable() {
        #expect(misses("Le site est sur Vercel.", "Le site est sur versel.").map(\.isFixable) == [true])
        #expect(misses("Ce morceau est un banger.", "Ce morceau est un danger.").map(\.isFixable) == [false])
        // Un accord n'est pas une autre écoute, et un mot du dictionnaire a raison.
        #expect(misses("On a kiffé la plage.", "On a kiffés la plage.").allSatisfy { !$0.isFixable })
        #expect(misses("Le site est sur Vercel.", "Le site est sur versel.", dictionary: ["Versel"]).map(\.isFixable) == [false])
    }

    @Test func skippedAndAddedWordsAreNotMisses() {
        #expect(misses("Le grand chat noir dort sur le canapé.", "Le chat dort bien sur le canapé.").isEmpty)
        #expect(VoiceReading(expected: ["Le grand chat noir dort sur le canapé."], heard: "Bonjour à tous, voici la météo.").coverage < 0.4)
        #expect(VoiceReading(expected: ["Le chat dort."], heard: "").coverage == 0)
    }

    @Test func onlyARepeatedMissIsKept() {
        let vercel = misses("Le site est sur Vercel.", "Le site est sur versel."), again = misses("Le site est sur Vercel.", "Le site est sur vercelle.")
        #expect(VoiceReading.confirmed(vercel, []).isEmpty)
        #expect(VoiceReading.confirmed(vercel, vercel) == [VoiceFix(heard: "versel", meant: "Vercel")])
        #expect(Set(VoiceReading.confirmed(vercel, vercel + misses("Le vent est giga fort.", "Le vent est géga fort."))) == [VoiceFix(heard: "versel", meant: "Vercel")])
        // Deux façons de le rater : les deux se corrigent.
        #expect(VoiceReading.confirmed(vercel, again) == [VoiceFix(heard: "vercelle", meant: "Vercel"), VoiceFix(heard: "versel", meant: "Vercel")])
        let other = [VoiceReading.Miss(meant: "Verselle", heard: "versel", sentence: "", isFixable: true)]
        #expect(VoiceReading.confirmed(vercel + other, vercel + other).isEmpty)
    }

    @Test(arguments: [
        ("On déploie sur versel, puis versel redémarre.", "On déploie sur Vercel, puis Vercel redémarre."),
        ("Géga bien, vraiment géga.", "Giga bien, vraiment giga."),
        ("Va sur versel.com ou dans src/versel.", "Va sur versel.com ou dans src/versel."),
        ("L'aversel et les versels restent.", "L'aversel et les versels restent."),
    ])
    func fixesTouchWholeWordsOnly(said: String, written: String) {
        let fixes = [VoiceFix(heard: "versel", meant: "Vercel"), VoiceFix(heard: "géga", meant: "giga")]
        #expect(VoiceFix.apply(fixes, to: said) == written)
        #expect(VoiceFix.apply(fixes, to: written) == written)
        #expect(VoiceFix.apply([], to: said) == said)
    }
}
