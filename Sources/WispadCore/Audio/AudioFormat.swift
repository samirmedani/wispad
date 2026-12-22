import AVFoundation
import Foundation

public enum PCM16Resampler {
    public static func resample(_ input: Data, from inputRate: Int, to outputRate: Int) -> Data {
        if inputRate == outputRate { return input }
        let inputCount = input.count / 2
        guard inputCount > 0, inputRate > 0, outputRate > 0 else { return Data() }
        let outputCount = max(1, Int((Double(inputCount) * Double(outputRate) / Double(inputRate)).rounded(.toNearestOrAwayFromZero)))
        var output = Data(count: outputCount * MemoryLayout<Int16>.size)
        input.withUnsafeBytes { inputRaw in
            let inputSamples = inputRaw.bindMemory(to: Int16.self)
            output.withUnsafeMutableBytes { outputRaw in
                let outputSamples = outputRaw.bindMemory(to: Int16.self)
                if inputCount == 1 {
                    for index in 0..<outputCount {
                        outputSamples[index] = inputSamples[0]
                    }
                    return
                }
                let last = Double(inputCount - 1)
                let scale = last / Double(max(outputCount - 1, 1))
                for index in 0..<outputCount {
                    let position = Double(index) * scale
                    let left = min(Int(position), inputCount - 1)
                    let right = min(left + 1, inputCount - 1)
                    let fraction = position - Double(left)
                    let value = Double(inputSamples[left]) + (Double(inputSamples[right]) - Double(inputSamples[left])) * fraction
                    outputSamples[index] = Int16(max(-32768, min(32767, value.rounded())))
                }
            }
        }
        return output
    }
}

public enum WAVHeader {
    public static func make(dataBytes: Int, sampleRate: Int, channels: Int = 1, bitsPerSample: Int = 16) -> Data {
        let blockAlign = channels * bitsPerSample / 8
        let byteRate = sampleRate * blockAlign
        var data = Data()
        data.append(contentsOf: [UInt8]("RIFF".utf8))
        data.appendLE(UInt32(36 + dataBytes))
        data.append(contentsOf: [UInt8]("WAVE".utf8))
        data.append(contentsOf: [UInt8]("fmt ".utf8))
        data.appendLE(UInt32(16))
        data.appendLE(UInt16(1))
        data.appendLE(UInt16(channels))
        data.appendLE(UInt32(sampleRate))
        data.appendLE(UInt32(byteRate))
        data.appendLE(UInt16(blockAlign))
        data.appendLE(UInt16(bitsPerSample))
        data.append(contentsOf: [UInt8]("data".utf8))
        data.appendLE(UInt32(dataBytes))
        return data
    }
}

public final class WAVStream: @unchecked Sendable {
    private let handle: FileHandle
    private var dataBytes = 0
    public let sampleRate: Int
    public let url: URL

    public var durationSeconds: Double {
        Double(dataBytes / 2) / Double(sampleRate)
    }

    public init(url: URL, sampleRate: Int) throws {
        self.url = url
        self.sampleRate = sampleRate
        let directory = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600])
        handle = try FileHandle(forWritingTo: url)
        try handle.write(contentsOf: WAVHeader.make(dataBytes: 0, sampleRate: sampleRate))
    }

    public func append(_ pcm: Data) {
        guard !pcm.isEmpty else { return }
        do {
            try handle.write(contentsOf: pcm)
            dataBytes += pcm.count
        } catch {
            // A full disk should not crash a dictation. The caller still has the live transcript.
        }
    }

    public func close() {
        do {
            try handle.seek(toOffset: 0)
            try handle.write(contentsOf: WAVHeader.make(dataBytes: dataBytes, sampleRate: sampleRate))
            try handle.close()
        } catch {
            try? handle.close()
        }
    }

    /// Le son d'un enregistrement de Wispad, sans son en-tête : 16 bits, mono.
    public static func pcm(of url: URL, sampleRate: Int = 16_000) throws -> Data {
        let file = try Data(contentsOf: url, options: .mappedIfSafe)
        return file.dropFirst(WAVHeader.make(dataBytes: 0, sampleRate: sampleRate).count)
    }

    /// Fichier d'une écoute que Wispad n'a pas pu fermer (fermeture inattendue) : son en-tête dit encore 0 octet.
    /// Il reçoit la taille réelle des données. Rend la durée, nil si le fichier est absent, illisible ou vide.
    public static func repair(url: URL, sampleRate: Int = 16_000) -> Double? {
        let headerSize = WAVHeader.make(dataBytes: 0, sampleRate: sampleRate).count
        guard let handle = try? FileHandle(forUpdating: url) else { return nil }
        defer { try? handle.close() }
        guard let size = try? handle.seekToEnd(), size > UInt64(headerSize) else { return nil }
        let available = Int(size) - headerSize
        let dataBytes = available - available % 2
        guard dataBytes > 0 else { return nil }
        do {
            try handle.seek(toOffset: 0)
            try handle.write(contentsOf: WAVHeader.make(dataBytes: dataBytes, sampleRate: sampleRate))
        } catch {
            return nil
        }
        return Double(dataBytes / 2) / Double(sampleRate)
    }
}

