import Foundation
import os

/// Envoi des corrections : connexions, requêtes et lecture des réponses, en flux ou non.
extension TextCleaner {
    /// Transport substituable dans les tests : aucune clé ni requête réelle n'est nécessaire.
    typealias HTTPTransport = @Sendable (URLRequest) async throws -> (Data, URLResponse)
    typealias StreamTransport = @Sendable (URLRequest) async throws -> (AsyncThrowingStream<String, Error>, URLResponse)

    static let webSocketRouter = WebSocketDelegateRouter()
    static let sharedSession: URLSession = {
        let config = Network.configuration()
        config.httpMaximumConnectionsPerHost = 6
        return URLSession(configuration: config, delegate: webSocketRouter, delegateQueue: nil)
    }()

    static let httpTransport: HTTPTransport = { try await sharedSession.data(for: $0) }
    static let liveStreamTransport: StreamTransport = { request in
        let (bytes, response) = try await sharedSession.bytes(for: request)
        let stream = AsyncThrowingStream<String, Error> { continuation in
            let task = Task {
                do {
                    for try await line in bytes.lines {
                        continuation.yield(line)
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
        return (stream, response)
    }

    private final class LockedDict<Value>: @unchecked Sendable {
        private let lock = NSLock()
        private var storage: [String: Value] = [:]

        func withLock<R>(_ body: (inout [String: Value]) -> R) -> R {
            lock.withLock { body(&storage) }
        }
    }

    final class PrewarmTracker: @unchecked Sendable {
        private let history = LockedDict<Date>()

        func filterDue(_ hosts: [(String, URL)], now: Date, ignoreCooldown: Bool, cooldown: TimeInterval) -> [(String, URL)] {
            history.withLock { map in
                hosts.filter { host, _ in
                    if !ignoreCooldown, let previous = map[host],
                       now.timeIntervalSince(previous) < cooldown {
                        return false
                    }
                    map[host] = now
                    return true
                }
            }
        }

        func reset() {
            history.withLock { $0.removeAll() }
        }
    }

    private static let sharedPrewarm = PrewarmTracker()
    static let prewarmCooldownSeconds: TimeInterval = 60

    private static let grokConversationIDs = LockedDict<String>()

    static func grokConversationID(api: UsageAPI, model: String, language: DictationLanguage) -> String {
        let key = "\(api.rawValue)|\(model)|\(language.rawValue)"
        return grokConversationIDs.withLock { map in
            if let existing = map[key] { return existing }
            let created = UUID().uuidString.lowercased()
            map[key] = created
            return created
        }
    }

    /// Préchauffe les connexions TLS vers les hôtes de correction et de transcription en parallèle de la parole.
    /// Idempotent (`HEAD`), 0 jeton, 0 USD, borné à une fois toutes les 60 s par hôte.
    public static func prewarm(for speech: SpeechRequest) {
        let requests = makePrewarmRequests(for: speech, now: Date())
        guard !requests.isEmpty else { return }
        for request in requests {
            Task.detached(priority: .utility) {
                _ = try? await httpTransport(request)
            }
        }
    }

    static func makePrewarmRequests(
        for speech: SpeechRequest,
        now: Date = Date(),
        ignoreCooldown: Bool = false,
        tracker: PrewarmTracker = sharedPrewarm
    ) -> [URLRequest] {
        var hosts: [(String, URL)] = []
        for route in routes(speech).prefix(2) {
            guard let host = route.url.host, let scheme = route.url.scheme,
                  let root = URL(string: "\(scheme)://\(host)\(route.url.port.map { ":\($0)" } ?? "")/") else { continue }
            if !hosts.contains(where: { $0.0 == host }) {
                hosts.append((host, root))
            }
        }
        if !speech.isLocal, !speech.apiKey.isEmpty {
            let speechURL: URL = speech.provider == .xai
                ? URL(string: "https://api.x.ai/")!
                : URL(string: "https://api.openai.com/")!
            if let host = speechURL.host, !hosts.contains(where: { $0.0 == host }) {
                hosts.append((host, speechURL))
            }
        }
        let dueHosts = tracker.filterDue(hosts, now: now, ignoreCooldown: ignoreCooldown, cooldown: prewarmCooldownSeconds)
        return dueHosts.map { _, url in
            var req = URLRequest(url: url)
            req.httpMethod = "HEAD"
            req.timeoutInterval = 3
            return req
        }
    }

    /// Chaque requête commencée garde son usage, même si sa réponse n'est pas utilisable.
    /// Les seules données conservées ici sont les compteurs et la destination de l'appel.
    final class RequestLog: @unchecked Sendable {
        private let lock = NSLock()
        private var recorded: [UsageEvent] = []

        var events: [UsageEvent] { lock.withLock { recorded } }

        func begin(route: Route, fallback: APIFallback?, retryOf: String?) -> String {
            var usage = TextCleaner.event(route: route, started: Date(), tokens: nil, succeeded: false, fallback: fallback)
            usage.retryOf = retryOf
            lock.withLock { recorded.append(usage) }
            return usage.id
        }

        func finish(id: String, route: Route, tokens: TokenUsage?, cost: Double? = nil, succeeded: Bool, cause: APIFailureCause? = nil,
                    retryAfter: Double? = nil) {
            lock.withLock {
                guard let index = recorded.firstIndex(where: { $0.id == id }) else { return }
                let previous = recorded[index]
                var usage = TextCleaner.event(route: route, started: previous.createdAt, tokens: tokens, cost: cost,
                                             succeeded: succeeded, fallback: previous.fallback)
                usage.id = id
                usage.retryOf = previous.retryOf
                usage.failureCause = succeeded ? nil : cause
                usage.retryAfter = retryAfter
                recorded[index] = usage
            }
        }

        private func update(_ route: Route, _ change: (inout UsageEvent) -> Void) {
            lock.withLock {
                for index in recorded.indices where recorded[index].api == route.api && recorded[index].model == route.model { change(&recorded[index]) }
            }
        }

        /// Délai de Wispad dépassé : l'appel en cours de ce service a été coupé (annulé) faute de réponse à temps.
        func markTimedOut(_ route: Route) {
            update(route) { if !$0.succeeded, $0.failureCause == nil || $0.failureCause == .cancelled { $0.failureCause = .timeout } }
        }

        /// L'appel de ce relais a fini par remplacer un service en panne.
        func attribute(_ fallback: APIFallback, to route: Route) {
            update(route) { if $0.fallback == nil { $0.fallback = fallback } }
        }

        /// Ce service n'a pas répondu, pour une autre raison qu'un arrêt voulu.
        func hasFailed(_ route: Route) -> Bool {
            let calls = events.filter { $0.api == route.api && $0.model == route.model }
            return !calls.contains(where: \.succeeded) && calls.contains { $0.failureCause != nil && $0.failureCause != .cancelled }
        }

        /// L'appel qui a servi, ou le dernier essayé, puis les autres.
        func outcome(served: String?) -> (usage: UsageEvent?, others: [UsageEvent]) {
            var others = events
            guard let index = others.firstIndex(where: { $0.id == served }) ?? others.indices.last else { return (nil, []) }
            return (others.remove(at: index), others)
        }
    }

    static func isCancellation(_ error: Error) -> Bool {
        Task.isCancelled || error is CancellationError || (error as? URLError)?.code == .cancelled
    }

    /// `cost` : prix donné par le service, plus juste que le tarif publié.
    static func event(route: Route, started: Date, tokens: TokenUsage?, cost: Double? = nil, succeeded: Bool? = nil,
                      fallback: APIFallback? = nil) -> UsageEvent {
        let latency = Int(Date().timeIntervalSince(started) * 1_000)
        let succeeded = succeeded ?? (tokens != nil)
        return UsageEvent(
            createdAt: started,
            api: route.api,
            model: route.model,
            tokens: tokens ?? TokenUsage(),
            costUSD: CleanupProvider.of(route.api)?.isFree == true ? 0
                : cost ?? tokens.flatMap { Pricing.tokenCost(model: route.model, tokens: $0, at: started) },
            latencyMs: latency,
            succeeded: succeeded,
            fallback: fallback
        )
    }

    struct Reply: Sendable {
        var content: String
        var tokens: TokenUsage?
        /// Prix en dollars, si le service le donne.
        var cost: Double?
        /// Appel qui l'a donnée, dans le journal des requêtes.
        var usageID = ""
    }

    /// Avancée d'une réponse pendant qu'elle arrive : octets écrits, nil tant que le service est muet.
    typealias Progress = OSAllocatedUnfairLock<Int?>

    /// Silences tolérés dans une réponse en flux, en secondes : avant le premier signe de vie, puis au milieu du texte.
    struct Stall: Sendable {
        var first: Double?
        var gap: Double?
    }

    private enum ResponseError: Error {
        case status(Int, requestID: String, retryAfter: Double?)
    }

    /// Réponse en cours de lecture, partagée avec sa surveillance.
    private final class IncomingReply: @unchecked Sendable {
        private let lock = NSLock()
        private var reply: CleanupReply
        private var lastMove = ContinuousClock.now
        private let progress: Progress?

        init(_ api: UsageAPI, progress: Progress?) {
            reply = CleanupReply(anthropic: api == .anthropicCleanup, costField: CleanupProvider.of(api)?.costField)
            self.progress = progress
        }

        var tokens: TokenUsage? { lock.withLock { reply.tokens } }
        var cost: Double? { lock.withLock { reply.cost } }
        var isComplete: Bool { lock.withLock { reply.isComplete } }

        func read(_ line: String) throws -> Bool {
            try lock.withLock {
                let moves = reply.moves
                defer {
                    if reply.moves != moves {
                        lastMove = .now
                        let written = reply.started ? reply.text.utf8.count : nil
                        progress?.withLock { $0 = written }
                    }
                }
                return try reply.read(line)
            }
        }

        func read(whole data: Data) throws { try lock.withLock { try reply.read(whole: data) } }
        func result(allowTruncated: Bool) throws -> Reply { try lock.withLock { try reply.result(allowTruncated: allowTruncated) } }

        /// Temps qui reste avant de juger le service figé ; nil : rien à juger (il réfléchit, ou aucune limite).
        func patience(_ stall: Stall) -> Duration? {
            lock.withLock {
                let limit = reply.isWriting || reply.isComplete ? stall.gap : reply.started ? nil : stall.first
                return limit.map { .seconds($0) - (ContinuousClock.now - lastMove) }
            }
        }
    }

    static func send(system: String, user: String, route: Route, maxTokens: Int, includeReasoning: Bool, allowTruncated: Bool = false,
                     language: DictationLanguage = .auto,
                     transport: @escaping HTTPTransport = httpTransport, requests: RequestLog = RequestLog(), fallback: APIFallback? = nil,
                     requestTimeout: TimeInterval = 8) async throws -> Reply {
        try await sendDispatch(
            system: system, user: user, route: route, maxTokens: maxTokens, includeReasoning: includeReasoning,
            allowTruncated: allowTruncated, language: language, transport: transport, streamTransport: nil,
            stall: nil, requests: requests, fallback: fallback, requestTimeout: requestTimeout
        )
    }

    static func sendDispatch(
        system: String, user: String, route: Route, maxTokens: Int, includeReasoning: Bool, allowTruncated: Bool = false,
        language: DictationLanguage, transport: HTTPTransport?, streamTransport: StreamTransport?, stall: Stall?,
        requests: RequestLog, fallback: APIFallback?, requestTimeout: TimeInterval, progress: Progress? = nil
    ) async throws -> Reply {
        func attempt(_ effort: String?, retryOf: String? = nil) async throws -> Reply {
            try Task.checkCancellation()
            let http = try buildRequest(system: system, user: user, route: route, maxTokens: maxTokens,
                                        reasoning: effort, language: language, stream: streamTransport != nil,
                                        requestTimeout: requestTimeout)
            let id = requests.begin(route: route, fallback: fallback, retryOf: retryOf)
            let incoming = IncomingReply(route.api, progress: progress)
            do {
                var reply: Reply
                if let streamTransport {
                    reply = try await stream(http, id: id, into: incoming, stall: stall, allowTruncated: allowTruncated, transport: streamTransport)
                } else {
                    let (data, response) = try await (transport ?? httpTransport)(http)
                    // L'usage est valide même quand le texte est tronqué, invalide ou refusé.
                    let reading = Result { try incoming.read(whole: data) }
                    try check(response, id: id)
                    try reading.get()
                    reply = try incoming.result(allowTruncated: allowTruncated)
                }
                requests.finish(id: id, route: route, tokens: reply.tokens, cost: reply.cost, succeeded: true)
                reply.usageID = id
                return reply
            } catch {
                var wait: Double?
                if case ResponseError.status(_, _, let asked) = error { wait = asked }
                requests.finish(id: id, route: route, tokens: incoming.tokens, cost: incoming.cost, succeeded: false,
                                cause: cause(of: error), retryAfter: wait)
                throw error
            }
        }
        // Chez Claude, la réflexion se paie sur `max_tokens` : sans son réglage, un compte-rendu de réunion
        // pourrait sortir tronqué. Il part donc toujours ; le nouvel essai sans lui reste possible sur un refus.
        let effort = !route.refusesReasoning && (includeReasoning || route.api == .anthropicCleanup)
            ? TextModelCatalog.reasoningEffort(api: route.api, model: route.model) : nil
        do {
            return try await attempt(effort)
        } catch ResponseError.status(400, let requestID, _) where effort != nil {
            // Compatibilité : un seul nouvel essai, uniquement si le paramètre envoyé peut être retiré.
            // Les deux tentatives gardent la même attribution de relais et leur propre usage.
            return try await attempt(nil, retryOf: requestID)
        }
    }

    private static func check(_ response: URLResponse, id: String) throws {
        let http = response as? HTTPURLResponse, status = http?.statusCode ?? 0
        guard (200..<300).contains(status) else { throw ResponseError.status(status, requestID: id, retryAfter: http.flatMap { wait($0) }) }
    }

    /// Attente demandée par un service saturé, en secondes : « Retry-After » (secondes ou date), sinon l'heure à laquelle
    /// OpenRouter rouvre (millisecondes depuis 1970).
    static func wait(_ response: HTTPURLResponse, now: Date = Date()) -> Double? {
        guard [429, 503].contains(response.statusCode) else { return nil }
        let seconds: Double?
        if let value = response.value(forHTTPHeaderField: "Retry-After") {
            seconds = Double(value) ?? httpDate.date(from: value)?.timeIntervalSince(now)
        } else {
            seconds = response.value(forHTTPHeaderField: "X-RateLimit-Reset").flatMap(Double.init).map { $0 / 1_000 - now.timeIntervalSince1970 }
        }
        return seconds.flatMap { $0 > 0 && $0.isFinite ? $0 : nil }
    }

    private static let httpDate: DateFormatter = {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.timeZone = TimeZone(identifier: "GMT")
        format.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        return format
    }()

    private static func cause(of error: Error) -> APIFailureCause {
        if isCancellation(error) { return .cancelled }
        if case ResponseError.status(let code, _, _) = error { return APIFailureCause.status(code) }
        return APIFailureCause.classify(error)
    }

    /// Lit une réponse en flux, sous surveillance : le premier des deux qui conclut l'emporte.
    private static func stream(
        _ http: URLRequest, id: String, into incoming: IncomingReply, stall: Stall?, allowTruncated: Bool,
        transport: @escaping StreamTransport
    ) async throws -> Reply {
        try await withThrowingTaskGroup(of: Reply.self) { group in
            defer { group.cancelAll() }
            group.addTask {
                let (lines, response) = try await transport(http)
                try check(response, id: id)
                for try await line in lines {
                    try Task.checkCancellation()
                    if try incoming.read(line) { break }
                }
                // Un flux annulé finit sans erreur : ce n'est pas une réponse coupée par le service.
                try Task.checkCancellation()
                return try incoming.result(allowTruncated: allowTruncated)
            }
            if let stall { group.addTask { try await watch(incoming, stall: stall, allowTruncated: allowTruncated) } }
            guard let reply = try await group.next() else { throw CancellationError() }
            return reply
        }
    }

    /// Guette une réponse qui se fige. Finie mais laissée ouverte par le service, elle est rendue sans attendre.
    private static func watch(_ incoming: IncomingReply, stall: Stall, allowTruncated: Bool) async throws -> Reply {
        var warned = false
        while true {
            guard let left = incoming.patience(stall) else {
                try await Task.sleep(for: .milliseconds(100))
                continue
            }
            if left > .zero {
                warned = false
                try await Task.sleep(for: left)
            } else if incoming.isComplete {
                return try incoming.result(allowTruncated: allowTruncated)
            } else if warned {
                throw SpeechError.failure(.timeout, "Le service de correction s'est figé")
            } else {
                // Mac chargé : les lignes déjà reçues n'ont peut-être pas encore été lues.
                warned = true
                try await Task.sleep(for: .milliseconds(50))
            }
        }
    }

    private static func buildRequest(
        system: String, user: String, route: Route, maxTokens: Int, reasoning: String?,
        language: DictationLanguage, stream: Bool, requestTimeout: TimeInterval
    ) throws -> URLRequest {
        guard let service = CleanupProvider.of(route.api) else { throw SpeechError.message("Service de correction inconnu") }
        var body: [String: Any]
        switch service.format {
        case .messages:
            body = AnthropicAPI.body(system: system, user: user, model: route.model, maxTokens: maxTokens, thinking: reasoning, stream: stream)
        case .chat:
            body = service.settings(maxTokens, reasoning)
            body["model"] = route.model
            body["messages"] = [["role": "system", "content": system], ["role": "user", "content": user]]
            if stream {
                body["stream"] = true
                if service.asksStreamUsage { body["stream_options"] = ["include_usage": true] }
            }
        }
        var http = URLRequest(url: route.url)
        http.httpMethod = "POST"
        if !route.key.isEmpty { http.setValue("Bearer \(route.key)", forHTTPHeaderField: "Authorization") }
        http.setValue("application/json", forHTTPHeaderField: "Content-Type")
        for (name, value) in service.headers(route.model, language) { http.setValue(value, forHTTPHeaderField: name) }
        http.httpBody = try JSONSerialization.data(withJSONObject: body)
        http.timeoutInterval = requestTimeout
        return http
    }

    static func withTimeout<T: Sendable>(
        seconds: Double,
        operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask { try await operation() }
            group.addTask {
                try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                throw SpeechError.failure(.timeout, "Correction trop lente")
            }
            guard let value = try await group.next() else {
                throw SpeechError.message("Correction vide")
            }
            group.cancelAll()
            return value
        }
    }
}
