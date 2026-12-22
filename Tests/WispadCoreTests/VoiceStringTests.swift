import Foundation
import Testing
import WispadCore

@Suite struct VoiceStringTests {
    private let vowel: [Float] = [0.9, 0.8, 0.5, 0.3, 0.1, 0.05]
    private let hiss: [Float] = [0.05, 0.05, 0.1, 0.3, 0.7, 0.9]

    private func crossings(_ string: VoiceString) -> Int {
        let samples = stride(from: 0.0, to: 0.5, by: 0.004).map { string.point(age: $0).offset }
        return zip(samples, samples.dropFirst()).filter { $0 * $1 < 0 }.count
    }

    @Test func silenceIsAStraightLine() {
        var string = VoiceString()
        #expect(string.isStill)
        string.advance(by: 1, bands: [])
        string.advance(by: 1, bands: Array(repeating: 0.04, count: 6))
        #expect(string.isStill)
        #expect(string.point(age: 0.2) == .rest)
    }

    @Test func theWaveTravelsFromTheVoiceToTheCaret() {
        var string = VoiceString()
        string.advance(by: 0.1, bands: vowel)
        #expect(string.point(age: 0.02).swell > 0.6)
        #expect(string.point(age: 0.3).swell == 0)
        string.advance(by: 0.3, bands: [])
        // Partie il y a 0,3 s : l'onde est passée, la voix s'est tue derrière elle.
        #expect(string.point(age: 0.32).swell > 0.6)
        #expect(string.point(age: 0).swell < 0.15)
        for _ in 0..<200 { string.advance(by: 1.0 / 60, bands: []) }
        #expect(string.isStill)
    }

    @Test func aHissDrawsTighterRipplesThanAVowel() {
        var low = VoiceString(), high = VoiceString()
        low.advance(by: 1, bands: vowel)
        high.advance(by: 1, bands: hiss)
        #expect(crossings(high) > crossings(low) + 3)
    }

    /// La même voix dessine la même onde à 60 et à 120 images par seconde.
    @Test func theScreenRateDoesNotChangeTheWave() {
        var slow = VoiceString(), fast = VoiceString()
        for _ in 0..<30 { slow.advance(by: 1.0 / 60, bands: vowel) }
        for _ in 0..<60 { fast.advance(by: 1.0 / 120, bands: vowel) }
        #expect(abs(slow.point(age: 0.1).swell - fast.point(age: 0.1).swell) < 0.02)
        #expect((-1...1).contains(slow.point(age: 0.1).offset))
        #expect(slow.point(age: 60) == .rest)
    }
}
