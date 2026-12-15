import Foundation
import Testing
@testable import WispadCore

struct SelectionCommandTests {
    @Test func spokenInstructionsAreRecognized() {
        for command in ["Reformule plus poliment.", "Traduis en anglais", "Peux-tu résumer en deux lignes ?",
                        "Rends-le plus court.", "Mets ça en liste.", "Make it shorter.", "Translate to French",
                        "OK, corrige les fautes.", "S'il te plaît, simplifie."] {
            #expect(SelectionCommand.isCommand(command), "\(command)")
        }
    }

    @Test func ordinaryDictationIsNotACommand() {
        for text in ["Je reformulerai demain.", "Rendez-vous à 15 h.", "Mets-toi à l'aise.", "Make sure it builds.",
                     "Le résumé est prêt.", "Bonjour à tous", ""] {
            #expect(!SelectionCommand.isCommand(text), "\(text)")
        }
    }

    @Test func commandPromptCarriesTheWholeSelection() {
        var request = CorrectionRequest(transcript: "Traduis en anglais.", structureDictation: true)
        request.commandSelection = "Bonjour à tous.\n- un\n- deux"
        #expect(CorrectionPrompt.system(for: request).contains("Tu modifies un texte sélectionné"))
        let user = CorrectionPrompt.userText(request)
        #expect(user.contains("Consigne : Traduis en anglais."))
        #expect(user.contains("Bonjour à tous.\n- un\n- deux"))
        #expect(!user.contains("Vocabulaire technique"))
    }
}

struct DictationToneTests {
    @Test func naturalAndCasualHaveDistinctWrittenContracts() {
        #expect(DictationTone.natural.instructions(english: false).contains("négation certaine"))
        #expect(!DictationTone.casual.instructions(english: false).contains("Français écrit naturel"))

        var request = CorrectionRequest(transcript: "la porte ferme pas")
        let naturalSystem = CorrectionPrompt.system(for: request)
        #expect(CorrectionPrompt.userText(request).contains("Mode: ton=naturel"))
        request.tone = .casual
        // Le préfixe système reste invariant pour le cache ; seul Mode change dans userText.
        #expect(CorrectionPrompt.system(for: request) == naturalSystem)
        #expect(CorrectionPrompt.userText(request).contains("Mode: ton=détendu"))
    }

    @Test func toneIsAddedInTheDictationLanguage() {
        var request = CorrectionRequest(transcript: "t'as vu ?")
        request.tone = .polished
        #expect(CorrectionPrompt.userText(request).contains("Mode: ton=soigné"))
        request.language = .english
        request.tone = .casual
        #expect(CorrectionPrompt.userText(request).contains("Mode: tone=casual"))
    }
}
