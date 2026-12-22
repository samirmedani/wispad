import Foundation
@testable import LocalVoice
import Testing
@testable import WispadApp

@MainActor
@Suite struct VoiceEngineTests {
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent("wispad-voix-\(UUID().uuidString)/VoiceModels")

    private nonisolated func install(_ model: VoiceModel) throws -> URL { try FakeVoice.install(model, in: folder) }

    private func host(refuses: @escaping @Sendable (URL) -> Bool = { _ in false }) -> VoiceModelHost { FakeVoice.host(refuses: refuses) }

    private func until(_ condition: () -> Bool) async throws {
        for _ in 0..<2_000 where !condition() { try await Task.sleep(for: .milliseconds(5)) }
        #expect(condition())
    }

    /// Les tests ne dépendent pas de la place libre du vrai disque.
    private static let roomy: (URL) -> Int64? = { _ in 200_000_000_000 }

    private func cleanUp() { try? FileManager.default.removeItem(at: folder.deletingLastPathComponent()) }

    @Test func aNewMacGetsTheFastModelThenThePreciseOneAlone() async throws {
        defer { cleanUp() }
        try FileManager.default.createDirectory(at: folder.deletingLastPathComponent(), withIntermediateDirectories: true)
        let asked = TestBox<[String]>([])
        let engine = VoiceEngine(directory: folder, host: host(), memory: 34_000_000_000, freeSpace: Self.roomy) { model, automatic, progress in
            asked.update { $0.append("\(model.id) \(automatic)") }
            progress(model.bytes / 2)
            return try self.install(model)
        }
        #expect(engine.session(language: nil, likely: nil) == nil)
        engine.follow(enabled: true, choice: nil)
        try await until { engine.active == .precise && engine.installed == [.precise] && engine.activity == .idle }
        // Le second est venu tout seul : jamais sur un réseau à forfait.
        #expect(asked.value == ["cohere-2-nano false", "cohere-2 true"])
        let session = try #require(engine.session(language: "fr", likely: nil))
        session.send((0..<16_000).map { Int16($0.isMultiple(of: 2) ? 8_000 : -8_000) }.withUnsafeBytes { Data($0) })
        #expect(try await session.finish().text == "Bonjour.")
    }

    /// Un autre événement relit le dossier juste avant la fin du téléchargement : le modèle précis s'ouvre quand même, et le
    /// rapide laisse sa place.
    @Test func aModelNoticedBeforeItsDownloadEndsIsStillOpened() async throws {
        defer { cleanUp() }
        let relaunch = TestBox<@MainActor @Sendable () -> Void>({})
        let engine = VoiceEngine(directory: folder, host: host(), memory: 34_000_000_000, freeSpace: Self.roomy) { model, _, _ in
            let url = try self.install(model)
            await relaunch.value()
            return url
        }
        relaunch.update { $0 = { engine.follow(enabled: true, choice: nil) } }
        engine.follow(enabled: true, choice: nil)
        try await until { engine.active == .precise && engine.installed == [.precise] && engine.activity == .idle }
    }

    @Test func anAlmostFullDiskKeepsToTheFastModel() async throws {
        defer { cleanUp() }
        _ = try install(.fast)
        let engine = VoiceEngine(directory: folder, host: host(), memory: 34_000_000_000, freeSpace: { _ in 5_000_000_000 }) { _, _, _ in
            Issue.record("téléchargement non demandé")
            throw CancellationError()
        }
        engine.follow(enabled: true, choice: nil)
        #expect(engine.active == .fast && engine.activity == .idle)
    }

    /// macOS y passe plusieurs secondes : une fois, pendant le premier téléchargement, et pas à chaque lancement.
    @Test func theGraphicsCardIsPreparedOnce() throws {
        defer { cleanUp() }
        let prepared = TestBox(0)
        for _ in 0..<2 {
            let engine = VoiceEngine(directory: folder, host: FakeVoice.host(graphics: { prepared.update { $0 += 1 } }), memory: 8_000_000_000,
                                     freeSpace: Self.roomy) { _, _, _ in throw CancellationError() }
            engine.follow(enabled: false, choice: nil)
            engine.host.queue.sync {}
            #expect(prepared.value <= 1)
            engine.follow(enabled: true, choice: nil)
            engine.follow(enabled: true, choice: .precise)
            engine.host.queue.sync {}
        }
        #expect(prepared.value == 1)
    }

    @Test func nothingIsDownloadedWhenTheVoiceIsOnline() async throws {
        defer { cleanUp() }
        let engine = VoiceEngine(directory: folder, host: host(), memory: 34_000_000_000, freeSpace: Self.roomy) { _, _, _ in
            Issue.record("téléchargement non demandé")
            throw CancellationError()
        }
        engine.follow(enabled: false, choice: nil)
        #expect(engine.activity == .idle && engine.active == nil)
    }

