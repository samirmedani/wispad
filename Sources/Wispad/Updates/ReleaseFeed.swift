import Foundation
import WispadCore

/// Dernière réponse de GitHub, gardée d'un lancement à l'autre : l'état de la version s'affiche même hors ligne, et la
/// demande suivante revient vide si rien n'a changé (`If-None-Match`).
struct ReleaseMemory: Equatable, Sendable {
    /// Étiquette de la réponse ; vide si GitHub n'en a pas donné.
    var etag: String
    var body: Data
    var checked: Date

    /// Nil si cette version de Wispad ne sait pas lire la réponse gardée : elle est alors redemandée en entier.
    var release: ReleaseInfo? { ReleaseCheck.release(from: body) }

    private static let defaultsKey = "wispad.update.latest"

    static func load(from defaults: UserDefaults) -> ReleaseMemory? {
        guard let record = defaults.dictionary(forKey: defaultsKey), let body = record["body"] as? Data,
              let checked = record["checked"] as? Date else { return nil }
        return ReleaseMemory(etag: record["etag"] as? String ?? "", body: body, checked: checked)
    }

    func save(to defaults: UserDefaults) {
        defaults.set(["etag": etag, "body": body, "checked": checked] as [String: Any], forKey: Self.defaultsKey)
    }
}

/// Où Wispad lit ses versions, sans clé ni cookie, 8 s au plus par demande. GitHub fait foi. yatofix.com, qui relaie sa
/// réponse, n'est demandé que si GitHub ne répond pas ou se dit limité ; il compte aussi les Mac actifs, dans une demande
/// à part. Ni l'un ni l'autre quand la personne l'a refusé.
struct ReleaseFeed: Sendable {
    struct Answer: Equatable, Sendable {
        /// Ce que Wispad retient : la réponse de GitHub, ou celle du relais quand GitHub n'a pas donné de version.
        var result: ReleaseCheckResult
        /// Ce que GitHub a répondu : c'est ce qui fixe l'attente avant la demande suivante.
        var github: ReleaseCheckResult
        /// Réponse de GitHub à garder ; nil : la précédente reste.
        var memory: ReleaseMemory?
    }

    /// Remplacée par les tests, qui n'ont jamais de réseau.
    var configuration: @Sendable () -> URLSessionConfiguration = { Network.configuration() }

    /// Dernière version publiée.
    func latest(knowing memory: ReleaseMemory?, relayAllowed: Bool, now: Date = Date()) async -> Answer {
        let known = memory?.release
        let direct = await ask(ReleaseCheck.latestURL, etag: known == nil ? nil : memory?.etag)
        if direct.status == 304, let known, var memory {
            memory.checked = now
            return Answer(result: .release(known), github: .release(known), memory: memory)
        }
        let github = direct.result
        if case .release = github {
            let memory = ReleaseMemory(etag: direct.etag ?? "", body: direct.body, checked: now)
            return Answer(result: github, github: github, memory: memory)
        }
        guard relayAllowed, !Task.isCancelled else { return Answer(result: github, github: github) }
        let relayed = await ask(ReleaseCheck.relayURL).result
        // Relais figé : une version plus ancienne que celle déjà lue sur GitHub n'apprend rien.
        if case .release(let release) = relayed, known.map({ release.version >= $0.version }) ?? true {
            return Answer(result: relayed, github: github)
        }
        return Answer(result: github, github: github)
    }

    /// Compte ce Mac sur yatofix.com ; faux si la demande n'est pas arrivée.
    func count(_ version: SemanticVersion) async -> Bool {
        await ask(ReleaseCheck.countURL(version)).status == 200
    }

    /// Les 30 dernières releases (versions sautées, versions précédentes) ; nil sans réponse lisible.
    func history() async -> [ReleaseInfo]? {
        let response = await ask(ReleaseCheck.historyURL)
        return response.status == 200 ? ReleaseCheck.releases(from: response.body) : nil
    }

    /// Release d'une version (« Nouveautés de cette version ») ; nil si GitHub ne la connaît pas ou ne répond pas.
    func release(_ version: SemanticVersion) async -> ReleaseInfo? {
        let response = await ask(ReleaseCheck.tagURL(version))
        return response.status == 200 ? ReleaseCheck.release(from: response.body) : nil
    }

    /// Retard d'un build de développement sur la branche principale.
    func freshness(_ url: URL) async -> BuildFreshness {
        let response = await ask(url)
        return BuildFreshnessCheck.freshness(statusCode: response.status, data: response.body)
    }

    /// Réponse HTTP ; statut 0 sans réponse (hors ligne, délai dépassé).
    private struct Response {
        var status = 0
        var body = Data()
        var etag: String?
        var retryAfter: String?
        var rateLimitReset: String?

        var result: ReleaseCheckResult {
            ReleaseCheck.result(statusCode: status, data: body, retryAfter: retryAfter, rateLimitReset: rateLimitReset)
        }
    }

    private func ask(_ url: URL, etag: String? = nil) async -> Response {
        let configuration = configuration()
        configuration.timeoutIntervalForRequest = ReleaseCheck.timeout
        configuration.timeoutIntervalForResource = ReleaseCheck.timeout
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }
        var request = URLRequest(url: url)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        // En-tête exigé par GitHub ; rien d'autre ne dit qui demande.
        request.setValue(AppIdentity.displayName, forHTTPHeaderField: "User-Agent")
        if let etag, !etag.isEmpty { request.setValue(etag, forHTTPHeaderField: "If-None-Match") }
        guard let (data, response) = try? await session.data(for: request), let http = response as? HTTPURLResponse else {
            return Response()
        }
        return Response(status: http.statusCode, body: data, etag: http.value(forHTTPHeaderField: "ETag"),
                        retryAfter: http.value(forHTTPHeaderField: "Retry-After"),
                        rateLimitReset: http.value(forHTTPHeaderField: "X-RateLimit-Reset"))
    }
}
