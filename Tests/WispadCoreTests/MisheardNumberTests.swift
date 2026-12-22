import Testing
@testable import WispadCore

/// Nombres mal entendus : un mot qui sonne comme un nombre (« deux mois » pour « de moi ») n'est pas figé en chiffres,
/// la consigne le corrige comme un mot mal entendu et le garde-fou accepte la correction. Phrases inventées, sans réseau.
/// Le banc réseau correspondant : cas n de `scripts/franglais-bench.sh`.
struct MisheardNumberTests {
    @Test func promptChecksANumberBeforeWritingItAsDigits() {
        let french = sentPrompt()
        #expect(french.contains("Un nombre qui ne compte rien aussi"))
        for example in ["« ils veulent quoi deux mois » → « ils veulent quoi de moi ? »", "« parti cent rien dire » → « parti sans rien dire »",
                        "« six tu veux » → « si tu veux »", "« c'est bon un » → « c'est bon, hein ? »", "« sept semaine » → « cette semaine »"] {
            #expect(french.contains(example))
        }
        #expect(french.contains("Un nombre qui compte reste (« Le chantier dure deux mois »)."))
        // La règle des unités reste : « c'est gigas » ne devient 16 gigas qu'avec une confirmation.
        #expect(french.contains("Devant une unité (giga, Go, MHz, euros, %), « c'est », « sans », « vin », « cette », « huître » peuvent être 16, 100, 20, 7, 8"))
        #expect(french.contains("écris le nombre seulement si le contexte le donne déjà ; sinon garde le mot"))
        let english = sentPrompt(.english)
        #expect(english.contains("a number that counts nothing: \"nice two meet you\" → \"nice to meet you\""))
        #expect(english.contains("A number that counts stays."))
    }

    @Test(arguments: [
        // La dictée réelle inspirée de ce cas, réécrite : la transcription brute, en lettres ou en chiffres.
        ("Franchement, ils veulent quoi, deux mois ?", "Franchement, ils veulent quoi de moi ?"),
        ("Franchement, ils veulent quoi, 2 mois ?", "Franchement, ils veulent quoi de moi ?"),
        ("deux mois ?", "De moi ?"),
        ("2 mois ?", "De moi ?"),
        ("Il est parti cent rien dire.", "Il est parti sans rien dire."),
        ("Il cent va demain.", "Il s'en va demain."),
        ("six tu veux", "Si tu veux."),
        ("sept semaine", "Cette semaine."),
        ("Un verre de vingt.", "Un verre de vin."),
        ("l'an mille", "L'an mil."),
        ("C'est bon, un ?", "C'est bon, hein ?"),
    ])
    func soundAlikeWordReplacesTheNumber(transcript: String, corrected: String) {
        #expect(FidelityGuard.check(transcript: transcript, corrected: corrected) == corrected)
    }

    @Test func aRealCountStaysInDigits() {
        #expect(FidelityGuard.check(transcript: "Le chantier dure deux mois.", corrected: "Le chantier dure 2 mois.") == "Le chantier dure 2 mois.")
        // Ni écrit ni dit pareil : une invention, la transcription reste.
        #expect(FidelityGuard.check(transcript: "sept", corrected: "Huit.") == "sept")
    }

    @Test func phoneticKeyHearsNumberHomophones() {
        #expect(PhoneticKey.soundsAlike(["de", "moi"], ["deux", "mois"]))
        #expect(PhoneticKey.soundsAlike(["sans"], ["cent"]))
        #expect(PhoneticKey.soundsAlike(["s'en"], ["cent"]))
        #expect(PhoneticKey.soundsAlike(["si"], ["six"]))
        #expect(PhoneticKey.soundsAlike(["cette"], ["sept"]))
        #expect(PhoneticKey.soundsAlike(["vin"], ["vingt"]))
        #expect(PhoneticKey.soundsAlike(["vint"], ["vingt"]))
        #expect(PhoneticKey.soundsAlike(["mil"], ["mille"]))
        #expect(PhoneticKey.soundsAlike(["hein"], ["un"]))
        #expect(PhoneticKey.key(["doigt"]) == PhoneticKey.key(["doit"]))
        #expect(PhoneticKey.key(["ville"]) == PhoneticKey.key(["vil"]))
        // « septembre » garde son p, « fille » son son « ij ».
        #expect(!PhoneticKey.soundsAlike(["septembre"], ["cette"]))
        #expect(PhoneticKey.key(["fille"]) != PhoneticKey.key(["fil"]))
        #expect(!PhoneticKey.soundsAlike(["huit"], ["sept"]))
    }
}
