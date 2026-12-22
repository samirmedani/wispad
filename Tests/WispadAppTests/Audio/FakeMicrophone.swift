import Foundation
import os
@testable import WispadApp

/// Micro simulé : s'ouvre, refuse ou reste bloqué, comme CoreAudio sait le faire. Aucun vrai micro n'est touché.
final class FakeMicrophone: MicrophoneSource, @unchecked Sendable {
    enum Behavior: Sendable { case opens, fails, hangs }

    struct Refused: Error {}

    private struct State {
        var sink: MicrophoneSink?
        var held: [[Float]] = []
        var opened = 0
        var closed = 0
    }

    let name: String
    private let behavior: Behavior
    private let closeHangs: Bool
    private let gate = DispatchSemaphore(value: 0)
    private let state = OSAllocatedUnfairLock(uncheckedState: State())

    init(_ name: String = "micro", _ behavior: Behavior = .opens, closeHangs: Bool = false) {
        self.name = name
        self.behavior = behavior
        self.closeHangs = closeHangs
    }

    var opened: Int { state.withLockUnchecked { $0.opened } }
    var closed: Int { state.withLockUnchecked { $0.closed } }
    var isOpen: Bool { state.withLockUnchecked { $0.sink != nil } }

    func open(_ sink: MicrophoneSink) throws {
        switch behavior {
        case .opens: break
        case .fails: throw Refused()
        case .hangs: gate.wait()
        }
        state.withLockUnchecked {
            $0.sink = sink
            $0.opened += 1
        }
    }

    func drain() {
        let (sink, held) = state.withLockUnchecked { current -> (MicrophoneSink?, [[Float]]) in
            defer { current.held = [] }
            return (current.sink, current.held)
        }
        for samples in held { samples.withUnsafeBufferPointer { sink?.samples($0, 1, 16_000) } }
    }

    func close() {
        if closeHangs { gate.wait() }
        state.withLockUnchecked {
            $0.sink = nil
            $0.closed += 1
        }
    }

    /// Rend la main à l'appel bloqué.
    func release() { gate.signal() }

    func send(_ samples: [Float], channels: Int = 1, rate: Double = 16_000) {
        let sink = state.withLockUnchecked { $0.sink }
        samples.withUnsafeBufferPointer { sink?.samples($0, channels, rate) }
    }

    /// Déjà capté, pas encore remis : attend `drain`.
    func hold(_ samples: [Float]) { state.withLockUnchecked { $0.held.append(samples) } }

    func unplug() { state.withLockUnchecked { $0.sink }?.lost() }

    func candidate(limit: TimeInterval = 5) -> MicrophoneLine.Candidate {
        MicrophoneLine.Candidate(source: self, queue: DispatchQueue(label: "wispad-tests.\(name)"), uid: name, kind: name, limit: limit)
    }
}

/// Attend qu'une condition devienne vraie, sans durée fixe.
func waits(within seconds: TimeInterval = 5, _ condition: @Sendable () -> Bool) async -> Bool {
    let deadline = Date().addingTimeInterval(seconds)
    while Date() < deadline {
        if condition() { return true }
        try? await Task.sleep(nanoseconds: 3_000_000)
    }
    return condition()
}

func tone(_ count: Int, level: Float = 0.3) -> [Float] {
    (0..<count).map { level * sin(Float($0) * 0.17) }
}
