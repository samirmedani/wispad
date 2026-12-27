import Foundation

/// Accord de ce qui se rapporte à la personne qui dicte (« je suis allée » ou « je suis allé ») : l'oreille ne fait pas
/// la différence, rien dans la voix ne le dit. Réglage « Quand tu parles de toi » : Homme, Femme, ou selon la phrase.
public enum SpeakerAgreement: String, Codable, CaseIterable, Sendable {
    /// Comportement d'origine : rien n'est accordé après coup.
    case asHeard
    case feminine
    case masculine

    /// Règle de la consigne, en français seulement (l'anglais n'accorde pas ces mots).
    func instructions(english: Bool) -> String {
        guard !english else { return "" }
        switch self {
        case .asHeard:
            return ""
        case .feminine:
            return "- Accord : la personne qui dicte est une femme. Tout participe/adjectif qui se rapporte à « je/me/moi » s'écrit au féminin, même entendu au masculin (« je suis allée », « je suis contente », « ça m'a énervée ») ; jamais sur un autre sujet, dans une citation ou devant COD."
        case .masculine:
            return "- Accord : la personne qui dicte est un homme. Tout participe/adjectif qui se rapporte à « je/me/moi » s'écrit au masculin, même entendu au féminin (« je suis allé », « je suis content », « ça m'a énervé ») ; jamais sur un autre sujet ou dans une citation."
        }
    }
}