/// Découpe un fichier WAV PCM 16 bits mono en tranches bornées, pour la limite de 25 Mo des services de transcription.
/// Chaque coupe tombe au moment le plus calme des dernières secondes de la tranche, jamais au milieu d'un mot.
public enum WAVChunker {
    public static let defaultMaxChunkBytes = 24 * 1_024 * 1_024
    private static let searchSeconds = 10.0
    private static let hushSeconds = 0.2

    public struct SplitResult: Sendable {
        public var urls: [URL]
        public var temporaryURLs: [URL]
    }

    public static func splitIfNeeded(
        fileURL: URL,
        maxChunkBytes: Int = defaultMaxChunkBytes,
        sampleRate: Int = 16_000
    ) throws -> SplitResult {
        let headerSize = WAVHeader.make(dataBytes: 0, sampleRate: sampleRate).count
        let attrs = try FileManager.default.attributesOfItem(atPath: fileURL.path)
        let totalSize = (attrs[.size] as? NSNumber)?.intValue ?? 0
        guard totalSize > maxChunkBytes + headerSize, maxChunkBytes >= 1024 else {
            return SplitResult(urls: [fileURL], temporaryURLs: [])
        }
        let alignedMax = maxChunkBytes - (maxChunkBytes % 2)
        let reader = try FileHandle(forReadingFrom: fileURL)
        defer { try? reader.close() }
        try reader.seek(toOffset: UInt64(headerSize))

        let tempDir = fileURL.deletingLastPathComponent()
        let baseName = fileURL.deletingPathExtension().lastPathComponent
        var chunks: [URL] = []
        var index = 0
        while true {
            guard let slice = try reader.read(upToCount: alignedMax), !slice.isEmpty else { break }
            var usable = slice.count - (slice.count % 2)
            guard usable > 0 else { break }
            let end = try reader.offset()
            if end < UInt64(totalSize) {
                usable = quietCut(in: slice.prefix(usable), sampleRate: sampleRate)
                try reader.seek(toOffset: end - UInt64(slice.count - usable))
            }
            let pcm = usable == slice.count ? slice : slice.prefix(usable)
            let chunkURL = tempDir.appendingPathComponent("\(baseName)-part-\(index).wav")
            FileManager.default.createFile(atPath: chunkURL.path, contents: nil, attributes: [.posixPermissions: 0o600])
            let writer = try FileHandle(forWritingTo: chunkURL)
            do {
                try writer.write(contentsOf: WAVHeader.make(dataBytes: pcm.count, sampleRate: sampleRate))
                try writer.write(contentsOf: pcm)
                try writer.close()
            } catch {
                try? writer.close()
                for created in chunks + [chunkURL] { try? FileManager.default.removeItem(at: created) }
                throw error
            }
            chunks.append(chunkURL)
            index += 1
        }
        if chunks.isEmpty {
            return SplitResult(urls: [fileURL], temporaryURLs: [])
        }
        return SplitResult(urls: chunks, temporaryURLs: chunks)
    }

    /// Octets à garder : jusqu'au milieu du passage le plus calme, cherché au plus dans le dernier quart.
    private static func quietCut(in pcm: Data, sampleRate: Int) -> Int {
        let step = max(1, Int(Double(sampleRate) * hushSeconds) / 2)
        return pcm.withUnsafeBytes { raw in
            let samples = raw.bindMemory(to: Int16.self)
            let searched = min(samples.count / 4, Int(Double(sampleRate) * searchSeconds))
            var best = samples.count, calmest = Double.infinity
            var start = samples.count - searched
            while start + 2 * step <= samples.count {
                let energy = samples[start..<(start + 2 * step)].reduce(0.0) { $0 + Double($1) * Double($1) }
                if energy <= calmest { (calmest, best) = (energy, start + step) }
                start += step
            }
            return best * 2
        }
    }
}

