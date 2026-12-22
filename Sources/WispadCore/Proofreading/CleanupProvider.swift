import Foundation

/// Un service de correction : tout ce qui le distingue des autres tient ici (adresse, format, réglages, clé). Un service
/// compatible OpenAI s'ajoute par une entrée de `all`, sans toucher à l'envoi, aux relais ni aux sondes.
public struct CleanupProvider: Sendable {
    public enum Format: Sendable {
        /// « /chat/completions », comme OpenAI.
        case chat
        /// API Messages d'Anthropic.
        case messages

        var path: String { self == .chat ? "chat/completions" : "messages" }
    }

    /// Compte de sa clé dans l'app, et son nom affiché.
    public let account: String
    public let name: String
    public let api: UsageAPI
    /// Racine de son API ; nil pour le modèle local, dont la « clé » est l'adresse.
    let base: URL?
    var format = Format.chat
    /// Forme de ses clés. OpenAI prend les « sk- » qu'aucun autre service ne reconnaît.
    var keyPattern: String?
    /// Page où créer une clé.
    public var keyPage: URL?
    /// En-têtes propres au service, en plus de la clé.
    var headers: @Sendable (_ model: String, _ language: DictationLanguage) -> [String: String] = { _, _ in [:] }
    /// Réglage de réflexion d'une correction rapide, selon le modèle ; nil s'il n'en prend pas.
    var reasoning: @Sendable (_ model: String) -> String? = { _ in nil }
    /// Réglages du corps au format OpenAI : plafond de jetons, température, réflexion.
    var settings: @Sendable (_ maxTokens: Int, _ reasoning: String?) -> [String: Any] = { limit, _ in ["max_tokens": limit, "temperature": 0] }
    /// Les compteurs d'un flux se demandent. OpenRouter les donne toujours, un serveur local peut refuser la demande.
    var asksStreamUsage = true
    /// Champ de l'usage qui donne le prix de l'appel, en dollars ; nil : il se calcule au tarif publié.
    var costField: String?
    /// Offre gratuite comptée au jour le jour : une seule correction par dictée, sur le texte final.
    public var isFrugal = false
    /// Chemin gratuit qui confirme une clé.
    var keyCheck = "models"
    /// Le sélecteur propose toute sa liste de modèles, pas seulement ceux d'origine.
    var listsModels = true

    /// Ses appels ne coûtent rien : modèle de ce Mac, ou offre gratuite.
    public var isFree: Bool { base == nil || isFrugal }
    /// Adresse gratuite qui dit si une clé est acceptée ; nil pour le modèle local, qui n'en a pas.
    public var keyCheckURL: URL? { url(keyCheck) }

    /// Adresse d'une ressource de l'API ; nil si le modèle local n'a pas d'adresse valable.
    func url(_ path: String, key: String = "") -> URL? {
        (base ?? TextCleaner.localBase(key))?.appendingPathComponent(path)
    }

    public static func of(account: String) -> CleanupProvider? { all.first { $0.account == account } }
    static func of(_ api: UsageAPI) -> CleanupProvider? { all.first { $0.api == api } }

    /// Nom de chaque service, à part : Consommation le lit pour des milliers d'appels.
    static let names = Dictionary(uniqueKeysWithValues: all.map { ($0.api, $0.name) })

