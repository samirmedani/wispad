import Foundation
import Testing
@testable import WispadCore

/// Tests unitaires ciblés sur le catalogue/tarifs (Grok 4.20 non-reasoning, DeepSeek V4 Pro,
/// reasoningEffort Grok 4.3), le bug « To » de `FidelityGuard` et les correctifs Opt V3.1.
struct OptV3AndFidelityRegressionTests {
    @Test func polishedEnglishDoesNotRevertGoingToViaTerabyteAbbreviation() {
        // Régression corrigée : « To » (Téraoctet) ne doit jamais traiter « to » minuscule comme terme technique.
        let heard = "I'm gonna check the build today."
        let corrected = "I am going to check the build today."
        let guarded = FidelityGuard.check(transcript: heard, corrected: corrected, keepRegister: false)
        #expect(guarded == corrected)

        // En revanche « To » majuscule ou précédé d'un chiffre reste protégé.
        #expect(FidelityGuard.check(transcript: "disque de quatre téraoctets", corrected: "Disque de 4 To.") == "Disque de 4 To.")
        #expect(FidelityGuard.check(transcript: "Capacité en To.", corrected: "Capacité en To.") == "Capacité en To.")

        // « To » en début de phrase sans chiffre qui précède ne doit pas être confondu avec Téraoctet.
        let sentenceInitialEnglish = "To manage the build settings and ship the app today."
        #expect(FidelityGuard.check(transcript: "gérer the build settings and ship the app today.",
                                    corrected: sentenceInitialEnglish,
                                    keepRegister: false) == sentenceInitialEnglish)
    }

    @Test func catalogExposesNonReasoningGrokAndUpdatedTokenRates() {
        #expect(CleanupChoice.grokNonReasoning.rawValue == "grok-4.20-0309-non-reasoning")
        #expect(CleanupChoice.models.contains(.grokNonReasoning))

        #expect(TextModelCatalog.reasoningEffort(api: .xaiCleanup, model: "grok-4.3") == "none")
        #expect(TextModelCatalog.reasoningEffort(api: .xaiCleanup, model: "grok-4.20-0309-non-reasoning") == nil)
        #expect(TextModelCatalog.reasoningEffort(api: .xaiCleanup, model: "grok-3") == nil)
        #expect(TextModelCatalog.reasoningEffort(api: .xaiCleanup, model: "grok-4.7") == "low")

        let xaiRate = Pricing.tokenRate(model: "grok-4.20-0309-non-reasoning", at: Date())
        #expect(xaiRate == Pricing.TokenRate(input: 1.25, cachedInput: 0.20, output: 2.50))

        // DeepSeek V4 Pro : 1.32 / 0.044 / 3.96 en heures pleines (9h-12h et 14h-18h UTC+8), moitié prix hors pointe.
        let chinaTZ = TimeZone(secondsFromGMT: 8 * 3_600)!
        var peakComponents = DateComponents(year: 2026, month: 10, day: 22, hour: 10, minute: 0)
        peakComponents.timeZone = chinaTZ
        let peakDate = Calendar(identifier: .gregorian).date(from: peakComponents)!
        var offPeakComponents = DateComponents(year: 2026, month: 10, day: 22, hour: 20, minute: 0)
        offPeakComponents.timeZone = chinaTZ
        let offPeakDate = Calendar(identifier: .gregorian).date(from: offPeakComponents)!

        let peakRate = Pricing.tokenRate(model: "deepseek-v4-pro", at: peakDate)
        #expect(peakRate == Pricing.TokenRate(input: 1.32, cachedInput: 0.044, output: 3.96))
        let offPeakRate = Pricing.tokenRate(model: "deepseek-v4-pro", at: offPeakDate)
        #expect(offPeakRate == Pricing.TokenRate(input: 0.66, cachedInput: 0.022, output: 1.98))
    }

    @Test func optV31PatchesAndSystemPrefixInvarianceHold() {
        #expect(CorrectionPrompt.system.contains("jamais « fixé »/« fixe » ; « j'ai fixe » → « j'ai fix »"))
        #expect(CorrectionPrompt.system.contains("« fixé un rdv »"))
        #expect(CorrectionPrompt.system.contains("« le mot … »"))
        #expect(CorrectionPrompt.system.contains("« le mot exemple fait débat » → « Le mot « exemple » fait débat. »"))
        #expect(CorrectionPrompt.system(for: CorrectionRequest(transcript: "x")).contains("durées en heures/minutes"))
        #expect(CorrectionPrompt.system(for: CorrectionRequest(transcript: "x")).contains("« deux heures de route » → « 2 heures de route »"))
    }
}
