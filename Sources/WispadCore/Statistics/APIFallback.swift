import Foundation

public enum FallbackStage: String, Sendable {
    case transcription
    case correction
    case dictionary
}

public enum FallbackReason: String, Sendable {
    case requestFailed
    case servicePaused
}

/// Décrit le transfert vers l'API de l'événement qui porte cette métadonnée.
/// Aucun texte dicté ni contenu d'erreur fournisseur n'est conservé ici.
public struct APIFallback: Equatable, Sendable {
    public var fromAPI: UsageAPI
    public var stage: FallbackStage
    public var reason: FallbackReason

    public init(fromAPI: UsageAPI, stage: FallbackStage, reason: FallbackReason) {
        self.fromAPI = fromAPI
        self.stage = stage
        self.reason = reason
    }
}
