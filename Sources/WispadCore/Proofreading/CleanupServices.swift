import Foundation

public enum CleanupModel {
    /// DeepSeek V4.1 Flash, sans raisonnement : environ 0,8 s par correction.
    public static let deepSeek = "deepseek-flash"
    public static let deepSeekAccount = "deepseek"
    /// Relais OpenAI quand DeepSeek ne répond pas : moins d'une seconde par correction.
    public static let openAIFallback = "gpt-5.4-mini"
    /// Claude (Anthropic), par l'API Messages : Haiku 5.5, le plus rapide, sans réflexion pour une correction.
    public static let anthropicAccount = "anthropic"
    public static let claudeHaiku = "claude-haiku-5-5"
    /// OpenRouter : le même DeepSeek Flash, chez des hébergeurs qui ne gardent pas les textes.
    public static let openRouterAccount = "openrouter"
    public static let openRouterDeepSeek = "deepseek/deepseek-v4.1-flash-1214"
    /// Groq : gratuit sans carte bancaire, dans la limite d'un quota par minute et par jour.
    public static let groqAccount = "groq"
    public static let groqOSS = "openai/gpt-oss-120b"
    /// Serveur de modèles sur ce Mac, compatible OpenAI (Ollama, LM Studio, llama.cpp…) : sa « clé » est son adresse.
    public static let localAccount = "local"
    public static let ollamaURL = "http://localhost:11434/v1"
    public static let lmStudioURL = "http://localhost:1234/v1"
}

/// Modèle de correction, ou son relais, choisi dans Moteurs. Automatique : l'ordre des clés actives
/// (DeepSeek, OpenAI, puis le fournisseur de voix, sinon tout autre service). « off » : aucun relais. Tout modèle de texte
/// d'une clé se choisit : les six premiers modèles d'origine gardent leur nom seul (réglages déjà enregistrés), les autres
/// s'écrivent « compte/modèle » (« openai/gpt-4.1-mini »).
public struct CleanupChoice: RawRepresentable, Hashable, Codable, Sendable {
    public let rawValue: String

    public static let automatic = CleanupChoice(uncheckedRawValue: "auto")
    public static let off = CleanupChoice(uncheckedRawValue: "off")
    public static let deepSeekFlash = CleanupChoice(uncheckedRawValue: "deepseek-flash")
    public static let openAIMini = CleanupChoice(uncheckedRawValue: "gpt-5.4-mini")
    public static let openAILuna = CleanupChoice(uncheckedRawValue: "gpt-5.6-luna")
    public static let grokNonReasoning = CleanupChoice(uncheckedRawValue: "grok-4.20-0309-non-reasoning")
    public static let grok = CleanupChoice(uncheckedRawValue: "grok-4.7")
    public static let claudeHaiku = CleanupChoice(uncheckedRawValue: CleanupModel.claudeHaiku)
    public static let openRouterDeepSeek = CleanupChoice(uncheckedRawValue: "\(CleanupModel.openRouterAccount)/\(CleanupModel.openRouterDeepSeek)")
    public static let groqOSS = CleanupChoice(uncheckedRawValue: "\(CleanupModel.groqAccount)/\(CleanupModel.groqOSS)")

    /// Les modèles d'origine, recommandés, sans « automatique » ni « aucun ».
    public static let models: [CleanupChoice] = [.deepSeekFlash, .openAIMini, .openAILuna, .grokNonReasoning, .grok,
                                                 .claudeHaiku, .openRouterDeepSeek, .groqOSS]

    /// Comptes dont un modèle de texte peut corriger.
    public static let accounts = CleanupProvider.all.map(\.account)

    private init(uncheckedRawValue: String) {
        rawValue = uncheckedRawValue
    }

    /// nil pour une valeur inconnue (réglage d'une version future) : le réglage revient alors à sa valeur par défaut.
    public init?(rawValue: String) {
        if rawValue == "auto" || rawValue == "off" || Self.models.contains(where: { $0.rawValue == rawValue }) {
            self.rawValue = rawValue
            return
        }
        guard let slash = rawValue.firstIndex(of: "/"),
              Self.accounts.contains(String(rawValue[..<slash])),
              !rawValue[rawValue.index(after: slash)...].trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        self.rawValue = rawValue
    }

