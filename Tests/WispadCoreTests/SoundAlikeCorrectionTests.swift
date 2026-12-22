import Testing
@testable import WispadCore

/// Mots mal entendus, tics répétés, citations et lettres épelées : consignes française et anglaise, garde-fou.
/// Sans réseau ; phrases inventées. Le banc réseau correspondant : cas h, r, g, l et e de `scripts/franglais-bench.sh`.
struct SoundAlikeCorrectionTests {
    // MARK: Consignes

    @Test func misheardEverydayWordsAreFixedOnlyWhenTheSentenceIsIllogical() {
        let french = sentPrompt()
        #expect(french.contains("Un mot courant qui rend la phrase illogique cache souvent un quasi-homophone"))
        for example in ["« j'écris froid » → « j'ai pris froid »", "« elle c'est levée » → « elle s'est levée »", "« un vers à pied » → « un verre à pied »"] {
            #expect(french.contains(example))
        }
        #expect(french.contains("Ne réécris jamais une phrase plausible (« J'écris un mail », « ver de terre »), même si un mot proche à l'oreille irait aussi."))
        #expect(french.contains("Ne change un mot que si la phrase est impossible telle quelle"))
        let english = sentPrompt(.english)
        #expect(english.contains("An everyday word that makes the sentence illogical often hides a near-homophone"))
        #expect(english.contains("Never rewrite a plausible sentence (\"I ate a pear\"), even when a word that sounds close would fit too."))
        #expect(english.contains("in doubt, keep the transcribed word"))
        // L'autre écoute du même audio peut donner le mot juste : la règle est dans la consigne, le texte dans le message.
        #expect(french.contains("un mot manifestement mal entendu dans la Transcription (terme, nom, nombre, mot illogique), jamais un passage qu'elle n'a pas"))
        #expect(english.contains("a word the Transcription clearly misheard (term, name, number, illogical word), never a passage it does not have"))
        let request = CorrectionRequest(transcript: "Hier j'écris le train.", alternativeTranscript: "Hier j'ai pris le train")
        #expect(CorrectionPrompt.userText(request).contains("Autre écoute: Hier j'ai pris le train"))
        let englishRequest = CorrectionRequest(transcript: "The whether is nice.", alternativeTranscript: "The weather is nice", language: .english)
        #expect(CorrectionPrompt.userText(englishRequest).contains("Other hearing: The weather is nice"))
    }

    @Test func repeatedTicsGoButAMeaningfulOccurrenceStays() {
        let french = sentPrompt()
        #expect(french.contains("tics répétés sans sens (« par exemple, par exemple », « genre », « en fait », « tu vois », « nan nan nan »)"))
        #expect(french.contains("garde une occurrence si elle porte le sens"))
        let english = sentPrompt(.english)
        #expect(english.contains("repeated tics with no meaning (\"for example, for example\""))
        #expect(english.contains("keep one occurrence when it carries meaning"))
    }

    @Test func spokenQuotationsGetQuotesButAnUnclearWordDoesNot() {
        let french = sentPrompt()
        #expect(french.contains("ni guillemets englobants"))
        #expect(french.contains("guillemets « … » autour des seuls mots cités, gardés tels quels"))
        #expect(french.contains("« si tu dis… », « tu mets… », « genre… », « le mot… »"))
        #expect(french.contains("« si tu dis bonjour il répond » → « Si tu dis « bonjour », il répond. »"))
        #expect(french.contains("« le mot exemple fait débat » → « Le mot « exemple » fait débat. »"))
        #expect(french.contains("Jamais autour d'un mot incompréhensible."))
        let english = sentPrompt(.english)
        #expect(english.contains("no preamble, comment, outer quotes"))
        #expect(english.contains("put “ ” around the quoted words only, unchanged"))
        #expect(english.contains("Never around an incomprehensible word."))
    }

    @Test func spelledLettersAreGroupedAndLetterSoundsSeparated() {
        let french = sentPrompt()
        #expect(french.contains("Lettres épelées, même écrites comme des mots (c'est = C, t'es = T"))
        #expect(french.contains("le mot entre guillemets s'il existe"))
        #expect(french.contains("sinon capitales et tirets (« t'es O M E » → T-O-M-E"))
        #expect(french.contains("Aucune lettre isolée sans sens ne reste."))
        #expect(french.contains("Garde « vitamine C », « plan B »."))
        let english = sentPrompt(.english)
        #expect(english.contains("capitals and hyphens (\"see A T\" → C-A-T)"))
        #expect(english.contains("Keep \"vitamin C\", \"plan B\"."))
    }

