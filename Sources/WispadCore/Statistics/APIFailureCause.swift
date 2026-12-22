import Foundation

/// Pourquoi un appel à un fournisseur n'a pas abouti, lu dans l'erreur reçue (code HTTP, erreur réseau du Mac, délai).
/// Seule la catégorie est gardée : jamais le texte de l'erreur, ni la demande, ni la réponse.
public enum APIFailureCause: String, CaseIterable, Codable, Sendable {
    /// Le Mac n'avait pas internet : aucune connexion, connexion perdue, nom du service introuvable.
    case offline
    /// Le fournisseur n'a pas répondu à temps.
    case timeout
    /// Service en panne ou injoignable : erreur 5xx, connexion refusée par le serveur.
    case serverError
    /// Limite de requêtes ou quota atteint : erreur 429.
    case rateLimited
    /// Clé refusée, crédit épuisé ou accès interdit : erreurs 401, 402, 403.
    case keyRejected
    /// Demande refusée pour une autre raison : autre erreur 4xx, erreur annoncée dans le flux.
    case refused
    /// Réponse vide, tronquée ou illisible.
    case badResponse
    /// Arrêté par Wispad ou par l'utilisateur (dictée annulée, trop courte) : pas un échec du fournisseur.
    case cancelled

    public static func status(_ code: Int) -> APIFailureCause {
        switch code {
        case 401, 402, 403: return .keyRejected
        case 408: return .timeout
        case 429: return .rateLimited
        case 500...599: return .serverError
        case 400...499: return .refused
        default: return .badResponse
        }
    }

    public static func classify(_ error: Error) -> APIFailureCause {
        if let speech = error as? SpeechError, case .failure(let cause, _) = speech { return cause }
        if error is CancellationError { return .cancelled }
        if let url = error as? URLError { return classify(url.code) }
        let ns = error as NSError
        if ns.domain == NSURLErrorDomain { return classify(URLError.Code(rawValue: ns.code)) }
        return .badResponse
    }

    static func classify(_ code: URLError.Code) -> APIFailureCause {
        switch code {
        case .cancelled: return .cancelled
        case .timedOut: return .timeout
        case .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed, .internationalRoamingOff,
             .cannotFindHost, .dnsLookupFailed, .callIsActive:
            return .offline
        case .cannotConnectToHost, .badServerResponse, .secureConnectionFailed: return .serverError
        case .userAuthenticationRequired, .userCancelledAuthentication: return .keyRejected
        default: return .badResponse
        }
    }
}
