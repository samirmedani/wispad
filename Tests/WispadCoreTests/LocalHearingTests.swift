import Testing
@testable import WispadCore

/// Exemples inventés : seconde écoute sur le Mac, passages retenus pour la correction.
struct LocalHearingTests {
    private let known: (String) -> Bool = { word in
        !["juridicale", "serveurlesse", "serveurless", "tournerner"].contains(word.lowercased())
    }

    @Test func aDifferentEverydayPhraseIsKept() {
        let found = LocalHearing.divergences(transcript: "Il fait voir le matin, c'est un souci, tu vois.",
                                             hearing: "Il fait noir le matin, si t'as un souci, tu vois.",
                                             knownWord: known)
        #expect(found.map(\.heard) == ["fait voir le", "matin, c'est un"])
        #expect(found.map(\.local) == ["fait noir le", "matin, si t'as un"])
    }

    @Test(arguments: [
        // Nom propre, marque ou terme technique de la transcription : jamais remplacés.
        ("On écrit à Bastien demain.", "On écrit à bas tiens demain."),
        ("Passe par Vercel pour ça.", "Passe par verseau pour ça."),
        ("Ouvre le repo GitHub ce soir.", "Ouvre le ro GitHub ce soir."),
        ("Garde la RTX 5080 au frais.", "Garde la rt 50 80 au frais."),
        // Nombres, unités et symboles : affaire de mise en forme.
        ("Ça coûte 20 € par mois.", "Ça coûte vingt euros par mois."),
        ("Il reste cinq minutes.", "Il reste 5 min."),
        // Même mot à l'accord près, ou mot inventé par la seconde écoute.
        ("Les tests fonctionnent bien.", "Les tests fonctionne bien."),
        ("Change de forme juridique demain.", "Change de forme juridicale demain."),
        // Seuls des petits mots diffèrent.
        ("Je le vois demain.", "Je la vois demain."),
    ])
    func noiseIsDropped(transcript: String, hearing: String) {
        #expect(LocalHearing.divergences(transcript: transcript, hearing: hearing, knownWord: known,
                                         isTerm: { ["repo", "boots", "unlock"].contains($0.lowercased()) },
                                         protectedTerms: ["fastmode"]).isEmpty)
    }

    @Test func aProtectedTermStaysEvenInLowercase() {
        #expect(LocalHearing.divergences(transcript: "Tu vas retirer fastmode et Nova.", hearing: "Tu vas retirer fast mode et Nova.",
                                         knownWord: known, protectedTerms: ["fastmode"] + TechVocabulary.correction).isEmpty)
    }

    @Test func twoUnknownWordsLetTheModelDecide() {
        let found = LocalHearing.divergences(transcript: "Fais du serveurlesse sur le site.",
                                             hearing: "Fais du serveurless sur le site.", knownWord: known)
        #expect(found == [LocalDivergence(heard: "du serveurlesse sur", local: "du serveurless sur")])
    }

    @Test func aHearingThatLostTrackGivesNothing() {
        let transcript = (1...12).map { "mot\($0) chose" }.joined(separator: " ")
        let hearing = (1...12).map { "mot\($0) truc" }.joined(separator: " ")
        #expect(LocalHearing.divergences(transcript: transcript, hearing: hearing, knownWord: nil).isEmpty)
    }

    @Test func thePromptListsThePassagesAfterTheirRule() {
        var request = CorrectionRequest(transcript: "Il fait voir le matin.")
        request.localDivergences = [LocalDivergence(heard: "Il fait voir le matin.", local: "Il fait noir le matin.")]
        let text = CorrectionPrompt.userText(request)
        #expect(text.contains("Passages entendus autrement (« Transcription » / « seconde écoute »):"))
        #expect(text.contains("- « Il fait voir le matin. » / « Il fait noir le matin. »"))
        #expect(!CorrectionPrompt.userText(CorrectionRequest(transcript: "Bonjour.")).contains("Passages entendus autrement"))
    }

    @Test func thePromptForbidsCopyingThePassages() {
        #expect(sentPrompt().contains("« Passages entendus autrement » : fiable sur les mots courants, jamais sur un nom, une marque, un terme technique ou un nombre."))
        #expect(sentPrompt().contains("Ne recopie jamais ces lignes."))
        #expect(sentPrompt(.english).contains("Never copy these lines."))
    }

    /// Le modèle recopie à la fin les passages donnés en indice : ces lignes ne sont jamais collées.
    @Test(arguments: [
        "Il fait noir le matin.\n\nTranscription / seconde écoute :\n« fait voir le » / « fait noir le »",
        "Il fait noir le matin.\nTranscription / seconde écoute : « fait voir le » / « fait noir le »",
        "Il fait noir le matin.\n« Transcription » / « seconde écoute »\n- « fait voir le » / « fait noir le »",
        "Il fait noir le matin.\n\n- « fait voir le » / « fait noir le, »",
        "Il fait noir le matin.\nPassages entendus autrement par une seconde écoute du même audio :\n- « fait voir le » / « fait noir le »",
    ])
    func echoedPassagesAreDropped(reply: String) {
        let hearings = [LocalDivergence(heard: "fait voir le", local: "fait noir le")]
        #expect(CorrectionPrompt.dropEchoedHearings(reply, hearings: hearings, fallback: "Il fait voir le matin.")
                == "Il fait noir le matin.")
    }

    @Test func dictatedTextAboutHearingsIsKept() {
        let hearings = [LocalDivergence(heard: "fait voir le", local: "fait noir le")]
        // Sans passage donné en indice, une ligne entre guillemets reste.
        #expect(CorrectionPrompt.dropEchoedHearings("Choisis :\n« oui » / « non »", hearings: [], fallback: "choisis oui non")
                == "Choisis :\n« oui » / « non »")
        // Une ligne qui ne reprend aucun passage reste.
        #expect(CorrectionPrompt.dropEchoedHearings("Choisis :\n« oui » / « non »", hearings: hearings, fallback: "choisis")
                == "Choisis :\n« oui » / « non »")
        // Une dictée qui parle elle-même de la seconde écoute garde sa dernière ligne.
        let spoken = "Le bloc s'appelle\nTranscription / seconde écoute"
        #expect(CorrectionPrompt.dropEchoedHearings(spoken, hearings: hearings,
                                                    fallback: "le bloc s'appelle transcription seconde écoute") == spoken)
        // Un texte ordinaire ne bouge pas, et une réponse faite seulement de l'écho rend la transcription.
        #expect(CorrectionPrompt.dropEchoedHearings("Il fait noir le matin.", hearings: hearings, fallback: "x")
                == "Il fait noir le matin.")
        #expect(CorrectionPrompt.dropEchoedHearings("Transcription / seconde écoute :\n« fait voir le » / « fait noir le »",
                                                    hearings: hearings, fallback: "Il fait voir le matin.")
                == "Il fait voir le matin.")
    }

    @Test func aWordTakenFromTheSecondHearingIsNotAnInvention() {
        let corrected = FidelityGuard.check(transcript: "Il fait voir le matin, c'est un souci, tu vois.",
                                            corrected: "Il fait noir le matin, si tu as un souci, tu vois.",
                                            otherHearings: ["fait noir le", "matin, si t'as un"])
        #expect(corrected == "Il fait noir le matin, si tu as un souci, tu vois.")
    }

    @Test func divergencesAgreedOnByBothCloudTranscribersAreFilteredOut() {
        let file = "Voici le compte rendu détaillé de chantier pour quatre mille euros."
        let stream = "Voici le compte rendu détaillé de chantier pour 4 000 euros."
        let hearing = "Voici le contenu détaillé de janvier pour quatre mille euros."
        let unfiltered = LocalHearing.divergences(transcript: file, hearing: hearing, knownWord: known)
        #expect(!unfiltered.isEmpty)
        let guarded = LocalHearing.divergences(transcript: file, hearing: hearing, knownWord: known, agreedWith: stream)
        #expect(guarded.isEmpty)

        // Si le flux avait un autre mot sur ce passage, la divergence locale reste proposée.
        let disagreedStream = "Voici le compte rendu détaillé de quartiers pour 4 000 euros."
        let kept = LocalHearing.divergences(transcript: file, hearing: hearing, knownWord: known, agreedWith: disagreedStream)
        #expect(kept.map(\.heard).contains("de chantier pour"))
    }
}
