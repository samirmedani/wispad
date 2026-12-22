import Foundation

/// Juge qui a fait entrer un mot appris au dictionnaire. Fournisseur et modèle sont ceux de l'appel qui a tranché, jamais une
/// valeur fixe : un mot appris après un changement de clé porte le modèle qui a répondu pour lui.
public struct DictionaryJudge: Equatable, Sendable {
    public enum Kind: String, CaseIterable, Sendable {
        /// Le service de relecture.
        case correctionModel = "model"
        /// Ce Mac, sans service (`LocalTermJudge`).
        case thisMac = "mac"
        /// Jev (TypeSafe), service retiré dans Wispad 1.0 : des mots appris avant le portent encore.
        case jev
    }

    public var kind: Kind
    /// Fournisseur appelé : « DeepSeek », « OpenAI », « xAI »…
    public var provider: String
    /// Modèle qui a répondu : « deepseek-flash », « gpt-5.4-mini »…
    public var model: String

    public init(kind: Kind, provider: String, model: String) {
        self.kind = kind
        self.provider = provider
        self.model = model
    }
}

/// Qui a ajouté un mot au dictionnaire.
public enum DictionaryOrigin: Equatable, Sendable {
    /// Mot ajouté avant le suivi de l'origine : l'historique ne dit pas de façon sûre qui l'a ajouté.
    case unknown
    /// Mot ajouté à la main dans l'écran Dictionnaire.
    case user
    /// Mot appris d'une correction faite juste après une dictée, retenu par ce juge.
    case learned(DictionaryJudge)

    /// Juge d'un mot appris ; nil pour un mot ajouté à la main ou d'origine inconnue.
    public var judge: DictionaryJudge? {
        if case .learned(let judge) = self { return judge }
        return nil
    }

    public var isLearned: Bool { judge != nil }
}

/// D'où vient un terme, en plus de qui l'a décidé (`DictionaryOrigin`).
public enum DictionarySource: String, CaseIterable, Sendable {
    /// Corrigé à la main dans le champ, juste après une dictée.
    case fieldCorrection = "field"
    /// Réparé par la correction dans plusieurs dictées (`DictionaryInsights`).
    case repeatedFix = "fix"
    /// Ajouté depuis les suggestions de l'écran Dictionnaire.
    case suggestion
    /// Nom écrit de plusieurs façons dans les dictées : la graphie marquée, retenue par le juge.
    case spelling
}

extension DictionaryOrigin {
    static let userValue = "user"

    /// Colonne `origin` de la table `dictionary` : `user`, ou le type du juge ; NULL pour une origine inconnue.
    var storedValue: String? {
        switch self {
        case .unknown: return nil
        case .user: return Self.userValue
        case .learned(let judge): return judge.kind.rawValue
        }
    }

    /// Lecture tolérante : une valeur inconnue (écrite par une version plus récente) ou un juge incomplet
    /// donnent une origine inconnue, jamais une erreur.
    init(stored: String?, provider: String?, model: String?) {
        if stored == Self.userValue {
            self = .user
            return
        }
        guard let stored, let kind = DictionaryJudge.Kind(rawValue: stored),
              let provider, !provider.isEmpty, let model, !model.isEmpty else {
            self = .unknown
            return
        }
        self = .learned(DictionaryJudge(kind: kind, provider: provider, model: model))
    }
}
