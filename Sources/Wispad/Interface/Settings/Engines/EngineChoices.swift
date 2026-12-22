import Foundation
import LocalVoice
import WispadCore

/// Règles des choix du volet Moteurs : un modèle dont la clé n'est pas active ne se choisit pas ; prendre pour la voix le
/// fournisseur de secours fait de l'ancien le secours (`selectProvider`) ; un modèle de relecture ne se secourt pas lui-même.
extension AppModel {
    /// Voix : fournisseur et modèle, si la clé de ce fournisseur est active.
    func chooseVoice(_ provider: ProviderID, model id: String) {
        guard hasKey(provider) else { return }
        selectProvider(provider)
        settings.liveModel = id
        saveSettings()
    }

    /// Relais de la voix : ce Mac, un modèle de l'autre fournisseur si sa clé est active, ou `AppSettings.voiceRelayOff`.
    func chooseVoiceRelay(_ choice: String) {
        switch choice {
        case AppSettings.voiceRelayOff: break
        case AppSettings.voiceRelayMac: guard VoiceModel.runsWell else { return }
        default: guard hasKey(settings.provider.other) else { return }
        }
        settings.voiceRelay = choice
        saveSettings()
        followVoice()
    }

    /// Correction : « Automatique », ou un modèle dont la clé est active.
    func chooseCleanup(_ choice: CleanupChoice) {
        guard choice.account.map({ hasKey(account: $0) }) ?? true else { return }
        settings.cleanupChoice = choice
        if settings.cleanupRelay == choice { settings.cleanupRelay = .off }
        saveSettings()
    }

    /// Relais de la correction : « Aucun relais », ou un modèle dont la clé est active.
    func chooseCleanupRelay(_ choice: CleanupChoice) {
        guard choice == .off || (choice.account.map { hasKey(account: $0) } ?? false) else { return }
        settings.cleanupRelay = choice
        saveSettings()
    }
}

// MARK: - Noms et prix

/// « xAI », « OpenAI », « DeepSeek »… ou « Sur ce Mac ».
enum ProviderName {
    static func of(_ account: String) -> String {
        account == CleanupModel.localAccount ? String(localized: "Sur ce Mac") : APIKeys.title(account)
    }
}

extension CleanupService {
    /// Compte de la clé qui sert ce service ; nil pour un fournisseur inconnu.
    var account: String? {
        CleanupChoice.accounts.first { CleanupChoice.providerName(account: $0) == provider }
    }

    /// « DeepSeek Flash », ou « OpenAI gpt-4.1-mini » pour un modèle sans nom lisible.
    var readable: String { CleanupModelText.label(provider: provider, model: model) }
}

/// Textes d'un modèle de relecture : nom lisible, rapidité et prix.
enum CleanupModelText {
    /// Les modèles d'origine ont un nom lisible ; les autres gardent leur identifiant chez le fournisseur.
    static func name(_ model: String) -> String {
        switch model {
        case CleanupModel.deepSeek: return "DeepSeek Flash"
        case CleanupModel.openAIFallback: return "GPT-5.4 mini"
        case "gpt-5.6-luna": return "GPT-5.6 Luna"
        case "grok-4.20-0309-non-reasoning": return "Grok 4.20"
        case "grok-4.7": return "Grok 4.7"
        case CleanupModel.claudeHaiku: return "Claude Haiku 5.5"
        case CleanupModel.openRouterDeepSeek: return "DeepSeek Flash (OpenRouter)"
        case CleanupModel.groqOSS: return "GPT-OSS 120B"
        default: return model
        }
    }

    /// « DeepSeek Flash » pour un modèle d'origine, « OpenAI gpt-4.1-mini » pour les autres.
    static func label(provider: String, model: String) -> String {
        let readable = name(model)
        return readable == model ? "\(provider) \(model)" : readable
    }

    /// « 0,9 s chez toi · 0,05 $ les 100 dictées ».
    static func facts(_ model: String, account: String, measured: Int?) -> String {
        "\(speed(model, measured: measured)) · \(price(model, account: account))"
    }

    /// « 0,05 $ les 100 dictées », « Gratuit, sur ce Mac »… ou « Prix inconnu ».
    private static func price(_ model: String, account: String) -> String {
        if account == CleanupModel.localAccount { return String(localized: "Gratuit, sur ce Mac") }
        if CleanupProvider.of(account: account)?.isFree == true { return String(localized: "Gratuit, avec un quota par jour") }
        guard let cost = TextModelCatalog.costPerHundred(model) else { return String(localized: "Prix inconnu") }
        return String(localized: "\(MoneyFormat.price(cost)) les 100 dictées")
    }

    /// « 0,9 s chez toi », mesuré sur tes dictées, sinon « Rapide », « Moyen » ou « Lent » d'après son nom.
    private static func speed(_ model: String, measured: Int?) -> String {
        if let measured {
            let seconds = max(0.1, Double(measured) / 1_000).formatted(.number.precision(.fractionLength(1)).locale(appLocale))
            return String(localized: "\(seconds) s chez toi")
        }
        switch TextModelCatalog.speed(model) {
        case .fast: return String(localized: "Rapide")
        case .balanced: return String(localized: "Moyen")
        case .slow: return String(localized: "Lent")
        }
    }
}