    /// Un modèle d'un compte : son nom d'origine s'il en a un, sinon « compte/modèle ».
    public init(account: String, model: String) {
        if let known = Self.models.first(where: { $0.account == account && $0.model == model }) {
            self = known
        } else {
            rawValue = "\(account)/\(model)"
        }
    }

    /// Un service de correction déjà résolu (« OpenAI », « gpt-4.1-mini ») ; nil si son fournisseur est inconnu.
    public init?(providerName: String, model: String) {
        guard let account = Self.accounts.first(where: { Self.providerName(account: $0) == providerName }) else { return nil }
        self.init(account: account, model: model)
    }

    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        guard let choice = CleanupChoice(rawValue: raw) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Modèle de correction inconnu"))
        }
        self = choice
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }

    /// Compte de la clé qui sert ce modèle ; nil pour l'automatique et « aucun ».
    public var account: String? {
        switch rawValue {
        case "auto", "off": return nil
        case "deepseek-flash": return CleanupModel.deepSeekAccount
        case "gpt-5.4-mini", "gpt-5.6-luna": return ProviderID.openAI.rawValue
        case "grok-4.7", "grok-4.20-0309-non-reasoning": return ProviderID.xai.rawValue
        case CleanupModel.claudeHaiku: return CleanupModel.anthropicAccount
        default: return rawValue.split(separator: "/", maxSplits: 1).first.map(String.init)
        }
    }

    /// Identifiant du modèle chez son fournisseur ; nil pour l'automatique et « aucun ».
    public var model: String? {
        guard account != nil else { return nil }
        guard let slash = rawValue.firstIndex(of: "/") else { return rawValue }
        return String(rawValue[rawValue.index(after: slash)...])
    }

    /// Le même choix, ou le modèle recommandé de son fournisseur si le sien est arrêté.
    public var replacingRetired: CleanupChoice {
        guard let model, TextModelCatalog.isRetired(model) else { return self }
        return Self.models.first { $0.account == account } ?? .automatic
    }

    /// Fournisseur du modèle, en clair ; nil pour l'automatique et « aucun ».
    public var providerName: String? {
        account.flatMap(Self.providerName(account:))
    }

    public static func providerName(account: String) -> String? { CleanupProvider.of(account: account)?.name }
}

/// Ce qui distingue l'API Messages d'Anthropic des API compatibles OpenAI : version demandée en en-tête, sans
/// laquelle chaque appel est refusé (liste des modèles et vérification de la clé comprises).
public enum AnthropicAPI {
    public static let host = "api.anthropic.com"
    public static let version = "2026-10-21"
    public static let messagesURL = URL(string: "https://\(host)/v1/messages")!
    public static let modelsURL = URL(string: "https://\(host)/v1/models")!

    /// Ajoute la version de l'API à une requête vers Anthropic ; les autres ne changent pas.
    public static func prepare(_ request: inout URLRequest) {
        guard request.url?.host == host else { return }
        request.setValue(version, forHTTPHeaderField: "anthropic-version")
    }

    /// Réglage de réflexion d'une correction rapide : coupée chez les modèles connus pour l'accepter, sinon réduite au plus bas
    /// (« low » : effort minimal), que tout modèle récent accepte. Sonnet 5.5 refuse « disabled » mais accepte
    /// « between_tools », qui n'en fait aucune sans outil.
    static func thinking(model: String) -> String? {
        let name = TextModelCatalog.undated(model.lowercased()) ?? model.lowercased()
        // Avant Claude 5 : pas de réflexion sans la demander.
        guard !name.hasPrefix("claude-3"), let major = name.split(separator: "-").dropFirst(2).first.flatMap({ Int($0) }), major >= 5 else { return nil }
        switch name {
        case "claude-haiku-5-5", "claude-sonnet-5", "claude-opus-5": return "disabled"
        case "claude-sonnet-5-5": return "between_tools"
        default: return "low"
        }
    }

    /// Corps de la requête Messages : la consigne en cache (elle se répète d'une dictée à l'autre), la dictée en
    /// message utilisateur. Aucun réglage d'échantillonnage : refusé sur la version 2026-10-21.
    static func body(system: String, user: String, model: String, maxTokens: Int, thinking: String?,
                     stream: Bool) -> [String: Any] {
        var body: [String: Any] = [
            "model": model,
            "max_tokens": maxTokens,
            "system": [["type": "text", "text": system, "cache_control": ["type": "ephemeral"]]],
            "messages": [["role": "user", "content": user]]
        ]
        switch thinking {
        case "low": body["output_config"] = ["effort": "low"]
        case let type?: body["thinking"] = ["type": type]
        case nil: break
        }
        if stream { body["stream"] = true }
        return body
    }

