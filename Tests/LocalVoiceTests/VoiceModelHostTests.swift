import Foundation
import Testing
@testable import LocalVoice

@Suite struct VoiceModelPlanTests {
    private let large: UInt64 = 34_000_000_000
    private let small: UInt64 = 8_000_000_000

    @Test func aNewInstallDictatesWithTheFastModelFirst() {
        let start = VoiceModelPlan(choice: nil, ready: [], memory: large)
        #expect(start.active == nil && start.downloads == [.fast, .precise])
        let soon = VoiceModelPlan(choice: nil, ready: [.fast], memory: large)
        #expect(soon.active == .fast && soon.downloads == [.precise] && soon.leftovers.isEmpty)
        let ready = VoiceModelPlan(choice: nil, ready: [.fast, .precise], memory: large)
        #expect(ready.active == .precise && ready.downloads.isEmpty && ready.leftovers.isEmpty)
        #expect(VoiceModelPlan(choice: nil, ready: [.fast, .precise], proven: .precise, memory: large).leftovers == [.fast])
    }

    /// On dicte déjà en ligne : le modèle rapide ne servirait à rien.
    @Test func withoutHurryOnlyTheWantedModelComes() {
        #expect(VoiceModelPlan(choice: nil, ready: [], urgent: false, memory: large).downloads == [.precise])
        #expect(VoiceModelPlan(choice: nil, ready: [], urgent: false, memory: small).downloads == [.fast])
    }

    @Test func aSmallMacKeepsTheFastModel() {
        #expect(VoiceModelPlan(choice: nil, ready: [], memory: small).downloads == [.fast])
        #expect(VoiceModelPlan(choice: nil, ready: [.fast], memory: small).downloads.isEmpty)
        // Disque presque plein : le gros modèle n'arrive pas tout seul, mais reste s'il est déjà là, ou s'il est demandé.
        #expect(VoiceModelPlan(choice: nil, ready: [.fast], memory: large, freeSpace: 5_000_000_000).downloads.isEmpty)
        #expect(VoiceModelPlan(choice: nil, ready: [.precise], memory: large, freeSpace: 5_000_000_000).active == .precise)
        #expect(VoiceModelPlan(choice: .precise, ready: [.fast], memory: small, freeSpace: 5_000_000_000).downloads == [.precise])
    }

    @Test func goingBackToTheFastModelKeepsDictating() {
        let plan = VoiceModelPlan(choice: .fast, ready: [.precise], proven: .precise, memory: large)
        #expect(plan.active == .precise && plan.downloads == [.fast] && plan.leftovers.isEmpty)
    }
}

@Suite struct VoiceModelHostTests {
    private final class Engine: ClosableRecognizer, @unchecked Sendable {
        let events: OSAllocatedBox<[String]>
        let name: String
        init(_ name: String, _ events: OSAllocatedBox<[String]>) {
            self.name = name
            self.events = events
            events.update { $0.append("ouvre \(name)") }
        }
        func warmUp() { events.update { $0.append("prépare \(name)") } }
        func close() { events.update { $0.append("ferme \(name)") } }
        func transcribe(_ samples: [Float], language: String?, isCancelled: @escaping @Sendable () -> Bool) throws -> Heard {
            events.update { $0.append("écoute \(name)") }
            return Heard(text: name)
        }
    }

    private let events = OSAllocatedBox<[String]>([])

    private func host(restAfter: Double = 60) -> VoiceModelHost {
        VoiceModelHost(queue: DispatchQueue(label: "tests.hote"), restAfter: restAfter, graphics: {}) { [events] url in
            if url.lastPathComponent == "abîmé" { throw VoiceRuntimeError.unusableModel("abîmé") }
            return Engine(url.lastPathComponent, events)
        }
    }

    private func listen(_ host: VoiceModelHost) throws -> String {
        try host.queue.sync { try host.transcribe([], language: nil) { false }.text }
    }

    @Test func theModelOpensOnce() throws {
        let host = host()
        host.use(URL(fileURLWithPath: "/a"))
        host.prepare()
        #expect(try listen(host) == "a")
        #expect(try listen(host) == "a")
        #expect(events.value == ["ouvre a", "prépare a", "écoute a", "écoute a"])
    }

    @Test func theModelClosesAtRestAndComesBack() async throws {
        let host = host(restAfter: 0.02)
        host.use(URL(fileURLWithPath: "/a"))
        #expect(try listen(host) == "a")
        while !events.value.contains("ferme a") { try await Task.sleep(for: .milliseconds(5)) }
        #expect(try listen(host) == "a")
        #expect(events.value.filter { $0 == "ouvre a" }.count == 2)
    }

    @Test func aBetterModelReplacesTheOpenOne() throws {
        let host = host()
        host.use(URL(fileURLWithPath: "/a"))
        #expect(try listen(host) == "a")
        host.use(URL(fileURLWithPath: "/b"))
        #expect(try listen(host) == "b")
        host.release()
        host.queue.sync {}
        #expect(events.value == ["ouvre a", "écoute a", "ferme a", "ouvre b", "écoute b", "ferme b"])
    }

    @Test func aMissingOrDamagedModelIsReported() async {
        let host = host()
        #expect(throws: VoiceRuntimeError.unusableModel("absent")) { try listen(host) }
        host.use(URL(fileURLWithPath: "/abîmé"))
        let failure = await withCheckedContinuation { done in host.prepare { done.resume(returning: $0) } }
        #expect(throws: VoiceRuntimeError.unusableModel("abîmé")) { try failure.get() }
    }
}
