import Foundation
import os
import Testing
@testable import WispadApp

/// Les réglages s'écrivent hors du fil principal, sans jamais perdre le dernier état.
struct SettingsWriterTests {
    private final class Log: Sendable {
        let written = OSAllocatedUnfairLock<[(size: Double, main: Bool)]>(initialState: [])
        var sizes: [Double] { written.withLock { $0.map(\.size) } }

        func record(_ settings: AppSettings) {
            written.withLock { $0.append((settings.bubbleSize, Thread.isMainThread)) }
        }
    }

    private func settings(size: Double) -> AppSettings {
        var settings = AppSettings()
        settings.bubbleSize = size
        return settings
    }

    /// Chaque frappe faisait trois écritures et trois lectures JSON complètes avant de rendre la main.
    @Test func aBurstIsWrittenOnceInItsLastState() {
        let log = Log()
        let writer = SettingsWriter(delay: 3_600) { log.record($0) }
        for step in 0..<50 { writer.save(settings(size: 0.8 + Double(step) / 100)) }
        #expect(log.sizes.isEmpty)
        writer.flush()
        #expect(log.sizes == [1.29])
        // Rien n'attend plus : fermer l'app ne réécrit pas les réglages.
        writer.flush()
        #expect(log.sizes.count == 1)
    }

    @MainActor
    @Test func theWriteHappensByItselfAwayFromTheMainThread() async throws {
        let log = Log()
        let writer = SettingsWriter(delay: 0) { log.record($0) }
        writer.save(settings(size: 1.1))
        let deadline = ContinuousClock.now + .seconds(30)
        while log.sizes.isEmpty, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        #expect(log.written.withLock { $0.map(\.main) } == [false])
        // Un changement d'après est écrit à son tour.
        writer.save(settings(size: 1.2))
        writer.flush()
        #expect(log.sizes == [1.1, 1.2])
    }

    @Test func whatIsWrittenReadsBackTheSame() throws {
        let suite = "wispad-ecriture-" + UUID().uuidString
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        let writer = SettingsWriter(delay: 3_600) { $0.save(to: UserDefaults(suiteName: suite)!) }
        writer.save(settings(size: 1.3))
        writer.flush()
        let read = AppSettings.load(from: try #require(UserDefaults(suiteName: suite)))
        #expect(read.bubbleSize == 1.3)
    }
}
