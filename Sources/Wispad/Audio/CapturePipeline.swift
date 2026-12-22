import Accelerate
import AVFoundation
import Foundation
import QuartzCore
import WispadCore
import os

/// Du son brut d'un micro aux paquets d'une dictée : une voie, 16 kHz mono 16 bits, 20 ms par paquet. Chaque paquet va au
/// fichier, au spectre de la bulle et à la transcription.
///
/// Un paquet se traite sous un seul verrou, sorties comprises : après `close()`, plus rien ne sort. Les sorties ne
/// doivent donc jamais rappeler la capture.
final class CapturePipeline: @unchecked Sendable {
    static let sampleRate = 16_000.0
    static let packetSamples = 320
    /// Un micro qui s'allume (Bluetooth surtout) livre d'abord des zéros parfaits. Ils sont écartés, au plus ce temps :
    /// le signal « prêt » attend le vrai son. Au-delà, un micro qui coupe le silence passe quand même.
    static let warmUpSeconds = 0.8

    struct Outputs: Sendable {
        var pcm: (@Sendable (Data) -> Void)?
        var pcmWithRMS: (@Sendable (Data, Double) -> Void)?
    }

    /// Ce que lit l'interface, à part : elle n'attend jamais le traitement d'un paquet.
    private struct Display {
        var timeline = BandTimeline()
        var voiceTail = VoiceTail()
        var lastArrival: TimeInterval?
        var tailWaiters: [UUID: CheckedContinuation<Void, Never>] = [:]
        var digitalSilence = 0.0
    }

    private let lock = NSLock()
    private let display = OSAllocatedUnfairLock(initialState: Display())
    private let writer: AsyncWAVWriter
    private let outputs: Outputs
    private let analyzer = SpectrumAnalyzer()
    private var meter = LevelMeter()
    private let target: AVAudioFormat
    private var picker = ChannelPicker()
    private var energies: [Float] = []
    private var converter: AVAudioConverter?
    private var input: AVAudioPCMBuffer?
    private var output: AVAudioPCMBuffer?
    private var pending: [Int16] = []
    private var emittedSamples = 0
    private var warmingUp = 0.0
    private var warm = false
    private var closed = false