/// La dictée dont le micro écrit le fichier, notée dès son début : si Wispad se ferme sans prévenir (plantage), son
/// audio est retrouvé au lancement suivant et rangé dans l'historique, prêt à transcrire. Aucun texte ni contexte.
public struct InterruptedDictation: Equatable, Sendable {
    public var path: String
    public var provider: String
    public var model: String
    public var appName: String?
    public var bundleID: String?
    public var savedAt: Date

    public init(path: String, provider: String, model: String, appName: String?, bundleID: String?, savedAt: Date = Date()) {
        self.path = path
        self.provider = provider
        self.model = model
        self.appName = appName
        self.bundleID = bundleID
        self.savedAt = savedAt
    }

    public static let defaultsKey = "wispad.dictation.interrupted"
    /// Au-delà, l'audio a pu être effacé par la conservation : la note ne décrit plus rien d'utile.
    public static let lifetime: TimeInterval = 24 * 60 * 60

    public func save(defaults: UserDefaults = .standard) {
        var record: [String: Any] = ["path": path, "provider": provider, "model": model, "saved": savedAt.timeIntervalSince1970]
        if let appName { record["app"] = appName }
        if let bundleID { record["bundle"] = bundleID }
        defaults.set(record, forKey: Self.defaultsKey)
    }

    /// Audio de la note, laissée en place.
    public static func pendingPath(defaults: UserDefaults = .standard) -> String? {
        defaults.dictionary(forKey: defaultsKey)?["path"] as? String
    }

    /// La note, effacée dès la lecture ; nil si elle manque, est incomplète ou trop vieille.
    public static func take(defaults: UserDefaults = .standard, now: Date = Date()) -> InterruptedDictation? {
        guard let record = defaults.dictionary(forKey: defaultsKey) else { return nil }
        defaults.removeObject(forKey: defaultsKey)
        guard let path = record["path"] as? String, !path.isEmpty,
              let provider = record["provider"] as? String, let model = record["model"] as? String,
              let saved = record["saved"] as? Double, (0...lifetime).contains(now.timeIntervalSince1970 - saved) else { return nil }
        return InterruptedDictation(path: path, provider: provider, model: model, appName: record["app"] as? String,
                                    bundleID: record["bundle"] as? String, savedAt: Date(timeIntervalSince1970: saved))
    }
}

private extension Data {
    mutating func appendLE<T: FixedWidthInteger>(_ value: T) {
        var little = value.littleEndian
        Swift.withUnsafeBytes(of: &little) { append(contentsOf: $0) }
    }
}

public enum AudioCompressor {
    /// Convertit un fichier WAV PCM en FLAC sans perte (16 kHz / 16 bits par défaut, selon la source).
    /// Lance une erreur si le fichier source est absent, vide ou invalide pour permettre le repli WAV.
    public static func encodeFLAC(fromWAV wavURL: URL, outputURL: URL? = nil) throws -> URL {
        let inputFile = try AVAudioFile(forReading: wavURL)
        guard inputFile.length > 0 else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let sourceFormat = inputFile.fileFormat
        let sampleRate = sourceFormat.sampleRate > 0 ? sourceFormat.sampleRate : 16_000
        let channels = max(1, sourceFormat.channelCount)
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatFLAC,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: channels,
            AVLinearPCMBitDepthKey: 16
        ]
        let targetURL = outputURL ?? FileManager.default.temporaryDirectory
            .appendingPathComponent("wispad-\(UUID().uuidString).flac")
        try? FileManager.default.removeItem(at: targetURL)
        do {
            // Portée locale pour que AVAudioFile finalise l'en-tête FLAC à sa désallocation avant retour.
            try {
                let outputFile = try AVAudioFile(forWriting: targetURL, settings: settings)
                let processingFormat = inputFile.processingFormat
                let capacity: AVAudioFrameCount = 65_536
                guard let buffer = AVAudioPCMBuffer(pcmFormat: processingFormat, frameCapacity: capacity) else {
                    throw CocoaError(.fileWriteUnknown)
                }
                while inputFile.framePosition < inputFile.length {
                    buffer.frameLength = 0
                    try inputFile.read(into: buffer)
                    guard buffer.frameLength > 0 else { break }
                    try outputFile.write(from: buffer)
                }
            }()
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: targetURL.path)
            return targetURL
        } catch {
            try? FileManager.default.removeItem(at: targetURL)
            throw error
        }
    }
}
