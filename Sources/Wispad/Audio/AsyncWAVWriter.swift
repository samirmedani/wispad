import Foundation
import WispadCore
import os

/// Fichier d'une écoute, écrit hors du fil du micro et par blocs d'une demi-seconde : le disque se réveille deux fois
/// par seconde au lieu de cinquante. Une fermeture inattendue de Wispad ne perd que le dernier bloc.
final class AsyncWAVWriter: @unchecked Sendable {
    static let blockBytes = 16_000

    private struct State {
        var pending = Data()
        var scheduled = false
        var closed = false
    }

    private let queue = DispatchQueue(label: "com.yatofix.wispad.wav-writer", qos: .utility)
    private let state = OSAllocatedUnfairLock(initialState: State())
    private let wav: WAVStream
    let url: URL

    init(url: URL, sampleRate: Int) throws {
        self.url = url
        wav = try WAVStream(url: url, sampleRate: sampleRate)
    }

    func append(_ data: Data) {
        guard !data.isEmpty else { return }
        let ready = state.withLock { current -> Bool in
            guard !current.closed else { return false }
            current.pending.append(data)
            guard current.pending.count >= Self.blockBytes, !current.scheduled else { return false }
            current.scheduled = true
            return true
        }
        if ready { queue.async { self.write() } }
    }

    /// Écrit ce qui reste et ferme le fichier. Ce qui arrive ensuite est ignoré.
    func close() -> (url: URL, duration: Double) {
        state.withLock { $0.closed = true }
        return queue.sync {
            write()
            let duration = wav.durationSeconds
            wav.close()
            return (url, duration)
        }
    }

    private func write() {
        let block = state.withLock { current -> Data in
            defer {
                current.pending = Data()
                current.scheduled = false
            }
            return current.pending
        }
        wav.append(block)
    }
}
