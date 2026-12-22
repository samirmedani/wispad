import Foundation
import Testing
@testable import WispadCore

/// Pourquoi un appel a échoué : lu dans l'erreur reçue, gardé avec l'appel.
struct APIFailureCauseTests {
    private let now = Date(timeIntervalSince1970: 1_791_028_800)

    private func failed(_ api: UsageAPI, _ cause: APIFailureCause?, at offset: TimeInterval = 0) -> UsageEvent {
        UsageEvent(createdAt: now.addingTimeInterval(offset), api: api, model: "fixture", costUSD: nil,
                   succeeded: false, failureCause: cause)
    }

    private func success(_ api: UsageAPI, at offset: TimeInterval = 0) -> UsageEvent {
        UsageEvent(createdAt: now.addingTimeInterval(offset), api: api, model: "fixture", costUSD: 0)
    }

    @Test func httpStatusesNameTheCause() {
        #expect(APIFailureCause.status(401) == .keyRejected)
        #expect(APIFailureCause.status(402) == .keyRejected)
        #expect(APIFailureCause.status(403) == .keyRejected)
        #expect(APIFailureCause.status(408) == .timeout)
        #expect(APIFailureCause.status(429) == .rateLimited)
        #expect(APIFailureCause.status(503) == .serverError)
        #expect(APIFailureCause.status(404) == .refused)
    }

    @Test func networkErrorsOfThisMacAreTheConnection() {
        #expect(APIFailureCause.classify(URLError(.notConnectedToInternet)) == .offline)
        #expect(APIFailureCause.classify(URLError(.networkConnectionLost)) == .offline)
        #expect(APIFailureCause.classify(URLError(.cannotFindHost)) == .offline)
        #expect(APIFailureCause.classify(URLError(.timedOut)) == .timeout)
        #expect(APIFailureCause.classify(URLError(.cannotConnectToHost)) == .serverError)
        #expect(APIFailureCause.classify(URLError(.cancelled)) == .cancelled)
        #expect(APIFailureCause.classify(CancellationError()) == .cancelled)
        #expect(APIFailureCause.classify(SpeechError.failure(.rateLimited, "x")) == .rateLimited)
        #expect(APIFailureCause.classify(SpeechError.message("x")) == .badResponse)
        #expect(SpeechError.failure(.timeout, "Correction trop lente").localizedDescription == "Correction trop lente")
    }

    @Test func storeKeepsTheCauseAndReadsOlderRowsWithout() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("wispad-causes-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try HistoryStore(path: directory.appendingPathComponent("test.sqlite").path)
        try store.insertUsage(failed(.deepSeekCleanup, .serverError))
        try store.insertUsage(failed(.xaiFile, nil, at: -10))
        try store.insertUsage(success(.openAICleanup, at: -20))
        let stored = try store.usageEvents()
        #expect(stored.map(\.failureCause) == [.serverError, nil, nil])
    }
}