    /// Texte, raison d'arrêt et usage d'une réponse Messages complète (sans flux).
    static func reply(_ object: [String: Any]?) -> (text: String?, stopReason: String?, tokens: TokenUsage?) {
        let blocks = object?["content"] as? [[String: Any]]
        let text = blocks.map { list in
            list.filter { $0["type"] as? String == "text" }.compactMap { $0["text"] as? String }.joined()
        }
        return (text, object?["stop_reason"] as? String, TokenUsage.parseAnthropic(object?["usage"] as? [String: Any]))
    }

    /// Un événement du flux Messages, lu depuis sa ligne « data: ».
    enum StreamEvent: Equatable {
        /// Morceau du texte corrigé.
        case text(String)
        /// Réflexion en cours : le modèle répond, sans texte encore.
        case thinking
        /// Fin du message : raison d'arrêt (« end_turn », « max_tokens », « refusal »…).
        case stop(String)
        /// Compteurs mis à jour (le début du message donne l'entrée, la fin la sortie).
        case usage(input: Int?, cacheRead: Int?, cacheWrite: Int?, output: Int?)
        /// Erreur annoncée dans le flux (« overloaded_error »…).
        case error(String)
        case done
    }

    static func event(_ chunk: [String: Any]) -> [StreamEvent] {
        switch chunk["type"] as? String {
        case "message_start":
            guard let usage = (chunk["message"] as? [String: Any])?["usage"] as? [String: Any] else { return [] }
            return [usageEvent(usage)]
        case "content_block_delta":
            let delta = chunk["delta"] as? [String: Any]
            switch delta?["type"] as? String {
            case "text_delta": return [.text(delta?["text"] as? String ?? "")]
            case "thinking_delta", "signature_delta": return [.thinking]
            default: return []
            }
        case "message_delta":
            var events: [StreamEvent] = []
            if let usage = chunk["usage"] as? [String: Any] { events.append(usageEvent(usage)) }
            if let reason = (chunk["delta"] as? [String: Any])?["stop_reason"] as? String { events.append(.stop(reason)) }
            return events
        case "message_stop":
            return [.done]
        case "error":
            return [.error((chunk["error"] as? [String: Any])?["type"] as? String ?? "error")]
        default:
            return []
        }
    }

    private static func usageEvent(_ usage: [String: Any]) -> StreamEvent {
        .usage(input: TokenUsage.nonnegativeInteger(usage["input_tokens"]),
               cacheRead: TokenUsage.nonnegativeInteger(usage["cache_read_input_tokens"]),
               cacheWrite: TokenUsage.nonnegativeInteger(usage["cache_creation_input_tokens"]),
               output: TokenUsage.nonnegativeInteger(usage["output_tokens"]))
    }
}

/// Un service de correction de la chaîne d'une dictée : « DeepSeek », « deepseek-flash », et s'il est le relais.
public struct CleanupService: Equatable, Sendable {
    public var provider: String
    public var model: String
    /// Relais : ne sert que si le service placé avant n'a pas répondu (ou est en pause).
    public var isRelay: Bool

    public init(provider: String, model: String, isRelay: Bool = false) {
        self.provider = provider
        self.model = model
        self.isRelay = isRelay
    }

    /// « DeepSeek deepseek-flash ».
    public var label: String { "\(provider) \(model)" }
}

extension TextCleaner {
    /// Une destination possible pour un appel de correction.
    struct Route: Sendable {
        var api: UsageAPI
        var model: String
        var url: URL
        var key: String
        var provider: String
        /// Relais : ne sert que si un service placé avant n'a pas répondu, ou tarde.
        var isFallback: Bool
        /// Le modèle a déjà refusé son réglage de réflexion.
        var refusesReasoning = false
    }