    // MARK: Garde-fou

    @Test(arguments: [
        // Dictées courtes, écrites autrement mais dites pareil : refusées avant la proximité à l'oreille.
        ("Un sot d'eau.", "Un seau d'eau."),
        ("Appelle le mer.", "Appelle le maire."),
        ("T sérieux ?", "T'es sérieux ?"),
        // Déjà proches à l'écrit : toujours gardées.
        ("Il c'est trompé.", "Il s'est trompé."),
        ("Un vers d'eau.", "Un verre d'eau."),
        ("J'écris le train.", "J'ai pris le train."),
        ("hier j'écris le train de 8 h pour aller au bureau", "Hier, j'ai pris le train de 8 h pour aller au bureau."),
        ("C bon pour moi.", "C'est bon pour moi."),
    ])
    func soundAlikeReplacementIsKept(transcript: String, corrected: String) {
        #expect(FidelityGuard.check(transcript: transcript, corrected: corrected) == corrected)
    }

    @Test(arguments: [
        // Ni écrits ni dits pareil : une invention, la transcription reste.
        ("Un sot d'eau.", "Un verre d'eau."),
        ("Appelle le mer.", "Appelle le directeur."),
        ("Était sérieux.", "Sois sérieux."),
        // Un mot ajouté à une dictée courte reste refusé.
        ("Le maire.", "Le maire adjoint."),
        // Une marque absente de ce qui a été dit reste refusée.
        ("On a installé c'est giga hier soir.", "On a installé G.Skill hier soir."),
    ])
    func inventionIsStillRefused(transcript: String, corrected: String) {
        #expect(FidelityGuard.check(transcript: transcript, corrected: corrected) == transcript)
    }

