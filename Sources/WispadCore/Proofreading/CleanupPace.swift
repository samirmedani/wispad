import Foundation

/// Durée normale d'une correction par un modèle : un temps fixe (réseau, premier mot), puis le temps d'écrire le texte. Elle
/// dit quand un appel est en retard, et lequel de deux services est le plus rapide.
public struct CleanupPace: Equatable, Sendable {
    /// Temps fixe, en millisecondes : un appel sur deux fait mieux que `typical`, neuf sur dix font mieux que `slow`.
    public var typical: Double
    public var slow: Double

    public init(typical: Double, slow: Double) {
        self.typical = typical
        self.slow = slow
    }

    /// Écriture : 3,1 à 4,2 ms par jeton selon le modèle rapide, sur 22 000 appels (décembre 2026).
    static let millisecondsPerToken = 3.5
    static let bytesPerToken = 3.3
    /// Appels lus par modèle, du plus récent au plus ancien, et le nombre qu'il en faut pour juger.
    static let sample = 40
    static let minimumSample = 10

    /// Tant qu'un modèle n'a pas assez servi sur ce Mac : durées mesurées depuis la France (décembre 2026).
    public static let known: [String: CleanupPace] = [
        CleanupModel.deepSeek: CleanupPace(typical: 600, slow: 1_050),
        CleanupModel.claudeHaiku: CleanupPace(typical: 740, slow: 950),
        CleanupModel.openAIFallback: CleanupPace(typical: 710, slow: 1_050),
        "gpt-5.6-luna": CleanupPace(typical: 1_500, slow: 2_150)
    ]

    /// `events` : du plus récent au plus ancien.
    public static func measure(_ events: some Sequence<UsageEvent>) -> [String: CleanupPace] {
        var fixed: [String: [Double]] = [:]
        for event in events where event.succeeded && event.tokens.output > 0 && event.latencyMs > 0 && event.api.isCleanup {
            guard fixed[event.model, default: []].count < sample else { continue }
            fixed[event.model, default: []].append(max(0, Double(event.latencyMs) - millisecondsPerToken * Double(event.tokens.output)))
        }
        return fixed.compactMapValues { values in
            guard values.count >= minimumSample else { return nil }
            let sorted = values.sorted()
            return CleanupPace(typical: sorted[sorted.count / 2], slow: sorted[sorted.count * 9 / 10])
        }
    }

    /// Secondes au-delà desquelles la correction d'un texte de cette taille est en retard.
    func patience(bytes: Int) -> Double {
        (slow + Self.millisecondsPerToken * Double(bytes) / Self.bytesPerToken) / 1_000
    }
}
