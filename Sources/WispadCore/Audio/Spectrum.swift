import Accelerate
import Foundation

/// Énergie par bande de fréquence, pour l'affichage du spectre pendant la dictée.
/// Les échantillons ne servent qu'au calcul et ne sont jamais conservés au-delà de la fenêtre.
public final class SpectrumAnalyzer: @unchecked Sendable {
    public static let bandCount = 6

    private static let size = 512
    private static let log2n: vDSP_Length = 9
    private static let sampleRate = 16_000.0

    private let setup: FFTSetup
    private var window = [Float](repeating: 0, count: SpectrumAnalyzer.size)
    /// Tampon circulaire de taille fixe (512) pour éviter tout `removeFirst` O(N) sur les paquets audio.
    private var ring = [Float](repeating: 0, count: SpectrumAnalyzer.size)
    private var ringHead = 0
    private var ringCount = 0
    private var ordered = [Float](repeating: 0, count: SpectrumAnalyzer.size)
    private var scratch: [Float] = []
    /// Tampons du calcul, entièrement réécrits à chaque tranche : la boucle audio (une tranche toutes les 16 ms)
    /// n'alloue plus quatre tableaux par tranche.
    private var windowed = [Float](repeating: 0, count: SpectrumAnalyzer.size)
    private var real = [Float](repeating: 0, count: SpectrumAnalyzer.size / 2)
    private var imaginary = [Float](repeating: 0, count: SpectrumAnalyzer.size / 2)
    private var magnitudes = [Float](repeating: 0, count: SpectrumAnalyzer.size / 2)
    /// Moins d'un hop, reporté au paquet suivant pour ne pas allonger artificiellement le spectre.
    private var frameRemainder = Data()
    private var scale = VoiceScale()
    private let edges: [Int]

    public init() {
        setup = vDSP_create_fftsetup(Self.log2n, FFTRadix(kFFTRadix2))!
        vDSP_hann_window(&window, vDSP_Length(Self.size), Int32(vDSP_HANN_NORM))
        // Bandes logarithmiques de 150 Hz à 5 kHz : la voix occupe surtout le bas du spectre.
        let binWidth = Self.sampleRate / Double(Self.size)
        edges = (0...Self.bandCount).map { index in
            let frequency = 150 * pow(5_000.0 / 150.0, Double(index) / Double(Self.bandCount))
            return max(1, Int(frequency / binWidth))
        }
    }

    deinit {
        vDSP_destroy_fftsetup(setup)
    }

    /// PCM 16 bits mono 16 kHz → niveau 0…1 par bande, du grave à l'aigu, à l'échelle de la voix entendue.
    public func bands(pcm16 data: Data) -> [Float] {
        data.withUnsafeBytes { raw in
            bands(raw: raw)
        }
    }

    private func appendSamples(from raw: UnsafeRawBufferPointer) {
        let count = raw.count / MemoryLayout<Int16>.size
        guard count > 0, let base = raw.baseAddress else { return }
        var scale: Float = 1.0 / 32_768.0
        let aligned = Int(bitPattern: base) & (MemoryLayout<Int16>.alignment - 1) == 0

        @inline(__always)
        func convert(count n: Int, byteOffset: Int, into dest: UnsafeMutablePointer<Float>) {
            if aligned {
                let src = base.advanced(by: byteOffset).assumingMemoryBound(to: Int16.self)
                vDSP_vflt16(src, 1, dest, 1, vDSP_Length(n))
            } else {
                withUnsafeTemporaryAllocation(of: Int16.self, capacity: n) { alignedCopy in
                    memcpy(alignedCopy.baseAddress!, base.advanced(by: byteOffset), n * 2)
                    vDSP_vflt16(alignedCopy.baseAddress!, 1, dest, 1, vDSP_Length(n))
                }
            }
            vDSP_vsmul(dest, 1, &scale, dest, 1, vDSP_Length(n))
        }

        if count >= Self.size {
            let skip = count - Self.size
            ring.withUnsafeMutableBufferPointer { dst in
                convert(count: Self.size, byteOffset: skip * 2, into: dst.baseAddress!)
            }
            ringHead = 0
            ringCount = Self.size
            return
        }

        if scratch.count < count {
            scratch = [Float](repeating: 0, count: count)
        }
        scratch.withUnsafeMutableBufferPointer { buf in
            convert(count: count, byteOffset: 0, into: buf.baseAddress!)
            let writeIndex = (ringHead + ringCount) % Self.size
            let availableBeforeWrap = Self.size - writeIndex
            let first = min(count, availableBeforeWrap)
            ring.replaceSubrange(writeIndex..<(writeIndex + first), with: buf[0..<first])
            if count > first {
                ring.replaceSubrange(0..<(count - first), with: buf[first..<count])
            }
            if ringCount + count <= Self.size {
                ringCount += count
            } else {
                let overflow = ringCount + count - Self.size
                ringHead = (ringHead + overflow) % Self.size
                ringCount = Self.size
            }
        }
    }