    /// Dans l'ordre des menus.
    public static let all: [CleanupProvider] = [
        CleanupProvider(
            account: CleanupModel.deepSeekAccount, name: "DeepSeek", api: .deepSeekCleanup,
            base: URL(string: "https://api.deepseek.com")!,
            keyPattern: "^sk-[0-9a-fA-F]{32}$", keyPage: URL(string: "https://platform.deepseek.com/api_keys"),
            settings: { limit, _ in ["max_tokens": limit, "temperature": 0, "thinking": ["type": "disabled"]] }
        ),
        CleanupProvider(
            account: ProviderID.openAI.rawValue, name: ProviderID.openAI.displayName, api: .openAICleanup,
            base: URL(string: "https://api.openai.com/v1")!,
            keyPattern: "^sk-", keyPage: URL(string: "https://platform.openai.com/api-keys"),
            reasoning: openAIReasoning,
            settings: { limit, effort in effort.map { ["max_completion_tokens": limit, "reasoning_effort": $0] } ?? ["max_completion_tokens": limit] }
        ),
        CleanupProvider(
            account: ProviderID.xai.rawValue, name: ProviderID.xai.displayName, api: .xaiCleanup,
            base: URL(string: "https://api.x.ai/v1")!,
            keyPattern: "^(?i)xai-", keyPage: URL(string: "https://console.x.ai"),
            headers: { ["x-grok-conv-id": TextCleaner.grokConversationID(api: .xaiCleanup, model: $0, language: $1)] },
            reasoning: grokReasoning,
            settings: { limit, effort in
                var body: [String: Any] = ["max_tokens": limit, "temperature": 0]
                body["reasoning_effort"] = effort
                return body
            }
        ),
        CleanupProvider(
            account: CleanupModel.anthropicAccount, name: "Anthropic", api: .anthropicCleanup,
            base: URL(string: "https://\(AnthropicAPI.host)/v1")!, format: .messages,
            keyPattern: "^sk-ant-", keyPage: URL(string: "https://platform.claude.com/settings/keys"),
            headers: { _, _ in ["anthropic-version": AnthropicAPI.version] },
            reasoning: AnthropicAPI.thinking
        ),
        CleanupProvider(
            account: CleanupModel.openRouterAccount, name: "OpenRouter", api: .openRouterCleanup,
            base: URL(string: "https://openrouter.ai/api/v1")!,
            keyPattern: "^sk-or-", keyPage: URL(string: "https://openrouter.ai/keys"),
            reasoning: { _ in "none" },
            settings: { limit, effort in
                var body: [String: Any] = ["max_tokens": limit, "temperature": 0]
                body["reasoning"] = effort.map { ["effort": $0] }
                // Le même hébergeur d'abord, à chaque fois : il garde la consigne en cache. Jamais un hébergeur qui garde les textes.
                body["provider"] = ["order": ["baseten", "fireworks", "particle-ai"], "allow_fallbacks": true, "data_collection": "deny"] as [String: Any]
                return body
            },
            // Sa liste compte des centaines de modèles, et se lit sans clé : elle ne confirme rien.
            asksStreamUsage: false, costField: "cost", keyCheck: "key", listsModels: false
        ),
        CleanupProvider(
            account: CleanupModel.groqAccount, name: "Groq", api: .groqCleanup,
            base: URL(string: "https://api.groq.com/openai/v1")!,
            keyPattern: "^gsk_", keyPage: URL(string: "https://console.groq.com/keys"),
            reasoning: { _ in "low" },
            settings: { limit, effort in
                // Ce modèle réfléchit toujours un peu, et sa réflexion compte dans le plafond.
                var body: [String: Any] = ["max_completion_tokens": limit + 500, "temperature": 0]
                body["reasoning_effort"] = effort
                return body
            },
            isFrugal: true, listsModels: false
        ),
        CleanupProvider(account: CleanupModel.localAccount, name: "Local", api: .localCleanup, base: nil, asksStreamUsage: false)
    ]

    @Sendable private static func grokReasoning(_ model: String) -> String? {
        let lower = model.lowercased()
        if lower.contains("non-reasoning") { return nil }
        if lower.hasPrefix("grok-4.3") { return "none" }
        if lower.hasPrefix("grok-2") || (lower.hasPrefix("grok-3") && !lower.contains("mini")) { return nil }
        return "low"
    }

    @Sendable private static func openAIReasoning(_ model: String) -> String? {
        let lower = model.lowercased()
        if lower.range(of: #"^o\d"#, options: .regularExpression) != nil { return "low" }
        guard lower.hasPrefix("gpt-") else { return lower.hasPrefix("chatgpt") ? nil : "none" }
        let version = lower.dropFirst(4).prefix { $0.isNumber || $0 == "." }.split(separator: ".")
        guard let major = version.first.flatMap({ Int($0) }) else { return nil }
        let minor = version.dropFirst().first.flatMap { Int($0) } ?? 0
        if major < 5 { return nil }
        if major == 5 && minor == 0 { return "minimal" }
        return "none"
    }
}

extension UsageAPI {
    /// Appel de correction, chez l'un des services de la table.
    public var isCleanup: Bool { CleanupProvider.names[self] != nil }
}
