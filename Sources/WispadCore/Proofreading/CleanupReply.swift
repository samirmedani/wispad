import Foundation

/// Réponse d'un service de correction, lue ligne par ligne ou d'un bloc, au format OpenAI ou Messages d'Anthropic. Elle ne
/// sert qu'une fois sa raison de fin reçue : une connexion coupée laisse un texte qui se lit bien, sans sa suite.
struct CleanupReply {
    private(set) var text = ""
    private(set) var tokens: TokenUsage?
    /// Prix de l'appel en dollars, si le service le donne.
    private(set) var cost: Double?
    /// Le modèle répond : du texte, une réflexion ou sa fin.
    private(set) var started = false
    /// Nombre d'avancées reçues (texte, réflexion, fin, compteurs) : dit à la surveillance si la réponse vit encore.
    private(set) var moves = 0
    private let anthropic: Bool
    private let costField: String?
    private var stop: String?
    private var closed = false
    /// Anthropic donne l'entrée au début du message et la sortie à la fin.
    private var input: Int?, cacheRead = 0, cacheWrite = 0, output = 0

    /// Raisons de fin, tous services confondus, qui laissent un texte sans sa suite ou un refus.
    private static let truncations: Set<String> = ["length", "max_tokens", "model_context_window_exceeded"]
    private static let refusals: Set<String> = ["refusal", "content_filter", "insufficient_system_resource", "error"]

    init(anthropic: Bool, costField: String? = nil) {
        self.anthropic = anthropic
        self.costField = costField
    }

    /// La réponse est finie : il ne lui manque au plus que ses compteurs.
    var isComplete: Bool { stop != nil || closed }
    var isWriting: Bool { !text.isEmpty }

    /// Lit une ligne du flux ; vrai quand le service n'enverra plus rien. « event: » et les lignes qui commencent par
    /// « : » (OpenRouter en envoie pour garder la connexion) ne disent rien.
    mutating func read(_ line: String) throws -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("data:") else { return false }
        let payload = trimmed.dropFirst(5).trimmingCharacters(in: .whitespaces)
        if payload == "[DONE]" { closed = true }
        guard !closed, let chunk = (try? JSONSerialization.jsonObject(with: Data(payload.utf8))) as? [String: Any] else { return closed }
        if anthropic { try readMessages(chunk) } else { try readChat(chunk) }
        return closed
    }

    /// Lit une réponse complète, sans flux.
    mutating func read(whole data: Data) throws {
        closed = true
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return }
        guard anthropic else { return try readChat(object) }
        let reply = AnthropicAPI.reply(object)
        tokens = reply.tokens
        stop = reply.stopReason
        add(reply.text)
    }

    /// Le texte, seulement s'il est entier. `allowTruncated` : un contrôle ou un avis se contente du début.
    func result(allowTruncated: Bool) throws -> TextCleaner.Reply {
        guard isComplete else { throw Self.bad("Correction coupée en route") }
        if let stop, Self.refusals.contains(stop) { throw Self.bad("Correction refusée par le service") }
        let truncated = stop.map(Self.truncations.contains) == true
        guard isWriting || (truncated && allowTruncated) else { throw Self.bad("Réponse de correction vide") }
        if truncated, !allowTruncated { throw Self.bad("Correction tronquée") }
        return TextCleaner.Reply(content: text, tokens: tokens, cost: cost)
    }

    private mutating func add(_ piece: String?) {
        guard let piece, !piece.isEmpty else { return }
        text += piece
        advance()
    }

    private mutating func advance() {
        started = true
        moves += 1
    }

    private mutating func readChat(_ chunk: [String: Any]) throws {
        let usage = chunk["usage"] as? [String: Any]
        if let parsed = TokenUsage.parse(usage) {
            tokens = parsed
            moves += 1
        }
        if let costField, let price = usage?[costField] as? Double, price.isFinite, price >= 0 { cost = price }
        if let error = chunk["error"], !(error is NSNull) {
            throw SpeechError.failure(Self.cause(error), "Erreur annoncée par le service de correction")
        }
        guard let choice = (chunk["choices"] as? [[String: Any]])?.first else { return }
        // « message » : réponse d'un bloc, y compris d'un serveur local à qui l'on demandait un flux.
        let part = choice["delta"] as? [String: Any] ?? choice["message"] as? [String: Any]
        add(part?["content"] as? String)
        if let thought = (part?["reasoning_content"] ?? part?["reasoning"]) as? String, !thought.isEmpty { advance() }
        if let reason = choice["finish_reason"] as? String, !reason.isEmpty {
            stop = reason
            advance()
        }
    }

    private mutating func readMessages(_ chunk: [String: Any]) throws {
        for event in AnthropicAPI.event(chunk) {
            switch event {
            case .text(let piece): add(piece)
            case .thinking: advance()
            case .stop(let reason):
                stop = reason
                advance()
            case .usage(let newInput, let read, let write, let out):
                if let newInput { input = newInput }
                if let read { cacheRead = read }
                if let write { cacheWrite = write }
                if let out { output = out }
                // Écriture en cache comptée au tarif d'entrée, comme dans `TokenUsage.parseAnthropic`.
                tokens = input.map { TokenUsage(input: $0, cachedInput: cacheRead, output: output).adding(TokenUsage(input: cacheWrite)) }
                moves += 1
            case .error(let type):
                throw SpeechError.failure(Self.cause(["type": type]), "Erreur annoncée par le service de correction")
            case .done: closed = true
            }
        }
    }

    /// Cause d'une erreur annoncée dans la réponse : un code HTTP, ou un nom (« overloaded_error », « rate_limit_exceeded »).
    static func cause(_ error: Any) -> APIFailureCause {
        let details = error as? [String: Any]
        if let status = details?["code"] as? Int, status >= 400 { return APIFailureCause.status(status) }
        let name = ["type", "code"].compactMap { details?[$0] as? String }.joined(separator: " ").lowercased()
        if name.contains("rate_limit") { return .rateLimited }
        return ["overloaded", "api_error", "server", "unavailable"].contains(where: name.contains) ? .serverError : .refused
    }

    private static func bad(_ message: String) -> SpeechError { .failure(.badResponse, message) }
}
