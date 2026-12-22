import Accelerate
import Foundation

/// Garde seulement l'énergie récente du micro, jamais les échantillons ni les mots.
/// Une fin encore parlée peut recevoir quelques paquets de plus avant de fermer le micro.
/// Le silence exigé dépasse la coupure d'une consonne (« t », « p ») : un mot relâché en cours (« vente ») finit
/// d'être entendu au lieu d'être deviné à partir de sa première syllabe.
public struct VoiceTail: Sendable {
    public static let maximumWait: TimeInterval = 0.6
    public static let quietSeconds: TimeInterval = 0.15
    private static let freshSeconds: TimeInterval = 0.10
    /// Au tout début, la pièce ne s'est pas encore fait entendre : un son net compte comme de la voix, pour ne pas couper un
    /// mot dit et relâché aussitôt.
    private static let unknownRoomSeconds: TimeInterval = 0.5
    private static let clearSound = 0.0015
    private var ear = Ear.quickToClose
    private var firstAudioAt: TimeInterval?
    private var lastAudioAt: TimeInterval?
    private var lastVoiceAt: TimeInterval?

    public init() {}

    public mutating func note(rms: Double, at now: TimeInterval) {
        guard rms.isFinite, rms >= 0, now.isFinite, lastAudioAt.map({ now >= $0 }) ?? true else { return }
        let sound = ear.hear(rms, seconds: lastAudioAt.map { now - $0 } ?? 0)
        let began = firstAudioAt ?? now
        (firstAudioAt, lastAudioAt) = (began, now)
        if sound == .voice || (now - began < Self.unknownRoomSeconds && rms >= Self.clearSound) { lastVoiceAt = now }
    }

    /// Pas d'attente au repos, après une pause, ou si le micro ne livre plus de paquet récent.
    public func needsMoreAudio(at now: TimeInterval) -> Bool {
        guard now.isFinite, let lastAudioAt, let lastVoiceAt,
              now >= lastAudioAt, now - lastAudioAt <= Self.freshSeconds else { return false }
        // L'absence de paquet pendant l'attente n'est pas un silence : un tap peut livrer de plus gros blocs.
        // Seuls les paquets réellement observés peuvent attester la retombée de la voix.
        return lastAudioAt - lastVoiceAt < Self.quietSeconds
    }

    /// RMS du PCM16 mono déjà produit pour le fichier et le flux. Vectorisé via Accelerate.
    public static func rms(pcm16 data: Data) -> Double {
        let count = data.count / MemoryLayout<Int16>.size
        guard count > 0 else { return 0 }
        let chunkCapacity = 1_024
        var totalSquares = 0.0
        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            let aligned = Int(bitPattern: base) & (MemoryLayout<Int16>.alignment - 1) == 0
            withUnsafeTemporaryAllocation(of: Float.self, capacity: min(count, chunkCapacity)) { floatBuf in
                guard let floatPtr = floatBuf.baseAddress else { return }
                var offset = 0
                if aligned {
                    let samples = raw.bindMemory(to: Int16.self).baseAddress!
                    while offset < count {
                        let chunk = min(chunkCapacity, count - offset)
                        vDSP_vflt16(samples.advanced(by: offset), 1, floatPtr, 1, vDSP_Length(chunk))
                        var sum: Float = 0
                        vDSP_svesq(floatPtr, 1, &sum, vDSP_Length(chunk))
                        totalSquares += Double(sum)
                        offset += chunk
                    }
                } else {
                    withUnsafeTemporaryAllocation(of: Int16.self, capacity: min(count, chunkCapacity)) { int16Buf in
                        guard let int16Ptr = int16Buf.baseAddress else { return }
                        while offset < count {
                            let chunk = min(chunkCapacity, count - offset)
                            memcpy(int16Ptr, base.advanced(by: offset * 2), chunk * 2)
                            vDSP_vflt16(int16Ptr, 1, floatPtr, 1, vDSP_Length(chunk))
                            var sum: Float = 0
                            vDSP_svesq(floatPtr, 1, &sum, vDSP_Length(chunk))
                            totalSquares += Double(sum)
                            offset += chunk
                        }
                    }
                }
            }
        }
        return sqrt(totalSquares / Double(count)) / 32_768.0
    }
}
