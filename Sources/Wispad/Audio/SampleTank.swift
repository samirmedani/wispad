import AudioToolbox
import Foundation

/// Échantillons en transit entre le fil temps réel de CoreAudio et le fil de travail du micro.
///
/// Le fil temps réel ne fait que copier : deux tampons alloués d'avance, échangés sous un verrou tenu le temps
/// d'échanger deux pointeurs. Ni allocation, ni conversion, ni attente du fil de travail.
final class SampleTank: @unchecked Sendable {
    /// Le fil de travail n'est réveillé que pour un lot d'au moins cette durée : 50 réveils par seconde au plus.
    static let batchSeconds = 0.02
    /// Au-delà, le fil de travail est en panne : le son le plus récent est perdu plutôt que la mémoire du Mac.
    static let heldSeconds = 1.0

    private let lock: UnsafeMutablePointer<os_unfair_lock>
    private var writing: UnsafeMutablePointer<Float>
    private var reading: UnsafeMutablePointer<Float>
    private let capacity: Int
    private let batch: Int
    private var filled = 0
    private var channels = 0
    private var announced = false

    init(sampleRate: Double, channels: Int) {
        let width = max(1, channels)
        capacity = max(4_096, Int(sampleRate * Self.heldSeconds)) * width
        batch = max(1, Int(sampleRate * Self.batchSeconds))
        writing = .allocate(capacity: capacity)
        reading = .allocate(capacity: capacity)
        lock = .allocate(capacity: 1)
        lock.initialize(to: os_unfair_lock())
    }

    deinit {
        writing.deallocate()
        reading.deallocate()
        lock.deinitialize(count: 1)
        lock.deallocate()
    }

    /// Fil temps réel : range un paquet, voies entrelacées. Vrai quand un lot attend le fil de travail (une fois par lot).
    func write(_ list: UnsafePointer<AudioBufferList>) -> Bool {
        let buffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: list))
        var width = 0
        var frames = Int.max
        for buffer in buffers {
            let own = Int(buffer.mNumberChannels)
            guard own > 0, buffer.mData != nil else { continue }
            width += own
            frames = min(frames, Int(buffer.mDataByteSize) / (own * MemoryLayout<Float>.size))
        }
        guard width > 0, frames > 0, frames != Int.max else { return false }

        os_unfair_lock_lock(lock)
        defer { os_unfair_lock_unlock(lock) }
        if width != channels {
            // Le micro a changé de voies : le reste du lot précédent (moins de 20 ms) ne s'entrelace plus avec la suite.
            channels = width
            filled = 0
            announced = false
        }
        guard filled + frames * width <= capacity else { return false }
        let base = writing.advanced(by: filled)
        var offset = 0
        for buffer in buffers {
            let own = Int(buffer.mNumberChannels)
            guard own > 0, let data = buffer.mData else { continue }
            let source = data.assumingMemoryBound(to: Float.self)
            if own == width {
                base.update(from: source, count: frames * width)
            } else {
                for frame in 0..<frames {
                    for channel in 0..<own { base[frame * width + offset + channel] = source[frame * own + channel] }
                }
            }
            offset += own
        }
        filled += frames * width
        guard !announced, filled >= batch * width else { return false }
        announced = true
        return true
    }

    /// Fil de travail seulement : prend tout ce qui attend.
    func take(_ body: (UnsafeBufferPointer<Float>, _ channels: Int) -> Void) {
        os_unfair_lock_lock(lock)
        swap(&writing, &reading)
        let count = filled
        let width = channels
        filled = 0
        announced = false
        os_unfair_lock_unlock(lock)
        guard count > 0, width > 0 else { return }
        body(UnsafeBufferPointer(start: reading, count: count), width)
    }
}
