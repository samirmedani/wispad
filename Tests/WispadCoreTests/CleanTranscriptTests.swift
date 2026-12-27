import Testing
@testable import WispadCore

/// Règle « déjà propre » : ce qu'elle accepte, et chaque raison d'appeler quand même le modèle.
struct CleanTranscriptTests {
    private func doubt(_ text: String, twice: Bool = true, known: Bool = true, _ change: (inout CorrectionRequest) -> Void = { _ in }) -> CleanTranscript.Doubt? {
        var request = CorrectionRequest(transcript: text, language: .auto)
        change(&request)
        return CleanTranscript.doubt(text, request: request, heardTwice: twice) { known || $0 != "grelinette" }
    }

    @Test(arguments: [
        "Je passe te voir demain matin avant le travail.", "Est-ce que tu as reçu le colis ?", "Il ne faut pas oublier le parapluie.",
        "Quelqu'un a laissé la fenêtre ouverte dans la cuisine.", "Il y a un paquet pour toi.", "S'il faut partir plus tôt, je ne dirai rien.",
        "The meeting starts right after lunch.", "Je range la grelinette dans la cabane.",
    ]) func aShortCleanSentenceIsAccepted(_ text: String) {
        #expect(doubt(text) == nil)
    }

    private static let reasons: [(String, CleanTranscript.Doubt)] = [
        ("Je passe te voir demain. Tu seras là ?", .sentences), ("je passe te voir demain.", .capital), ("Je passe te voir demain", .ending),
        ("Je passe te voir demain…", .ending), ("Rappelle-moi dans trois jours.", .number), ("Le train part à 8 h.", .number),
        ("Range la boîte B dans la cave.", .letter), ("Je passe euh demain matin.", .hesitation), ("On part mardi, pardon, mercredi.", .repair),
        ("Je pense que que tout est prêt.", .repetition), ("Je trouve pas les clés.", .negation), ("Faut prévenir le gardien.", .impersonal),
        ("Y a du monde devant la porte.", .impersonal), ("J'suis devant la porte.", .oral), ("Il a répondu demain matin.", .quote),
        ("Prends « la grande » boîte.", .quote), ("Prends du pain, du lait, du beurre.", .list), ("Les volets sont fermés.", .homophone),
    ]

    @Test(arguments: reasons) func anythingElseCallsTheModel(_ text: String, _ expected: CleanTranscript.Doubt) {
        #expect(doubt(text) == expected)
    }

    @Test func whatSurroundsTheSentenceCounts() {
        let text = "Je range la grelinette dans la cabane."
        #expect(doubt(text, twice: false) == .hearings)
        #expect(doubt(text, known: false) == .spelling)
        #expect(doubt(text) { $0.localDivergences = [LocalDivergence(heard: "la cabane", local: "la cabine")] } == .hearings)
        #expect(doubt(text) { $0.alternativeTranscript = "Je range la grelinette dans la cabine." } == .hearings)
        #expect(doubt(text) { $0.commandSelection = "Un texte choisi." } == .command)
        #expect(doubt(text) { $0.tone = .polished } == .tone)
        #expect(doubt(text) { $0.textBeforeCursor = "Bonjour Claire," } == .cursor)
        #expect(doubt(text) { $0.textBeforeCursor = "Bonjour Claire.\n" } == nil)
        #expect(doubt(Array(repeating: "Je range la cabane avec Claire", count: 5).joined(separator: " ") + ".") == .length)
    }

    private func needsNoModel(_ text: String, known: Bool = true, _ change: (inout CorrectionRequest) -> Void = { _ in }) -> Bool {
        var request = CorrectionRequest(transcript: text, language: .french)
        change(&request)
        return CleanTranscript.needsNoModel(text, request: request) { known || $0 != "grelinette" }
    }

    /// Une réponse de quelques mots, déjà propre, n'attend pas le modèle.
    @Test func aVeryShortCleanDictationSkipsTheModel() {
        for text in ["Oui.", "Merci beaucoup.", "Oui, vas-y.", "Tu arrives ce soir ?", "Je range la cabane."] {
            #expect(needsNoModel(text), "\(text)")
            #expect(needsNoModel(text) { $0.tone = .casual }, "\(text)")
        }
    }

    @Test func anythingToFixStillCallsTheModel() {
        for text in ["Je range la cabane demain matin.", "Faut partir.", "Je sais pas.", "Rappelle dans trois jours.", "Il a dit bonjour.", "bonjour", "Euh, oui."] {
            #expect(!needsNoModel(text), "\(text)")
        }
        #expect(!needsNoModel("Range la grelinette.", known: false))
        #expect(!needsNoModel("Merci beaucoup.") { $0.tone = .polished })
        #expect(!needsNoModel("Merci beaucoup.") { $0.commandSelection = "Un texte choisi." })
        #expect(!needsNoModel("La cabane.") { $0.localDivergences = [LocalDivergence(heard: "la cabane", local: "la cabine")] })
    }
}