    private func bands(raw: UnsafeRawBufferPointer) -> [Float] {
        appendSamples(from: raw)
        guard ringCount == Self.size else {
            return Array(repeating: 0, count: Self.bandCount)
        }
        let half = Self.size / 2
        if ringHead == 0 {
            vDSP_vmul(ring, 1, window, 1, &windowed, 1, vDSP_Length(Self.size))
        } else {
            let tail = Self.size - ringHead
            ordered.replaceSubrange(0..<tail, with: ring[ringHead..<Self.size])
            ordered.replaceSubrange(tail..<Self.size, with: ring[0..<ringHead])
            vDSP_vmul(ordered, 1, window, 1, &windowed, 1, vDSP_Length(Self.size))
        }
        real.withUnsafeMutableBufferPointer { realPointer in
            imaginary.withUnsafeMutableBufferPointer { imaginaryPointer in
                var split = DSPSplitComplex(realp: realPointer.baseAddress!, imagp: imaginaryPointer.baseAddress!)
                windowed.withUnsafeBufferPointer { pointer in
                    pointer.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: half) { complex in
                        vDSP_ctoz(complex, 2, &split, 1, vDSP_Length(half))
                    }
                }
                vDSP_fft_zrip(setup, &split, 1, Self.log2n, FFTDirection(FFT_FORWARD))
                vDSP_zvabs(&split, 1, &magnitudes, 1, vDSP_Length(half))
            }
        }
        let decibels = (0..<Self.bandCount).map { band -> Double in
            let low = edges[band]
            let high = min(half, max(edges[band + 1], low + 1))
            let peak = (magnitudes[low..<high].max() ?? 0) / Float(Self.size)
            // Les aigus portent moins d'énergie : +4 dB par bande pour garder un spectre lisible.
            return Double(20 * log10(max(peak, 1e-9))) + Double(band) * 4
        }
        scale.follow(decibels.max() ?? 0, seconds: Double(raw.count / MemoryLayout<Int16>.size) / Self.sampleRate)
        return decibels.map(scale.level)
    }
}

/// L'échelle de l'affichage suit la personne : un chuchotement agite le trait autant qu'une voix posée, une voix forte ne le
/// colle pas au plafond, et le bruit de la pièce reste plat.
struct VoiceScale: Equatable, Sendable {
    /// Étendue montrée sous le plus fort de la voix, en dB. Dans le bruit, elle se resserre jusqu'à `narrowest`.
    private static let span = 42.0
    private static let narrowest = 14.0
    private static let tops = -60.0...0.0
    /// Une voix dépasse d'au moins autant le bruit de la pièce.
    private static let voiceOverRoom = 12.0
    /// Le bruit de la pièce se lit dans les creux des dernières secondes.
    private static let slice = 0.5
    private static let slices = 16
    /// Avant, un premier son est peut-être déjà la voix, pas la pièce.
    private static let unknownRoom = 0.3

    /// Le fort de la voix. Au départ, celui d'une voix posée près d'un micro ordinaire.
    private var loud = -30.0
    private var spoken = 0.0
    private var elapsed = 0.0
    private var lows: [Double] = []
    private var sliceLength = 0.0

    private var bottom = -69.0
    private var top = -27.0