    @Test func aLostNetworkIsRetriedAloneAndAFullDiskIsNot() async throws {
        defer { cleanUp() }
        let tries = TestBox(0)
        let engine = VoiceEngine(directory: folder, host: host(), memory: 8_000_000_000, freeSpace: Self.roomy, retryDelays: [.milliseconds(1)]) { model, _, _ in
            tries.update { $0 += 1 }
            if tries.value < 3 { throw VoiceModelDownloadError.interrupted }
            if tries.value == 3 { throw VoiceModelDownloadError.notEnoughSpace(42) }
            return try self.install(model)
        }
        engine.follow(enabled: true, choice: nil)
        try await until { engine.activity == .stopped(.fast, .notEnoughSpace(42)) }
        try await Task.sleep(for: .milliseconds(30))
        #expect(tries.value == 3)
        engine.retry()
        try await until { engine.active == .fast }
    }

    /// Rien ne presse : le modèle précis vient directement, attend un réseau sans limite, et part dès qu'il est là ou qu'on
    /// le demande.
    @Test func withoutHurryTheModelWaitsForABetterNetwork() async throws {
        defer { cleanUp() }
        let asked = TestBox<[String]>([])
        let engine = VoiceEngine(directory: folder, host: host(), memory: 34_000_000_000, freeSpace: Self.roomy,
                                 retryDelays: [.seconds(600)]) { model, automatic, _ in
            asked.update { $0.append("\(model.id) \(automatic)") }
            if automatic { throw VoiceModelDownloadError.metered }
            return try self.install(model)
        }
        var opened = 0
        engine.whenProven = { opened += 1 }
        engine.follow(enabled: true, choice: nil, urgent: false)
        try await until { engine.activity == .stopped(.precise, .metered) }
        engine.resume()
        try await until { asked.value.count == 2 && engine.activity == .stopped(.precise, .metered) }
        #expect(engine.active == nil && opened == 0)
        engine.retry()
        try await until { engine.proven == .precise && engine.activity == .idle }
        #expect(asked.value == ["cohere-2 true", "cohere-2 true", "cohere-2 false"])
        #expect(engine.active == .precise && opened == 1)
    }

    /// Le réseau revient : rien à attendre. Un disque plein, lui, ne se vide pas avec le réseau.
    @Test func theNetworkComingBackRestartsOnlyWhatItStopped() async throws {
        defer { cleanUp() }
        let tries = TestBox(0)
        let engine = VoiceEngine(directory: folder, host: host(), memory: 8_000_000_000, freeSpace: Self.roomy,
                                 retryDelays: [.seconds(600)]) { _, _, _ in
            tries.update { $0 += 1 }
            throw tries.value == 1 ? VoiceModelDownloadError.interrupted : .notEnoughSpace(42)
        }
        engine.follow(enabled: true, choice: nil)
        try await until { engine.activity == .stopped(.fast, .interrupted) }
        engine.resume()
        try await until { engine.activity == .stopped(.fast, .notEnoughSpace(42)) }
        engine.resume()
        try await Task.sleep(for: .milliseconds(30))
        #expect(tries.value == 2)
    }

    @Test func leavingTheMacVoiceStopsTheDownloadAndKeepsTheModel() async throws {
        defer { cleanUp() }
        _ = try install(.fast)
        let engine = VoiceEngine(directory: folder, host: host(), memory: 34_000_000_000, freeSpace: Self.roomy) { _, _, _ in
            try await Task.sleep(for: .seconds(60))
            throw CancellationError()
        }
        engine.follow(enabled: true, choice: nil)
        #expect(engine.active == .fast)
        #expect(engine.activity == .downloading(.precise, received: 0))
        engine.follow(enabled: false, choice: nil)
        #expect(engine.activity == .idle)
        #expect(engine.installed == [.fast])
        engine.remove(.fast)
        #expect(engine.active == nil && engine.installed.isEmpty)
    }

    /// Fichier abîmé après coup : il est refait. L'empreinte d'un fichier creux n'est pas la bonne.
    @Test func aDamagedModelComesBack() async throws {
        defer { cleanUp() }
        _ = try install(.fast)
        let refused = TestBox(true)
        let engine = VoiceEngine(directory: folder, host: host { _ in refused.value }, memory: 8_000_000_000, freeSpace: Self.roomy) { model, _, _ in
            refused.update { $0 = false }
            return try self.install(model)
        }
        engine.follow(enabled: true, choice: nil)
        #expect(engine.active == .fast)
        engine.prepare()
        try await until { !refused.value && engine.active == .fast && engine.activity == .idle }
    }
}

final class TestBox<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value
    init(_ value: Value) { stored = value }
    var value: Value { lock.withLock { stored } }
    func update(_ body: (inout Value) -> Void) { lock.withLock { body(&stored) } }
}
