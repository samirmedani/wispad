import Testing
@testable import WispadCore

/// Mots corrigés à la main dans un texte dicté : le premier tri ne perd aucun nom ni terme technique.
struct LearningPrefilterTests {
    /// Exemples inventés. « terraforme » → « Terraform » passait pour un simple accord et n'était jamais appris.
    @Test(arguments: [
        ("Sidance", "Seedance"), ("open router", "OpenRouter"), ("claudeflare", "Cloudflare"), ("grafanna", "Grafana"),
        ("kubermetes", "Kubernetes"), ("terraforme", "Terraform"), ("supabaze", "Supabase"), ("postgress", "PostgreSQL"),
        ("revencat", "RevenueCat"), ("hugingface", "Hugging Face"), ("swift ui", "SwiftUI"), ("figema", "Figma"),
    ])
    func aCorrectedNameIsNeverDropped(heard: String, corrected: String) {
        let inserted = "Nous utilisons \(heard) dans ce projet."
        let candidates = CorrectionLearner.candidates(inserted: inserted, before: inserted,
                                                      after: "Nous utilisons \(corrected) dans ce projet.", known: [])
        #expect(candidates.map(\.corrected).contains(corrected))
    }
}
