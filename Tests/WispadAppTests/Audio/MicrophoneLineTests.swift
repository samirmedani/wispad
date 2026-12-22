import Foundation
import Testing
import os
@testable import WispadApp
@testable import WispadCore

/// Une écoute ne dépend jamais d'un appel à CoreAudio qui ne rend pas la main.
@Suite(.timeLimit(.minutes(1)))
struct MicrophoneLineTests {
    private final class Heard: Sendable {
        let samples = OSAllocatedUnfairLock(initialState: [Float]())
        let interruptions = OSAllocatedUnfairLock(initialState: 0)
        var count: Int { samples.withLock { $0.count } }
        var losses: Int { interruptions.withLock { $0 } }
    }

    private func line(_ microphones: [FakeMicrophone], heard: Heard = Heard(), limit: TimeInterval = 5,
                      limits: MicrophoneLine.Limits = .init(gap: 30)) -> MicrophoneLine {
        MicrophoneLine(limits: limits, candidates: { silent in
            microphones.filter { !silent.contains($0.name) }.map { $0.candidate(limit: limit) }
        }, consume: { samples, _, _ in
            let copy = Array(samples)
            heard.samples.withLock { $0 += copy }
        }, interrupted: { heard.interruptions.withLock { $0 += 1 } })
    }

    @Test func aRefusedMicrophoneGivesWayToTheNext() async throws {
        let first = FakeMicrophone("a", .fails), second = FakeMicrophone("b")
        let heard = Heard()
        let line = line([first, second], heard: heard)
        try await line.open()
        second.send([0.1, 0.2])
        #expect(second.isOpen)
        #expect(heard.count == 2)
        line.close()
        #expect(await waits { second.closed == 1 })
    }

    @Test func aStuckMicrophoneGivesWayAndClosesItselfWhenItReturns() async throws {
        let stuck = FakeMicrophone("a", .hangs), spare = FakeMicrophone("b")
        let heard = Heard()
        let line = line([stuck, spare], heard: heard, limit: 0.05)
        try await line.open()
        #expect(spare.isOpen)
        stuck.release()
        #expect(await waits { stuck.closed == 1 })
        #expect(spare.isOpen)
        line.close()
    }

    @Test func aStuckListeningNeverHoldsTheNextOne() async throws {
        let stuck = FakeMicrophone("a", .hangs)
        let first = line([stuck], limit: 0.05)
        await #expect(throws: AudioCaptureError.self) { try await first.open() }
        let healthy = FakeMicrophone("a")
        let second = line([healthy])
        try await second.open()
        #expect(healthy.isOpen)
        second.close()
        stuck.release()
    }

    @Test func theLastRefusalIsReported() async {
        let line = line([FakeMicrophone("a", .fails), FakeMicrophone("b", .fails)])
        await #expect(throws: FakeMicrophone.Refused.self) { try await line.open() }
        let none = self.line([])
        await #expect(throws: AudioCaptureError.self) { try await none.open() }
    }

    @Test func anUnpluggedMicrophoneIsReplacedInTheSameListening() async throws {
        let headset = FakeMicrophone("a"), builtIn = FakeMicrophone("b")
        let heard = Heard()
        let plugged = OSAllocatedUnfairLock(initialState: true)
        let line = MicrophoneLine(limits: .init(gap: 30), candidates: { _ in
            (plugged.withLock { $0 } ? [headset, builtIn] : [builtIn]).map { $0.candidate() }
        }, consume: { samples, _, _ in
            let copy = Array(samples)
            heard.samples.withLock { $0 += copy }
        }, interrupted: { heard.interruptions.withLock { $0 += 1 } })
        try await line.open()
        headset.send([0.1])
        headset.hold([0.2])
        plugged.withLock { $0 = false }
        headset.unplug()
        #expect(await waits { builtIn.isOpen })
        builtIn.send([0.3])
        #expect(heard.samples.withLock { $0 } == [0.1, 0.2, 0.3])
        #expect(await waits { headset.closed == 1 })
        #expect(heard.losses == 0)
        line.close()
    }

