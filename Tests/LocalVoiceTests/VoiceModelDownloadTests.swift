import CryptoKit
import Foundation
import Testing
@testable import LocalVoice

@Suite(.serialized) struct VoiceModelDownloadTests {
    private let content = Data((0..<300_000).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ $0 >> 8) })
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent("wispad-modeles-\(UUID().uuidString)")

    private var model: VoiceModel {
        VoiceModel(id: "essai", file: "essai.gguf", bytes: Int64(content.count),
                   sha256: SHA256.hash(data: content).map { String(format: "%02x", $0) }.joined(),
                   sources: [URL(string: "https://un.example/essai")!, URL(string: "https://deux.example/essai")!],
                   comfortableMemory: 0)
    }

    private func download(free: Int64 = .max / 2) -> VoiceModelDownload {
        var download = VoiceModelDownload(store: VoiceModelStore(directory: folder)) {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.protocolClasses = [FakeServer.self]
            return configuration
        }
        download.delays = Array(repeating: .milliseconds(1), count: 3)
        download.freeSpace = { _ in free }
        return download
    }

    private func serve(_ answer: @escaping @Sendable (URLRequest, Int) -> FakeServer.Answer) { FakeServer.start(answer) }

    private func cleanUp() { try? FileManager.default.removeItem(at: folder) }

    @Test func aModelIsDeliveredOnceVerified() async throws {
        defer { cleanUp() }
        serve { [content] _, _ in .full(content) }
        let seen = OSAllocatedBox<[Int64]>([])
        let url = try await download().run(model) { bytes in seen.update { $0.append(bytes) } }
        #expect(try Data(contentsOf: url) == content)
        #expect(seen.value == seen.value.sorted() && seen.value.last == model.bytes)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["essai.gguf"])
        // Déjà là : aucune requête.
        FakeServer.start { _, _ in .status(500) }
        _ = try await download().run(model) { _ in }
        #expect(FakeServer.requests.isEmpty)
    }

    @Test func aCutDownloadResumesWhereItStopped() async throws {
        defer { cleanUp() }
        serve { [content] request, number in
            let from = FakeServer.offset(request)
            return number < 3 ? .cut(content, from: from, after: 70_000) : .part(content, from: from)
        }
        let url = try await download().run(model) { _ in }
        #expect(try Data(contentsOf: url) == content)
        #expect(FakeServer.requests.map { $0.value(forHTTPHeaderField: "Range") } == [nil, "bytes=70000-", "bytes=140000-", "bytes=210000-"])
    }

    @Test func aServerThatIgnoresTheResumeIsReadFromTheStart() async throws {
        defer { cleanUp() }
        serve { [content] _, number in number == 0 ? .cut(content, from: 0, after: 90_000) : .full(content) }
        #expect(try Data(contentsOf: try await download().run(model) { _ in }) == content)
    }

    @Test func theSecondAddressTakesOver() async throws {
        defer { cleanUp() }
        serve { [content] request, _ in request.url?.host == "un.example" ? .status(404) : .full(content) }
        #expect(try Data(contentsOf: try await download().run(model) { _ in }) == content)
        #expect(FakeServer.requests.map { $0.url?.host } == ["un.example", "deux.example"])
    }

    @Test func aDamagedFileIsNeverDelivered() async throws {
        defer { cleanUp() }
        var wrong = content
        wrong[1_234] ^= 0xFF
        serve { [content, wrong] request, _ in .full(request.url?.host == "un.example" ? wrong : content) }
        #expect(try Data(contentsOf: try await download().run(model) { _ in }) == content)

        VoiceModelStore(directory: folder).remove(model)
        serve { [wrong] _, _ in .full(wrong) }
        await #expect(throws: VoiceModelDownloadError.corrupted) { try await download().run(model) { _ in } }
        #expect(VoiceModelStore(directory: folder).received(model) == 0)
    }

    @Test func aFullDiskIsToldBeforeAnyDownload() async throws {
        defer { cleanUp() }
        serve { [content] _, _ in .full(content) }
        await #expect(throws: VoiceModelDownloadError.notEnoughSpace(model.bytes + VoiceModelDownload.spareSpace - 5_000)) {
            try await download(free: 5_000).run(model) { _ in }
        }
        #expect(FakeServer.requests.isEmpty)
    }

    @Test func noNetworkGivesUpButKeepsWhatCame() async throws {
        defer { cleanUp() }
        serve { [content] _, number in number == 0 ? .cut(content, from: 0, after: 50_000) : .offline }
        await #expect(throws: VoiceModelDownloadError.interrupted) { try await download().run(model) { _ in } }
        #expect(VoiceModelStore(directory: folder).received(model) == 50_000)
        serve { [content] request, _ in .part(content, from: FakeServer.offset(request)) }
        #expect(try Data(contentsOf: try await download().run(model) { _ in }) == content)
        #expect(FakeServer.requests.count == 1)
    }

    /// Partage de connexion : le système refuse la requête, on le dit tel quel au lieu d'insister.
    @Test func aMeteredNetworkIsNotAnOutage() async throws {
        defer { cleanUp() }
        serve { _, _ in .metered }
        await #expect(throws: VoiceModelDownloadError.metered) { try await download().run(model) { _ in } }
        #expect(FakeServer.requests.count == 1)
    }

    @Test func noAddressAnswers() async throws {
        defer { cleanUp() }
        serve { _, _ in .status(503) }
        await #expect(throws: VoiceModelDownloadError.unavailable(503)) { try await download().run(model) { _ in } }
    }

    @Test func stoppingKeepsWhatCame() async throws {
        defer { cleanUp() }
        serve { [content] _, _ in .stall(content, after: 40_000) }
        let started = OSAllocatedBox(false)
        let task = Task { try await download().run(model) { _ in started.update { $0 = true } } }
        while !started.value { try await Task.sleep(for: .milliseconds(5)) }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(VoiceModelStore(directory: folder).received(model) == 40_000)
    }
}