    /// `strongest` : la bande la plus forte de cette tranche, en dB.
    mutating func follow(_ strongest: Double, seconds: Double) {
        elapsed += seconds
        // Un micro coupé envoie des zéros : ce n'est pas le bruit de la pièce.
        guard strongest > -120 else { return }
        if lows.isEmpty || sliceLength >= Self.slice {
            lows.append(strongest)
            if lows.count > Self.slices { lows.removeFirst() }
            sliceLength = 0
        }
        lows[lows.count - 1] = min(lows[lows.count - 1], strongest)
        sliceLength += seconds
        if strongest > loud {
            loud += (strongest - loud) * (1 - exp(-seconds / 0.08))
        } else if strongest > (lows.min() ?? strongest) + Self.voiceOverRoom {
            // Vite au début, le temps de trouver la voix de la personne, puis lentement : une phrase garde son relief.
            spoken += seconds
            loud += (strongest - loud) * (1 - exp(-seconds / min(6, 0.15 + spoken)))
        }
        let hush = (lows.min() ?? strongest) + 8
        top = min(Self.tops.upperBound, max(Self.tops.lowerBound, loud + 3))
        bottom = max(top - Self.span, elapsed < Self.unknownRoom ? min(hush, -62) : hush)
        top = max(top, bottom + Self.narrowest)
    }

    func level(_ decibels: Double) -> Float {
        Float(min(1, max(0, (decibels - bottom) / (top - bottom))))
    }
}

public extension SpectrumAnalyzer {
    /// Une image par tranche complète de `hop` échantillons. Le reliquat attend le paquet suivant :
    /// des petits paquets micro ne créent ainsi ni image supplémentaire ni retard d'affichage.
    func frames(pcm16 data: Data, hop: Int = 256) -> [[Float]] {
        guard hop > 0 else { return [] }
        let bytesPerHop = hop * MemoryLayout<Int16>.size
        var input = frameRemainder
        input.append(data)
        let completeBytes = input.count / bytesPerHop * bytesPerHop
        var frames: [[Float]] = []
        frames.reserveCapacity(completeBytes / bytesPerHop)
        input.withUnsafeBytes { raw in
            for offset in stride(from: 0, to: completeBytes, by: bytesPerHop) {
                frames.append(bands(raw: UnsafeRawBufferPointer(rebasing: raw[offset..<(offset + bytesPerHop)])))
            }
        }
        // Une copie bornée évite de conserver le stockage du paquet entier derrière une tranche.
        frameRemainder = input.subdata(in: completeBytes..<input.count)
        return frames
    }
}

/// Rejoue les images du spectre à l'heure où leur son a été capté, avec un retard d'un paquet micro.
/// Sans cela, l'affichage saute à chaque paquet (~10 par seconde) au lieu de suivre la voix.
public struct BandTimeline: Sendable {
    /// Au-delà, le retard s'accumule : on repart de l'instant présent.
    public static let maxBacklog = 0.2
    /// Image passée depuis plus longtemps à l'arrivée d'un paquet : plus rien ne la lira (écran en veille ou
    /// débranché pendant l'écoute, le spectre n'est plus redessiné).
    public static let staleAfter = 1.0

    private var queue: [(time: Double, bands: [Float])] = []
    private var head = 0
    private var latest: [Float]
    private var lastScheduled = -Double.infinity

    /// Images gardées pour l'affichage.
    var pendingFrames: Int { queue.count - head }

    public init(bandCount: Int = SpectrumAnalyzer.bandCount) {
        latest = Array(repeating: 0, count: bandCount)
    }

    public mutating func push(_ frames: [[Float]], arrival: Double, hopSeconds: Double) {
        guard !frames.isEmpty else { return }
        // Sans lecture du spectre, les images s'empilaient pendant toute l'écoute (62 par seconde). Seule la dernière
        // des images passées compte, comme dans `current(at:)` : les autres sont oubliées.
        while head < queue.count, queue[head].time <= arrival - Self.staleAfter {
            latest = queue[head].bands
            head += 1
        }
        compactIfNeeded()
        var start = max(arrival, lastScheduled + hopSeconds)
        if start - arrival > Self.maxBacklog {
            start = arrival
            queue.removeAll(keepingCapacity: true)
            head = 0
        }
        for (index, frame) in frames.enumerated() {
            queue.append((start + Double(index) * hopSeconds, frame))
        }
        lastScheduled = start + Double(frames.count - 1) * hopSeconds
    }

    /// Dernière image due à cet instant.
    public mutating func current(at time: Double) -> [Float] {
        while head < queue.count, queue[head].time <= time {
            latest = queue[head].bands
            head += 1
        }
        compactIfNeeded()
        return latest
    }

    private mutating func compactIfNeeded() {
        if head >= queue.count {
            queue.removeAll(keepingCapacity: true)
            head = 0
        } else if head >= 32, head * 2 >= queue.count {
            queue.removeFirst(head)
            head = 0
        }
    }
}
