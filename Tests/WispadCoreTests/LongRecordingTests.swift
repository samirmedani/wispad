import Foundation
import Testing
@testable import WispadCore

/// Un enregistrement au-delà de la limite d'envoi d'un service part en morceaux, sans couper un mot ni en perdre un.
struct LongRecordingTests {
    @Test func theCutFallsInThePause() async throws {
        // 30 s de voix, avec une seule pause d'une seconde, vers 11 s.
        let loud = { (seconds: Double) in (0..<Int(seconds * 16_000)).map { Int16($0 % 2 == 0 ? 4_000 : -4_000) } }
        let samples = loud(11) + [Int16](repeating: 0, count: 16_000) + loud(18)
        let url = try write(samples)
        defer { try? FileManager.default.removeItem(at: url) }

        var pieces: [[Int16]] = []
        let text = try await BatchTranscriber.inPieces(fileURL: url, maxChunkBytes: 14 * 32_000) { piece in
            let data = try Data(contentsOf: piece).dropFirst(44)
            pieces.append(Data(data).withUnsafeBytes { Array($0.bindMemory(to: Int16.self)) })
            return " morceau \(pieces.count) "
        }

        #expect(pieces.count == 3)
        #expect(pieces.flatMap { $0 } == samples, "aucun son perdu ni répété")
        let cut = Double(try #require(pieces.first).count) / 16_000
        #expect(cut > 11 && cut < 12, "coupé à \(cut) s")
        #expect(text == "morceau 1 morceau 2 morceau 3")
        let left = try FileManager.default.contentsOfDirectory(atPath: url.deletingLastPathComponent().path)
        #expect(!left.contains { $0.hasPrefix(url.deletingPathExtension().lastPathComponent + "-part") })
    }

    @Test func aShortOneLeavesWhole() async throws {
        let url = try write([Int16](repeating: 100, count: 16_000))
        defer { try? FileManager.default.removeItem(at: url) }
        let text = try await BatchTranscriber.inPieces(fileURL: url) { $0 == url ? "entier" : "coupé" }
        #expect(text == "entier")
    }

    private func write(_ samples: [Int16]) throws -> URL {
        let pcm = samples.withUnsafeBytes { Data($0) }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("wispad-long-\(UUID().uuidString).wav")
        try (WAVHeader.make(dataBytes: pcm.count, sampleRate: 16_000) + pcm).write(to: url)
        return url
    }
}