/// Serveur de fichiers en mémoire : coupures, refus, reprise.
final class FakeServer: URLProtocol, @unchecked Sendable {
    enum Answer: Sendable {
        case full(Data)
        case part(Data, from: Int)
        case cut(Data, from: Int, after: Int)
        case stall(Data, after: Int)
        case status(Int)
        case offline
        case metered
    }

    private struct State: Sendable {
        var answer: @Sendable (URLRequest, Int) -> Answer = { _, _ in .offline }
        var requests: [URLRequest] = []
    }

    private static let state = OSAllocatedBox(State())

    static func start(_ answer: @escaping @Sendable (URLRequest, Int) -> Answer) { state.update { $0 = State(answer: answer) } }
    static var requests: [URLRequest] { state.value.requests }

    static func offset(_ request: URLRequest) -> Int {
        request.value(forHTTPHeaderField: "Range").flatMap { Int($0.dropFirst(6).dropLast()) } ?? 0
    }

    override static func canInit(with request: URLRequest) -> Bool { true }
    override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        var answer = Answer.offline
        Self.state.update { state in
            answer = state.answer(request, state.requests.count)
            state.requests.append(request)
        }
        switch answer {
        case .full(let data):
            respond(200, length: data.count)
            deliver(data)
        case .part(let data, let from):
            respond(from > 0 ? 206 : 200, length: data.count - from, range: from > 0 ? "bytes \(from)-\(data.count - 1)/\(data.count)" : nil)
            deliver(data[from...])
        case .cut(let data, let from, let after):
            respond(from > 0 ? 206 : 200, length: data.count - from, range: from > 0 ? "bytes \(from)-\(data.count - 1)/\(data.count)" : nil)
            deliver(data[from..<min(data.count, from + after)], error: URLError(.networkConnectionLost))
        case .stall(let data, let after):
            respond(200, length: data.count)
            client?.urlProtocol(self, didLoad: data[..<after])
        case .status(let code):
            respond(code, length: 0)
            client?.urlProtocolDidFinishLoading(self)
        case .offline:
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
        case .metered:
            // Ce que macOS répond à une requête qui refuse les réseaux à données limitées.
            let reason = URLError.NetworkUnavailableReason.expensive.rawValue
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet, userInfo: [NSURLErrorNetworkUnavailableReasonKey: reason]))
        }
    }

    private func respond(_ status: Int, length: Int, range: String? = nil) {
        var headers = ["Content-Length": "\(length)"]
        headers["Content-Range"] = range
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
    }

    private func deliver(_ data: Data, error: Error? = nil) {
        for start in stride(from: data.startIndex, to: data.endIndex, by: 16_384) {
            client?.urlProtocol(self, didLoad: data[start..<min(start + 16_384, data.endIndex)])
        }
        guard let error else { client?.urlProtocolDidFinishLoading(self); return }
        // Une coupure arrive après les données déjà reçues ; sans ce délai, URLSession les jette avec la requête.
        Thread.sleep(forTimeInterval: 0.05)
        client?.urlProtocol(self, didFailWithError: error)
    }
}