    @Test func aBrandInventedBetweenQuotesIsStillRestored() {
        // Les guillemets ne sont pas des mots : ils ne font plus sortir le bloc des tailles contrôlées.
        #expect(FidelityGuard.check(transcript: "J'ai installé c'est giga hier.", corrected: "J'ai installé « G.Skill Trident » hier.")
            == "J'ai installé « c'est giga » hier.")
    }

    @Test(arguments: [
        ("Ça s'écrit aime E elle, pas autrement.", "Ça s'écrit M-E-L, pas autrement."),
        ("aime E elle", "M-E-L."),
        ("Le code de la salle, c'est aime E elle.", "Le code de la salle, c'est « mel »."),
        ("Le titre du livre s'écrit t'es O M E.", "Le titre du livre s'écrit T-O-M-E."),
        ("Sur l'affiche on lit V, V E R T, alors qu'il fallait V E R S.", "Sur l'affiche, on lit « vert », alors qu'il fallait « vers »."),
        ("Sur l'affiche on lit V, V E R T, alors qu'il fallait V E R S.", "Sur l'affiche, on lit V-E-R-T, alors qu'il fallait V-E-R-S."),
        ("Dans le message il faut écrire c'est E S et pas S E S.", "Dans le message, il faut écrire C-E-S et pas S-E-S."),
        ("Le mot ville s'écrit avec deux elle.", "Le mot « ville » s'écrit avec deux L."),
        ("The code is spelled see A T.", "The code is spelled C-A-T."),
    ])
    func groupedSpelledLettersAreNotTakenForAnInvention(transcript: String, corrected: String) {
        #expect(FidelityGuard.check(transcript: transcript, corrected: corrected) == corrected)
    }

    @Test func anInventedSpellingIsRefused() {
        #expect(FidelityGuard.check(transcript: "Ça s'écrit aime E elle, pas autrement.", corrected: "Ça s'écrit B-O-B, pas autrement.")
            == "Ça s'écrit aime E elle, pas autrement.")
        #expect(FidelityGuard.check(transcript: "aime E elle", corrected: "B-O-B.") == "aime E elle.")
        // Aucune lettre isolée entendue : rien n'a été épelé, un sigle qui sonne pareil reste une invention.
        #expect(FidelityGuard.check(transcript: "Il faut c'est des neufs.", corrected: "Il faut CD neufs.") == "Il faut c'est des neufs.")
    }

    @Test(arguments: [
        // Les guillemets d'une citation ne comptent pas comme des mots ajoutés.
        ("tu mets oui tu mets non ou tu mets peut-être", "Tu mets « oui », tu mets « non » ou tu mets « peut-être »."),
        ("il m'a dit on verra demain", "Il m'a dit : « On verra demain. »"),
        ("si tu dis bonjour il répond bonjour aussi", "Si tu dis « bonjour », il répond « bonjour » aussi."),
        ("she said we'll see tomorrow", "She said, “We'll see tomorrow.”"),
        // Tics et répétitions retirés : rien d'inventé.
        ("genre le projet genre il avance bien genre vraiment", "Le projet, il avance bien, vraiment."),
        ("par exemple par exemple tu peux prendre le bus", "Par exemple, tu peux prendre le bus."),
        ("nan nan nan je viendrai pas", "Nan, je viendrai pas."),
    ])
    func quotationsAndRemovedTicsAreKept(transcript: String, corrected: String) {
        #expect(FidelityGuard.check(transcript: transcript, corrected: corrected) == corrected)
    }

    @Test func dictatedQuotationsAreNotTakenForAWrapper() {
        #expect(CorrectionPrompt.cleanModelOutput("« ces » ou « ses »", fallback: "C E S ou S E S") == "« ces » ou « ses »")
        #expect(CorrectionPrompt.cleanModelOutput("“Hello,” she said, “see you soon.”", fallback: "hello she said see you soon")
            == "“Hello,” she said, “see you soon.”")
        #expect(CorrectionPrompt.cleanModelOutput("\"oui\" ou \"non\"", fallback: "oui ou non") == "\"oui\" ou \"non\"")
        // Une vraie enveloppe reste retirée, citation intérieure comprise.
        #expect(CorrectionPrompt.cleanModelOutput("« Il a dit « bonjour ». »", fallback: "il a dit bonjour") == "Il a dit « bonjour ».")
        #expect(CorrectionPrompt.cleanModelOutput("\"Il a dit « bonjour ».\"", fallback: "il a dit bonjour") == "Il a dit « bonjour ».")
    }

    // MARK: Oreille

    @Test func phoneticKeyHearsHomophonesAndLetterNames() {
        #expect(PhoneticKey.soundsAlike(["j'ai", "pris"], ["j'écris"]))
        #expect(PhoneticKey.soundsAlike(["maire"], ["mer"]))
        #expect(PhoneticKey.soundsAlike(["seau"], ["sot"]))
        #expect(PhoneticKey.soundsAlike(["s'est"], ["c'est"]))
        #expect(PhoneticKey.soundsAlike(["C"], ["c'est"]))
        #expect(PhoneticKey.soundsAlike(["T"], ["t'es"]))
        #expect(PhoneticKey.soundsAlike(["M-E-L"], ["aime", "E", "elle"]))
        #expect(PhoneticKey.key(["eau"]) == PhoneticKey.key(["haut"]))
        // Proches à l'écrit ou de longueur voisine, mais pas dits pareil.
        #expect(!PhoneticKey.soundsAlike(["Sois"], ["Était"]))
        #expect(!PhoneticKey.soundsAlike(["maître"], ["mer"]))
        #expect(!PhoneticKey.soundsAlike(["verre"], ["sot"]))
        #expect(!PhoneticKey.soundsAlike(["directeur"], ["mer"]))
    }

    @Test func spellingNeedsAnIsolatedLetterThatWasHeard() {
        #expect(PhoneticKey.spells(["M-E-L"], ["aime", "E", "elle"]))
        #expect(PhoneticKey.spells(["mel"], ["aime", "E", "elle"]))
        #expect(PhoneticKey.spells(["C-E-S"], ["c'est", "E", "S"]))
        #expect(!PhoneticKey.spells(["B-O-B"], ["aime", "E", "elle"]))
        #expect(!PhoneticKey.spells(["CD"], ["c'est", "des"]))
        #expect(!PhoneticKey.spells(["mel"], ["aime"]))
    }
}
