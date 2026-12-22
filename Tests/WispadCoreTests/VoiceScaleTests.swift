import Foundation
import Testing
@testable import WispadCore

/// Le trait de la bulle suit la voix de la personne, quel que soit son niveau, et ignore la pièce.
struct VoiceScaleTests {
    /// Un chuchotement, une voix posée et une voix qui porte agitent le trait de la même façon.
    @Test(arguments: [0.002, 0.05, 0.7])
    func everyVoiceMovesTheThread(loudness: Double) {
        let strengths = strengths(of: syllables(loudness: loudness, seconds: 4)).dropFirst(60).sorted()
        // La moitié du temps est un creux : le milieu d'une syllabe se lit aux trois quarts.
        let middle = strengths[strengths.count * 3 / 4], high = strengths[strengths.count * 19 / 20]
        #expect(middle > 0.4 && middle < 0.97, "au milieu : \(middle)")
        #expect(high > 0.7, "au plus fort : \(high)")
        #expect(strengths[strengths.count / 20] < 0.25, "entre deux syllabes, le trait retombe")
    }

    /// Ventilateur, rue, souffle du micro : dès que la pièce est connue, le trait reste droit.
    @Test(arguments: [-75.0, -55, -40])
    func theRoomStaysFlat(decibels: Double) {
        var random = Noise()
        let samples = (0..<48_000).map { _ in random.next() * 3.0.squareRoot() * pow(10, decibels / 20) }
        #expect((strengths(of: samples).dropFirst(30).max() ?? 1) < 0.08)
    }

    /// Dans le bruit, la voix se voit encore.
    @Test func aVoiceStandsOutOfTheNoise() {
        var random = Noise()
        let room = { random.next() * 0.005 }
        let quiet = (0..<16_000).map { _ in room() }
        let spoken = syllables(loudness: 0.05, seconds: 2).map { $0 + room() }
        let strengths = strengths(of: quiet + spoken)
        #expect((strengths[30..<60].max() ?? 1) < 0.08)
        #expect((strengths[65...].max() ?? 0) > 0.6)
    }

    /// Les premiers mots se voient tout de suite, sans attendre que l'échelle se règle.
    @Test func theFirstSyllableShows() {
        let strengths = strengths(of: syllables(loudness: 0.03, seconds: 1))
        #expect((strengths.prefix(15).max() ?? 0) > 0.4)
    }

    private func strengths(of samples: [Double]) -> [Double] {
        let pcm = samples.map { Int16(max(-32_768, min(32_767, $0 * 32_768))) }
        return SpectrumAnalyzer().frames(pcm16: pcm.withUnsafeBytes { Data($0) }).map(VoiceString.strength)
    }

    /// Quatre syllabes par seconde, plus ou moins appuyées, séparées par de vrais creux, sur le souffle d'un micro.
    private func syllables(loudness: Double, seconds: Double) -> [Double] {
        var random = Noise()
        return (0..<Int(seconds * 16_000)).map { index in
            let time = Double(index) / 16_000
            let stress = [1, 0.4, 0.7, 0.3][Int(time * 4) % 4]
            let opening = stress * pow(max(0, sin(2 * .pi * 4 * time)), 0.5)
            let voice = sin(2 * .pi * 220 * time) + 0.4 * sin(2 * .pi * 900 * time) + 0.2 * sin(2 * .pi * 2_400 * time)
            return loudness * opening * voice / 1.6 + random.next() * 0.000_1
        }
    }

    private struct Noise {
        private var state: UInt64 = 7
        mutating func next() -> Double {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Double(state >> 33) / Double(1 << 31) * 2 - 1
        }
    }
}
