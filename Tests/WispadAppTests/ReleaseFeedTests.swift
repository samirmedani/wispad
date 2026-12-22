import Foundation
import os
import Testing
@testable import WispadApp
@testable import WispadCore

/// Lecture des versions : GitHub fait foi, yatofix.com n'est qu'un secours et un compteur, et jamais contre l'avis de la
/// personne. Faux serveur, aucun réseau.
@MainActor @Suite(.serialized)
struct ReleaseFeedTests {
    private let suite = "wispad-versions-\(UUID().uuidString)"
    private var defaults: UserDefaults { UserDefaults(suiteName: suite) ?? .standard }
    private let feed = ReleaseFeed(configuration: {
        let configuration = Network.configuration()
        configuration.protocolClasses = [FakeReleaseServer.self]
        return configuration
    })

    private nonisolated static func body(_ version: String) -> Data {
        Data(#"{"tag_name":"v\#(version)","body":"Notes d'essai.","html_url":"https://github.com/samirmedani/wispad/releases/tag/v\#(version)"}"#.utf8)
    }

    private func memory(_ version: String, checked: Date = Date(timeIntervalSince1970: 1_000_000)) -> ReleaseMemory {
        ReleaseMemory(etag: "\"\(version)\"", body: Self.body(version), checked: checked)
    }

    private func version(_ result: ReleaseCheckResult) -> String? {
        if case .release(let release) = result { return release.version.description }
        return nil
    }

    private func status(_ version: String, info: [String: Any] = [BuildKind.infoKey: true]) -> BuildStatus {
        let status = BuildStatus(info: info.merging(["CFBundleShortVersionString": version]) { $1 }, defaults: defaults)
        status.feed = feed
        status.fetchHistory = { nil }
        return status
    }

    private func wait(until condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(15)
        while !condition(), Date() < deadline { try await Task.sleep(for: .milliseconds(10)) }
    }

    private func cleanUp() { UserDefaults().removePersistentDomain(forName: suite) }

    @Test func gitHubAloneIsAskedWhenItAnswers() async {
        FakeReleaseServer.start { _ in .init(body: Self.body("1.0.2"), headers: ["ETag": "\"abc\""]) }
        let answer = await feed.latest(knowing: nil, relayAllowed: true)
        #expect(version(answer.result) == "1.0.2")
        #expect(answer.memory?.etag == "\"abc\"" && answer.memory?.body == Self.body("1.0.2"))
        #expect(FakeReleaseServer.addresses == ["https://api.github.com/repos/samirmedani/wispad/releases/latest"])
    }

    /// Rien de nouveau : GitHub ne renvoie pas les notes, celles déjà lues restent.
    @Test func anUnchangedAnswerComesFromMemory() async {
        FakeReleaseServer.start { request in
            .init(status: request.value(forHTTPHeaderField: "If-None-Match") == "\"1.0.2\"" ? 304 : 500)
        }
        let known = memory("1.0.2"), now = Date(timeIntervalSince1970: 2_000_000)
        let answer = await feed.latest(knowing: known, relayAllowed: true, now: now)
        #expect(version(answer.result) == "1.0.2" && version(answer.github) == "1.0.2")
        #expect(answer.memory == ReleaseMemory(etag: known.etag, body: known.body, checked: now))
        // Réponse gardée que cette version ne sait pas lire : elle est redemandée en entier.
        FakeReleaseServer.start { request in
            .init(status: request.value(forHTTPHeaderField: "If-None-Match") == nil ? 200 : 304, body: Self.body("1.0.3"))
        }
        let unreadable = ReleaseMemory(etag: "\"x\"", body: Data("[]".utf8), checked: now)
        #expect(await version(feed.latest(knowing: unreadable, relayAllowed: true).result) == "1.0.3")
    }

    /// Panne, limite ou page d'erreur de GitHub : le relais donne la version, sans que ce Mac y soit compté. L'attente
    /// avant la demande suivante reste celle que GitHub impose.
    @Test func theRelayOnlyHelpsWhenGitHubGivesNoVersion() async {
        let troubles: [(FakeReleaseServer.Answer, ReleaseCheckResult)] = [
            (.init(status: 0), .unreachable), (.init(status: 503), .unreachable),
            (.init(status: 403, headers: ["Retry-After": "900"]), .rateLimited(retryAfter: 900)),
            (.init(body: Data("<html>bloqué</html>".utf8)), .unusable)
        ]
        for (trouble, expected) in troubles {
            FakeReleaseServer.start { $0.url?.host == "yatofix.com" ? .init(body: Self.body("1.0.2")) : trouble }
            let answer = await feed.latest(knowing: memory("1.0.1"), relayAllowed: true)
            #expect(version(answer.result) == "1.0.2")
            #expect(answer.github == expected && answer.memory == nil)
            #expect(FakeReleaseServer.addresses.last == "https://yatofix.com/api/wispad/latest")
        }
    }

    /// Relais resté sur une vieille version : il ne fait pas oublier celle que GitHub a déjà donnée.
    @Test func aFrozenRelayHoldsNobodyBack() async {
        FakeReleaseServer.start { $0.url?.host == "yatofix.com" ? .init(body: Self.body("1.0.0")) : .init(status: 0) }
        #expect(await feed.latest(knowing: memory("1.0.2"), relayAllowed: true).result == .unreachable)
        FakeReleaseServer.start { $0.url?.host == "yatofix.com" ? .init(body: Self.body("1.0.0")) : .init(body: Self.body("1.0.3")) }
        #expect(await version(feed.latest(knowing: memory("1.0.2"), relayAllowed: true).result) == "1.0.3")
    }

    @Test func aPublishedVersionIsCountedOnceADay() async throws {
        defer { cleanUp() }
        let count = "https://yatofix.com/api/wispad/latest?v=1.0.2&kind=release"
        FakeReleaseServer.start { _ in .init(body: Self.body("1.0.2")) }
        let first = status("1.0.2")
        first.start(delay: .zero)
        try await wait { defaults.string(forKey: "wispad.update.counted") != nil }
        #expect(FakeReleaseServer.addresses == [ReleaseCheck.latestURL.absoluteString, count])
        // Relancé un peu plus tard dans la journée : GitHub est redemandé, le compteur non.
        memory("1.0.2").save(to: defaults)
        let second = status("1.0.2")
        second.start(delay: .zero)
        try await wait { FakeReleaseServer.addresses.count >= 3 && second.display == .upToDate }
        try await Task.sleep(for: .milliseconds(100))
        #expect(FakeReleaseServer.addresses.filter { $0 == count }.count == 1)
    }

    /// Réglage coupé, ou build de développement : yatofix.com ne compte rien. Coupé, il n'aide pas non plus.
    @Test func yatofixIsNeverContactedAgainstTheSetting() async throws {
        defer { cleanUp() }
        FakeReleaseServer.start { _ in .init(status: 503) }
        let refused = status("1.0.2")
        refused.mayContactYatofix = { false }
        #expect(await refused.checkNow() == nil)
        refused.start(delay: .zero)
        try await wait { FakeReleaseServer.addresses.count >= 2 }
        #expect(Set(FakeReleaseServer.addresses) == [ReleaseCheck.latestURL.absoluteString])

        FakeReleaseServer.start { _ in .init(body: Self.body("1.0.2")) }
        let development = status("1.0.2", info: [:])
        development.start(delay: .zero)
        try await wait { development.latest != nil }
        try await Task.sleep(for: .milliseconds(100))
        #expect(FakeReleaseServer.addresses == [ReleaseCheck.latestURL.absoluteString])
    }

    /// Relances rapprochées : la dernière réponse s'affiche, même hors ligne, et GitHub n'est pas redemandé.
    @Test func aRelaunchShowsTheLastAnswerWithoutAskingAgain() async throws {
        defer { cleanUp() }
        FakeReleaseServer.start { _ in .init(status: 0) }
        memory("1.0.3", checked: Date()).save(to: defaults)
        let relaunched = status("1.0.2")
        relaunched.start(delay: .zero)
        try await wait { relaunched.available != nil }
        #expect(relaunched.available?.version.description == "1.0.3")
        try await Task.sleep(for: .milliseconds(100))
        #expect(FakeReleaseServer.addresses.isEmpty)
        // Une recherche à la main part quand même, et un échec garde ce qui était connu.
        #expect(await relaunched.checkNow() == nil)
        #expect(relaunched.manualPhase == .finished(.failed))
        #expect(FakeReleaseServer.addresses.first == ReleaseCheck.latestURL.absoluteString)
        #expect(relaunched.available?.version.description == "1.0.3")
    }

    /// Notes de la version installée : celles de la dernière vérification, sans nouvelle demande.
    @Test func notesAlreadyReadAreNotAskedAgain() async throws {
        defer { cleanUp() }
        FakeReleaseServer.start { _ in .init(body: Self.body("1.0.2")) }
        let status = status("1.0.2")
        _ = await status.checkNow()
        let installed = try #require(SemanticVersion("1.0.2")), older = try #require(SemanticVersion("1.0.1"))
        #expect(await status.release(installed)?.notes == "Notes d'essai.")
        #expect(FakeReleaseServer.addresses.count == 1)
        _ = await status.release(older)
        #expect(FakeReleaseServer.addresses.last == ReleaseCheck.tagURL(older).absoluteString)
    }
}

/// Faux GitHub et faux relais, choisis par l'adresse demandée ; statut 0 : pas de réseau.
final class FakeReleaseServer: URLProtocol, @unchecked Sendable {
    struct Answer: Sendable {
        var status = 200
        var body = Data()
        var headers: [String: String] = [:]
    }

    private struct State: Sendable {
        var answer: @Sendable (URLRequest) -> Answer = { _ in Answer(status: 0) }
        var requests: [URLRequest] = []
    }

    private static let state = OSAllocatedUnfairLock(initialState: State())

    static func start(_ answer: @escaping @Sendable (URLRequest) -> Answer) { state.withLock { $0 = State(answer: answer) } }
    static var addresses: [String] { state.withLock { $0.requests.compactMap { $0.url?.absoluteString } } }

    override static func canInit(with request: URLRequest) -> Bool { true }
    override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let request = request
        let answer = Self.state.withLock { state in
            state.requests.append(request)
            return state.answer(request)
        }
        guard answer.status != 0, let url = request.url,
              let response = HTTPURLResponse(url: url, statusCode: answer.status, httpVersion: "HTTP/1.1", headerFields: answer.headers) else {
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: answer.body)
        client?.urlProtocolDidFinishLoading(self)
    }
}
