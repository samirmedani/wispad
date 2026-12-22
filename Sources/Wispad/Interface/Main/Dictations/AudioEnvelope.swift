import AVFoundation
import Foundation

/// Volume de la voix le long d'un enregistrement, de 0 à 1 : de quoi dessiner l'audio d'une dictée.
struct AudioEnvelope: Equatable, Sendable {
    var levels: [Float]

    static let points = 200
    static let quiet = AudioEnvelope(levels: Array(repeating: 0, count: points))

    /// Lu par morceaux, hors du fil principal : dix minutes d'audio ne prennent ni mémoire ni image à l'écran.
    static func load(_ url: URL, points: Int = points) async -> AudioEnvelope? {
        await Task.detached(priority: .userInitiated) { read(url, points: points) }.value
    }

    static func read(_ url: URL, points: Int = points) -> AudioEnvelope? {
        guard points > 0, let file = try? AVAudioFile(forReading: url), file.length > 0 else { return nil }
        let step = max(1, Int(file.length) / points)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(min(step, 1 << 20))) else { return nil }
        var levels: [Float] = []
        levels.reserveCapacity(points)
        while levels.count < points, file.framePosition < file.length {
            if Task.isCancelled { return nil }
            // Une fraction de chaque tranche suffit à en connaître le volume.
            let next = file.framePosition + AVAudioFramePosition(step)
            guard (try? file.read(into: buffer, frameCount: AVAudioFrameCount(min(step, 4_096)))) != nil,
                  let samples = buffer.floatChannelData?[0], buffer.frameLength > 0 else { break }
            var sum: Float = 0
            for index in 0..<Int(buffer.frameLength) { sum += samples[index] * samples[index] }
            levels.append((sum / Float(buffer.frameLength)).squareRoot())
            file.framePosition = min(next, file.length)
        }
        guard !levels.isEmpty else { return nil }
        return AudioEnvelope(levels: normalized(levels))
    }

    /// La voix la plus forte arrive à 1, le bruit de fond reste à plat ; un son isolé n'écrase pas le reste.
    static func normalized(_ levels: [Float]) -> [Float] {
        let sorted = levels.sorted()
        let floor = sorted[sorted.count / 10]
        let top = sorted[min(sorted.count - 1, sorted.count * 95 / 100)]
        guard top - floor > 0.000_5 else { return levels.map { _ in 0 } }
        return levels.map { min(1, max(0, ($0 - floor) / (top - floor))).squareRoot() }
    }

    /// Volume à une position de 0 à 1, entre deux mesures.
    func level(at position: Double) -> Float {
        guard levels.count > 1 else { return levels.first ?? 0 }
        let place = min(1, max(0, position)) * Double(levels.count - 1)
        let index = min(levels.count - 2, Int(place))
        let part = Float(place - Double(index))
        return levels[index] * (1 - part) + levels[index + 1] * part
    }
}
