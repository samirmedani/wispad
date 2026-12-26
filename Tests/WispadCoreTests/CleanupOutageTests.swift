import Foundation
import Testing
@testable import WispadCore

/// Correction quand un service se coupe, se fige ou ne répond pas : rien n'est perdu, et le relais prend la suite.
struct CleanupOutageTests {
    private typealias Stub = CleanupServiceStub
    private let sentence = "On a rendez-vous avec la fleuriste jeudi matin pour choisir les bouquets de la salle, puis on passe voir le traiteur."

    /// Régression : une connexion fermée avant la fin donnait un texte de dix mots sur vingt-deux, collé comme complet.
    @Test(arguments: [CleanupChoice.automatic, .claudeHaiku])
    func aReplyCutOnTheWayGoesToTheRelay(_ choice: CleanupChoice) async {
        let half = String(sentence.prefix(60))
        let stub = Stub([
            Stub.deepSeek: [.init(lines: choice == .automatic ? Stub.chat(half, stop: nil) : Stub.chat(sentence))],
            Stub.anthropic: [.init(lines: Stub.messages(half, stop: nil))],
            Stub.openAI: [.init(lines: Stub.chat(sentence))]
        ])
        let outcome = await stub.clean(sentence, speech: Stub.speech(choice: choice))
        #expect(outcome.text == sentence)
        #expect(outcome.fallback == (choice == .automatic ? "OpenAI" : "DeepSeek"))
        #expect(outcome.failedUsages.map(\.failureCause) == [.badResponse])
        #expect(!outcome.uncorrected)
    }

    /// Le service a tout dit mais ne raccroche pas : son texte sert sans attendre le délai total.
    @Test func aFinishedReplyServesEvenIfTheConnectionStaysOpen() async {
        let lines = Stub.chat(sentence).filter { !$0.contains("DONE") }
        let stub = Stub([Stub.deepSeek: [.init(lines: lines, staysOpen: true)]])
        let outcome = await stub.clean(sentence)
        #expect(outcome.text == sentence)
        #expect(outcome.usage?.api == .deepSeekCleanup && outcome.usage?.succeeded == true)
        #expect(stub.calls(Stub.openAI).isEmpty)
    }

    /// Régression : après le premier mot, plus rien ne surveillait la réponse avant le délai total (22 s ici).
    @Test func aReplyFrozenAfterItsFirstWordsGoesToTheRelay() async throws {
        let long = Array(repeating: "Le jardinier taille la haie du parc.", count: 440).joined(separator: " ")
        let stub = Stub([
            Stub.deepSeek: [.init(lines: Stub.chat(long, stop: nil, words: 6), staysOpen: true)],
            Stub.openAI: [.init(lines: [Stub.line(["choices": [["delta": ["content": long], "finish_reason": "stop"]]]), "data: [DONE]"])]
        ])
        let outcome = await stub.clean(long)
        #expect(outcome.fallback == "OpenAI")
        let frozen = try #require(outcome.failedUsages.first)
        #expect(frozen.failureCause == .timeout)
        #expect(frozen.latencyMs < 10_000)
    }

    /// Une réponse lente mais régulière n'est pas figée.
    @Test func aSlowButSteadyReplyIsKept() async {
        let stub = Stub([Stub.deepSeek: [.init(lines: Stub.chat("Le train part à midi."), gap: 0.1)]])
        let outcome = await stub.clean("Le train part à midi.")
        #expect(outcome.fallback == nil)
        #expect(outcome.usage?.succeeded == true)
    }

    /// Régression : au-delà de 4 096 jetons, une très longue dictée revenait coupée, puis refusée par les deux services.
    @Test func aVeryLongDictationLeavesRoomForItsWholeReply() async {
        let stub = Stub([Stub.deepSeek: [.init(lines: Stub.chat("Fin."))]])
        _ = await stub.clean(String(repeating: "mot ", count: 7_500).trimmingCharacters(in: .whitespaces))
        #expect((stub.calls.first?.json["max_tokens"] as? Int ?? 0) > 14_000)
        _ = await stub.clean(String(repeating: "mot ", count: 20_000).trimmingCharacters(in: .whitespaces))
        #expect(stub.calls.last?.json["max_tokens"] as? Int == TextCleaner.maximumTokens)
    }

    /// Régression : sans réponse, le texte brut partait sans dates, montants ni grammaire écrite.
    @Test func withoutAnyReplyTheFinishOfThisMacStillApplies() async {
        let heard = "Faut payer 25 euros avant midi."
        let stub = Stub([Stub.deepSeek: [.init(status: 503)], Stub.openAI: [.init(status: 500)]])
        let outcome = await stub.clean(heard)
        #expect(outcome.text.hasPrefix("Il faut payer 25") && outcome.text.hasSuffix("€ avant midi."))
        #expect(outcome.uncorrected)
        #expect(outcome.usage?.failureCause == .serverError && outcome.failedUsages.count == 1)
        // Relecture coupée dans Réglages : les mots dits, mis en forme, et rien à signaler.
        let off = await stub.clean(heard, enabled: false)
        #expect(off.text == TextCleaner.asSaid(heard, request: CorrectionRequest(transcript: heard)) && !off.uncorrected)
        #expect(off.text.contains("25"))
    }

    /// Une dictée annulée n'est pas une panne : rien à annoncer, et l'appel coupé ne compte pas contre le service.
    @Test func aCancelledCorrectionIsNotAnOutage() async {
        let stub = Stub([Stub.deepSeek: [.init(lines: Stub.chat("Le"), staysOpen: true)]])
        let task = Task { await stub.clean(sentence) }
        while stub.calls.isEmpty { await Task.yield() }
        task.cancel()
        let outcome = await task.value
        #expect(!outcome.uncorrected)
        #expect(outcome.usage?.failureCause == .cancelled)
        #expect(stub.calls(Stub.openAI).isEmpty)
    }
}