    init(url: URL, outputs: Outputs) throws {
        guard let target = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: Self.sampleRate, channels: 1, interleaved: true) else {
            throw AudioCaptureError.engine(String(localized: "Format audio 16 kHz indisponible."))
        }
        self.target = target
        self.outputs = outputs
        writer = try AsyncWAVWriter(url: url, sampleRate: Int(Self.sampleRate))
        pending.reserveCapacity(4_096)
    }

    var url: URL { writer.url }

    // MARK: - Son

    /// Voies entrelacées d'un micro, à sa fréquence.
    func accept(_ samples: UnsafeBufferPointer<Float>, channels: Int, sampleRate: Double) {
        lock.lock()
        defer { lock.unlock() }
        guard !closed, channels > 0, sampleRate > 0, let base = samples.baseAddress else { return }
        let frames = samples.count / channels
        guard frames > 0, prepare(sampleRate: sampleRate, frames: frames),
              let input, let mono = input.floatChannelData?[0] else { return }
        let seconds = Double(frames) / sampleRate
        pick(base, channels: channels, frames: frames, seconds: seconds, into: mono)
        input.frameLength = AVAudioFrameCount(frames)

        var peak: Float = 0
        vDSP_maxmgv(mono, 1, &peak, vDSP_Length(frames))
        let digital = peak == 0
        display.withLock { $0.digitalSilence = digital ? $0.digitalSilence + seconds : 0 }
        if !warm {
            if digital, warmingUp < Self.warmUpSeconds {
                warmingUp += seconds
                return
            }
            warm = true
        }
        convert(input)
        emitPackets()
    }

    /// Ferme le fichier après y avoir écrit le dernier fragment de paquet. `drained` passe entre les deux, avec la durée
    /// du son sorti : le fichier, lui, attend le disque.
    func close(drained: (_ seconds: Double) -> Void = { _ in }) -> (url: URL, duration: Double) {
        lock.lock()
        if !closed {
            flushConverter()
            emitPackets(last: true)
            closed = true
        }
        converter = nil
        let seconds = Double(emittedSamples) / Self.sampleRate
        lock.unlock()
        drained(seconds)
        let waiters = display.withLock { current -> [CheckedContinuation<Void, Never>] in
            defer { current.tailWaiters.removeAll() }
            return Array(current.tailWaiters.values)
        }
        for waiter in waiters { waiter.resume() }
        return writer.close()
    }

    /// Le convertisseur suit la fréquence du micro, qui change avec un autre micro ou un casque Bluetooth.
    private func prepare(sampleRate: Double, frames: Int) -> Bool {
        if converter?.inputFormat.sampleRate != sampleRate {
            flushConverter()
            guard let source = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: 1, interleaved: false),
                  let next = AVAudioConverter(from: source, to: target) else { return false }
            next.sampleRateConverterQuality = AVAudioQuality.high.rawValue
            next.primeMethod = .none
            converter = next
            input = nil
        }
        guard let converter else { return false }
        if (input?.frameCapacity ?? 0) < AVAudioFrameCount(frames) {
            let capacity = AVAudioFrameCount(max(frames, 4_096))
            input = AVAudioPCMBuffer(pcmFormat: converter.inputFormat, frameCapacity: capacity)
            let converted = AVAudioFrameCount((Double(capacity) * Self.sampleRate / sampleRate).rounded(.up)) + 512
            output = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: converted)
        }
        return input != nil && output != nil
    }

    private func pick(_ base: UnsafePointer<Float>, channels: Int, frames: Int, seconds: Double, into mono: UnsafeMutablePointer<Float>) {
        guard channels > 1 else {
            mono.update(from: base, count: frames)
            return
        }
        if energies.count != channels { energies = [Float](repeating: 0, count: channels) }
        for channel in 0..<channels {
            vDSP_measqv(base.advanced(by: channel), vDSP_Stride(channels), &energies[channel], vDSP_Length(frames))
        }
        var unchanged: Float = 1
        let chosen = picker.note(energies: energies, seconds: seconds)
        vDSP_vsmul(base.advanced(by: chosen), vDSP_Stride(channels), &unchanged, mono, 1, vDSP_Length(frames))
    }

    /// `buffer` nil : fin du son, le convertisseur rend ce qu'il retenait.
    private func convert(_ buffer: AVAudioPCMBuffer?) {
        guard let converter, let output else { return }
        var given = false
        while true {
            output.frameLength = 0
            var error: NSError?
            let status = converter.convert(to: output, error: &error) { _, state in
                guard let buffer, !given else {
                    state.pointee = buffer == nil ? .endOfStream : .noDataNow
                    return nil
                }
                given = true
                state.pointee = .haveData
                return buffer
            }
            let count = Int(output.frameLength)
            if count > 0, let samples = output.int16ChannelData?[0] {
                pending.append(contentsOf: UnsafeBufferPointer(start: samples, count: count))
            }
            // Le tampon de sortie couvre un paquet entier : une seconde passe ne sert qu'à une fin plus longue.
            guard status == .haveData, count == Int(output.frameCapacity) else { return }
        }
    }

    private func flushConverter() {
        guard converter != nil else { return }
        convert(nil)
        converter = nil
    }

    private func emitPackets(last: Bool = false) {
        var start = 0
        while pending.count - start >= Self.packetSamples {
            emit(start..<(start + Self.packetSamples))
            start += Self.packetSamples
        }
        if last, start < pending.count {
            emit(start..<pending.count)
            start = pending.count
        }
        if start > 0 { pending.removeFirst(start) }
    }

    private func emit(_ range: Range<Int>) {
        guard !range.isEmpty else { return }
        let (packet, level) = pending.withUnsafeBufferPointer { samples in
            let sound = UnsafeBufferPointer(rebasing: samples[range])
            return (Data(buffer: sound), meter.rms(sound))
        }
        emittedSamples += range.count
        writer.append(packet)
        let frames = analyzer.frames(pcm16: packet, hop: 256)
        let arrival = CACurrentMediaTime()
        let waiters = display.withLock { current -> [CheckedContinuation<Void, Never>] in
            current.timeline.push(frames, arrival: arrival, hopSeconds: 256 / Self.sampleRate)
            current.voiceTail.note(rms: level, at: arrival)
            current.lastArrival = arrival
            guard !current.tailWaiters.isEmpty, !current.voiceTail.needsMoreAudio(at: arrival) else { return [] }
            defer { current.tailWaiters.removeAll() }
            return Array(current.tailWaiters.values)
        }
        for waiter in waiters { waiter.resume() }
        outputs.pcm?(packet)
        outputs.pcmWithRMS?(packet, level)
    }

    // MARK: - Lecture

    /// Bandes à afficher maintenant, rejouées tranche par tranche entre deux paquets.
    var bands: [Float] {
        let now = CACurrentMediaTime()
        return display.withLock { $0.timeline.current(at: now) }
    }

    /// Durée (secondes) du silence parfait en cours : un vrai micro souffle toujours un peu. Micro coupé par son
    /// bouton, capot fermé, ou accès retiré.
    var digitalSilence: TimeInterval { display.withLock { $0.digitalSilence } }

    /// Fin encore parlée : attendre sa retombée, sans jamais ajouter une attente à une pause déjà silencieuse.
    var needsVoiceTail: Bool {
        let now = CACurrentMediaTime()
        return display.withLock { $0.voiceTail.needsMoreAudio(at: now) }
    }

    /// Attend que la voix retombe, au plus `VoiceTail.maximumWait`. Ne ferme rien.
    func finishVoiceTail() async {
        let deadline = CACurrentMediaTime() + VoiceTail.maximumWait
        while !Task.isCancelled {
            let now = CACurrentMediaTime()
            guard now < deadline else { return }
            let wakeAt: TimeInterval? = display.withLock { current in
                guard current.voiceTail.needsMoreAudio(at: now) else { return nil }
                // Sans nouveau paquet au-delà de 0,10 s, `needsMoreAudio` retombe à faux.
                return min(deadline, (current.lastArrival ?? now) + 0.105)
            }
            guard let wakeAt else { return }
            let id = UUID()
            await withTaskCancellationHandler {
                await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                    let registered = display.withLock { current -> Bool in
                        let now = CACurrentMediaTime()
                        guard !Task.isCancelled, now < deadline, current.voiceTail.needsMoreAudio(at: now) else { return false }
                        current.tailWaiters[id] = continuation
                        return true
                    }
                    guard registered else {
                        continuation.resume()
                        return
                    }
                    let delay = UInt64(max(1, (wakeAt - CACurrentMediaTime()) * 1_000_000_000))
                    Task { [weak self] in
                        try? await Task.sleep(nanoseconds: delay)
                        self?.wake(id)
                    }
                }
            } onCancel: {
                wake(id)
            }
        }
    }

    private func wake(_ id: UUID) {
        display.withLock { $0.tailWaiters.removeValue(forKey: id) }?.resume()
    }
}
