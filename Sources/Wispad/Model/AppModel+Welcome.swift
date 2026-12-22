import Foundation
import WispadCore

/// Configuration guidée du premier lancement.
extension AppModel {
    /// « Revoir la configuration » (Réglages) : le parcours complet, sans rien effacer ; on peut le quitter.
    func replayOnboarding() {
        onboarding?.suspend()
        onboarding = OnboardingController(model: self, step: .welcome, replay: true)
        open(.welcome)
    }

    /// Fin (ou abandon d'une configuration rejouée) : la fenêtre principale revient, ou les réglages demandés.
    func completeOnboarding(opening pane: SettingsPane? = nil) {
        onboarding?.suspend()
        onboarding = nil
        settings.onboardingCompleted = true
        settings.onboardingResume = ""
        saveSettings()
        open(pane.map { .settings($0) } ?? .main(.dictations))
    }

    /// Issue de la dernière dictée terminée (maintien ou mains libres), sans aucun texte : l'essai du premier
    /// lancement y lit la réussite ou la cause d'un échec.
    struct DictationCompletion: Equatable {
        var serial: Int
        var outcome: DictationOutcome
        var dictationID: String?
    }

    func noteCompletion(_ trace: DictationTrace) {
        guard trace.origin != .retry else { return }
        lastCompletion = DictationCompletion(serial: (lastCompletion?.serial ?? 0) + 1, outcome: trace.outcome, dictationID: trace.dictationID)
    }
}
