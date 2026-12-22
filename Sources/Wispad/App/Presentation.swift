import Foundation
import WispadCore

// Libellés traduits des types du cœur, qui ne porte aucun texte d'interface.

extension UsageAPI {
    /// Le service, puis ce qu'il a fait.
    var label: String {
        switch self {
        case .xaiStreaming: return String(localized: "xAI · transcription en direct")
        case .xaiFile: return String(localized: "xAI · transcription de fichier")
        case .openAIStreaming: return String(localized: "OpenAI · transcription en direct")
        case .openAIFile: return String(localized: "OpenAI · transcription de fichier")
        case .localCleanup: return String(localized: "Modèle de ce Mac · relecture")
        case .typesafeJudge: return String(localized: "TypeSafe · dictionnaire")
        default: return String(localized: "\(provider) · relecture")
        }
    }
}

extension OutputMuteMode {
    var label: String {
        switch self {
        case .speakersOnly: return String(localized: "Haut-parleurs seulement")
        case .always: return String(localized: "Toujours, casque compris")
        }
    }
}

extension RetentionMode {
    var label: String {
        switch self {
        case .deleteOnSuccess: return String(localized: "Supprimer après une insertion réussie")
        case .temporary: return String(localized: "Conserver temporairement")
        case .keepWithHistory: return String(localized: "Conserver avec l'historique")
        }
    }
}

extension DictationLanguage {
    var label: String {
        self == .auto ? String(localized: "Automatique") : title
    }
}

extension DictationRecord {
    /// Qui a transcrit, en clair : « xAI », « OpenAI » ou « Ce Mac ».
    var providerLabel: String {
        provider == SpeechRequest.thisMac ? String(localized: "Ce Mac") : ProviderID(rawValue: provider)?.displayName ?? provider
    }
}