    @Test func losingTheOnlyMicrophoneIsSignaledOnce() async throws {
        let only = FakeMicrophone("a")
        let heard = Heard()
        let plugged = OSAllocatedUnfairLock(initialState: true)
        let line = MicrophoneLine(limits: .init(gap: 30), candidates: { _ in
            plugged.withLock { $0 } ? [only.candidate()] : []
        }, consume: { _, _, _ in }, interrupted: { heard.interruptions.withLock { $0 += 1 } })
        try await line.open()
        plugged.withLock { $0 = false }
        only.unplug()
        #expect(await waits { heard.losses == 1 })
        only.unplug()
        try await Task.sleep(nanoseconds: 30_000_000)
        #expect(heard.losses == 1)
        line.close()
        #expect(await waits { only.closed == 1 })
    }

    @Test func aMicrophoneThatStopsWithoutSayingSoIsReopened() async throws {
        let mute = FakeMicrophone("a"), spare = FakeMicrophone("b")
        let line = line([mute, spare], limit: 0.05, limits: .init(gap: 0.05, check: 0.01))
        try await line.open()
        // Muet deux fois : l'écoute passe au suivant.
        #expect(await waits { mute.opened == 2 && spare.isOpen })
        line.close()
    }

    @Test func closingDeliversWhatIsAlreadyCapturedThenNothing() async throws {
        let microphone = FakeMicrophone("a")
        let heard = Heard()
        let line = line([microphone], heard: heard)
        try await line.open()
        microphone.hold([0.5, 0.6])
        line.close()
        #expect(heard.samples.withLock { $0 } == [0.5, 0.6])
        microphone.send([0.7])
        #expect(heard.count == 2)
    }

    @Test func closingWhileOpeningNeverLeavesTheMicrophoneOpen() async throws {
        let slow = FakeMicrophone("a", .hangs)
        let line = line([slow])
        let opening = Task { try await line.open() }
        try await Task.sleep(nanoseconds: 20_000_000)
        line.close()
        await #expect(throws: CancellationError.self) { try await opening.value }
        slow.release()
        #expect(await waits { slow.closed == 1 || (slow.opened == 0 && !slow.isOpen) })
        #expect(!slow.isOpen)
    }

    @Test func whatFollowsTheEndNeverWaitsForAMicrophoneThatDoesNotClose() async throws {
        let sticky = FakeMicrophone("a", closeHangs: true)
        let line = line([sticky], limits: .init(gap: 30, release: 0.05))
        try await line.open()
        line.close()
        let followed = OSAllocatedUnfairLock(initialState: 0)
        line.afterClose { followed.withLock { $0 += 1 } }
        #expect(await waits { followed.withLock { $0 } == 1 })
        #expect(sticky.closed == 0)
        sticky.release()
        #expect(await waits { sticky.closed == 1 })
        #expect(followed.withLock { $0 } == 1)
    }

    /// Réessayer, Continuer, Plus tard et la fermeture du premier lancement arrêtent le vumètre sur le fil principal.
    @Test func theMeterStopsWithoutWaitingForAStuckStart() async throws {
        let stuck = FakeMicrophone("a", .hangs)
        let meter = MicrophoneMeter { _ in [stuck.candidate()] }
        let starting = Task { try await meter.start(deviceUID: nil) { _ in } }
        try await Task.sleep(nanoseconds: 20_000_000)
        let stopped = OSAllocatedUnfairLock(initialState: false)
        Thread.detachNewThread {
            meter.stop()
            stopped.withLock { $0 = true }
        }
        #expect(await waits(within: 2) { stopped.withLock { $0 } })
        await #expect(throws: CancellationError.self) { try await starting.value }
        stuck.release()
        #expect(await waits { !stuck.isOpen })
    }
}
