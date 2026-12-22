import Foundation
import WispadCore
import os

/// Ce qu'on garde d'un paquet du micro pendant l'accueil : de quoi agiter le trait, rien de ce qui est dit.
struct SoundLevel: Equatable, Sendable {
    /// Niveau, en dBFS.
    var decibels: Double
    /// Durée du paquet, en secondes.
    var seconds: Double
    /// 0 : voyelle grave ; 1 : « s », « ch ».
    var brightness: Double = 0

    static let silence = SoundLevel(decibels: SignalLevel.silence, seconds: 0)

    /// Niveaux par bande, comme ceux d'une vraie dictée.
    var bands: [Float] {
        let level = SignalLevel.meterFraction(decibels)
        return (0..<SpectrumAnalyzer.bandCount).map { Float(level * pow(0.74 + 0.26 * brightness, Double($0))) }
    }
}

/// Test du micro de l'accueil. Seuls le niveau et le timbre de chaque paquet sortent d'ici ; l'audio n'est ni écrit, ni
/// gardé, ni envoyé.
protocol MicrophoneMetering: AnyObject, Sendable {
    /// `onSound` est appelé sur le fil principal.
    func start(deviceUID: String?, onSound: @escaping @MainActor @Sendable (SoundLevel) -> Void) async throws
    func stop()
}

final class MicrophoneMeter: MicrophoneMetering, @unchecked Sendable {
    private let current = OSAllocatedUnfairLock<MicrophoneLine?>(initialState: nil)
    private let candidates: @Sendable (_ deviceUID: String?) -> [MicrophoneLine.Candidate]

    /// Un seul micro est essayé, celui que l'écran nomme : en prendre un autre fausserait le test.
    init(candidates: @escaping @Sendable (String?) -> [MicrophoneLine.Candidate] = { uid in
        AudioInputDevices.preferred(chosen: uid).prefix(1).map { device in
            MicrophoneLine.Candidate(
                source: HALMicrophone(uid: device.uid),
                queue: DispatchQueue(label: "com.yatofix.wispad.vumetre", qos: .userInitiated),
                uid: device.uid, kind: "\(device.transport)", limit: 4
            )
        }
    }) {
        self.candidates = candidates
    }

    func start(deviceUID: String?, onSound: @escaping @MainActor @Sendable (SoundLevel) -> Void) async throws {
        let candidates = candidates
        let line = MicrophoneLine(candidates: { _ in candidates(deviceUID) }, consume: { samples, channels, rate in
            // La voie la plus forte, comme pendant une dictée.
            let frames = samples.count / channels
            let sound = (0..<channels).map { Self.sound(samples, channel: $0, stride: channels, frames: frames, rate: rate) }
                .max { $0.decibels < $1.decibels } ?? .silence
            Task { @MainActor in onSound(sound) }
        })
        replace(with: line)
        do {
            try await line.open()
        } catch {
            line.close()
            throw error
        }
    }

    /// Rend la main tout de suite, même si l'ouverture du micro est restée bloquée.
    func stop() {
        replace(with: nil)
    }

    private func replace(with line: MicrophoneLine?) {
        current.withLock { held -> MicrophoneLine? in
            defer { held = line }
            return held
        }?.close()
    }

    /// Le timbre vient du nombre de passages par zéro : environ deux fois la fréquence dominante.
    private static func sound(_ samples: UnsafeBufferPointer<Float>, channel: Int, stride: Int, frames: Int, rate: Double) -> SoundLevel {
        guard frames > 0 else { return .silence }
        var sum = 0.0, crossings = 0, previous: Float = 0
        for frame in 0..<frames {
            let value = samples[frame * stride + channel]
            sum += Double(value) * Double(value)
            if (value < 0) != (previous < 0) { crossings += 1 }
            previous = value
        }
        let seconds = Double(frames) / rate
        let pitch = Double(crossings) / 2 / seconds
        return SoundLevel(decibels: SignalLevel.decibels(rms: (sum / Double(frames)).squareRoot()), seconds: seconds,
                          brightness: min(1, max(0, (pitch - 700) / 3_300)))
    }
}