    /// Services de correction dans l'ordre : le modèle choisi dans Moteurs s'il a sa clé (sinon le premier de
    /// l'ordre automatique), puis le relais choisi s'il a sa clé (aucun avec `.off`, l'ordre automatique avec
    /// `.automatic`), sans doublon. Un service en pause passe après les autres, où qu'il soit, pour ne pas faire attendre
    /// chaque dictée.
    static func routes(_ speech: SpeechRequest) -> [Route] {
        let automatic = automaticRoutes(speech)
        var candidates = [modelRoute(speech.cleanupChoice, key: speech.chosenCleanupKey) ?? automatic.first].compactMap { $0 }
        switch speech.cleanupRelay {
        case .automatic: candidates += automatic
        case .off: break
        default: candidates += [modelRoute(speech.cleanupRelay, key: speech.relayCleanupKey)].compactMap { $0 }
        }
        var routes: [Route] = []
        for route in candidates where !routes.contains(where: { $0.api == route.api && $0.model == route.model }) {
            var placed = route
            placed.isFallback = !routes.isEmpty
            placed.refusesReasoning = speech.refusedReasoning.contains(route.model)
            routes.append(placed)
        }
        let paused = routes.filter { speech.pausedCleanups.contains($0.api) }
        return routes.filter { !speech.pausedCleanups.contains($0.api) } + paused
    }

    /// Un modèle choisi dans Moteurs, avec la clé de son fournisseur ; nil en automatique, sans relais ou sans clé.
    static func modelRoute(_ choice: CleanupChoice, key: String?) -> Route? {
        guard let key, !key.isEmpty, let service = choice.account.flatMap(CleanupProvider.of(account:)), let model = choice.model,
              let url = service.url(service.format.path, key: key) else { return nil }
        // La « clé » du modèle local est l'adresse de son serveur : jamais envoyée.
        return Route(api: service.api, model: model, url: url, key: service.base == nil ? "" : key, provider: service.name, isFallback: false)
    }

    /// Adresse d'un serveur local compatible OpenAI (« http://localhost:11434/v1 »), sans « / » final ; nil si ce n'est
    /// pas une adresse http(s).
    public static func localBase(_ text: String) -> URL? {
        var trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasSuffix("/") { trimmed.removeLast() }
        guard let url = URL(string: trimmed), let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
              url.host?.isEmpty == false else { return nil }
        return url
    }

    /// Ordre automatique : DeepSeek, puis OpenAI (gpt-5.4-mini), puis le modèle du fournisseur vocal. Sans aucun des trois, le
    /// premier service dont la clé est là : une clé Groq, gratuite, suffit à corriger.
    static func automaticRoutes(_ speech: SpeechRequest) -> [Route] {
        var routes = [modelRoute(.deepSeekFlash, key: speech.cleanupKey)].compactMap { $0 }
        if let relay = modelRoute(.openAIMini, key: speech.fallbackKey) {
            routes.append(relay)
        } else if routes.isEmpty || speech.provider == .xai {
            let voice = CleanupChoice(account: speech.provider.rawValue, model: speech.provider.defaultCleanupModel)
            routes += [modelRoute(voice, key: speech.apiKey)].compactMap { $0 }
        }
        if routes.isEmpty, let other = CleanupChoice.models.lazy.compactMap({ choice in
            modelRoute(choice, key: choice.account.flatMap { speech.cleanupKeys[$0] })
        }).first {
            routes.append(other)
        }
        return routes
    }

    /// Le service qui corrigerait maintenant compte ses corrections au jour le jour : une seule par dictée.
    public static func isFrugal(_ speech: SpeechRequest) -> Bool {
        routes(speech).first.flatMap { CleanupProvider.of($0.api) }?.isFrugal == true
    }

    /// La correction de cette dictée, en clair : services essayés dans l'ordre (« DeepSeek deepseek-flash ») et
    /// attente maximale avant d'insérer le texte brut (hors allongement des longues dictées).
    public static func plan(_ speech: SpeechRequest) -> (steps: [String], maxSeconds: Double) {
        let chain = Self.services(speech)
        let each = chain.count == 1 ? singleRouteSeconds : perRouteSeconds
        return (chain.map(\.label), each * Double(chain.count))
    }

    /// Les deux services au plus qu'une dictée essaie, dans l'ordre (Moteurs, mots appris).
    public static func services(_ speech: SpeechRequest) -> [CleanupService] {
        routes(speech).prefix(2).map { CleanupService(provider: $0.provider, model: $0.model, isRelay: $0.isFallback) }
    }
}
