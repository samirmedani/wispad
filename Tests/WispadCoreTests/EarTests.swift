import Foundation
import Testing
@testable import WispadCore

struct EarTests {
    /// Syllabes de 140 ms et creux de 40 ms, puis un silence : part des paquets de voix entendus dans chaque passage.
    private func share(of voice: Double, over room: Double, ear: inout Ear) -> (spoken: Double, silent: Double) {
        var count = 0
        // Un son réel ne tient jamais son niveau : 15 % d'un paquet à l'autre.
        func hear(_ level: Double) -> Bool {
            count += 1
            return ear.hear(level * (1 + 0.15 * sin(Double(count) * 2.4)), seconds: 0.02) == .voice
        }
        var spoken = 0
        for index in 0..<180 where hear(index % 9 < 7 ? voice : max(room, voice * 0.05)) { spoken += 1 }
        for _ in 0..<50 { _ = hear(room) }
        let silent = (0..<200).filter { _ in hear(room) }.count
        return (Double(spoken) / 140, Double(silent) / 200)
    }

    /// Voix posée, voix basse, chuchotement, micro réglé très bas : la même parole, entendue de la même façon.
    @Test(arguments: [0.1, 0.02, 0.004, 0.001, 0.0004], [0.2, 0.08])
    func everyVoiceIsHeardWhateverItsLevel(_ voice: Double, _ voiceShare: Double) {
        var ear = Ear(voiceShare: voiceShare)
        let heard = share(of: voice, over: voice * 0.03, ear: &ear)
        // Les tout premiers paquets, avant le moindre creux, peuvent encore passer pour la pièce.
        #expect(heard.spoken >= 0.94 && heard.silent < 0.05, "voix à \(voice) : \(heard)")
    }

    /// Un clic de touche ouvre souvent la dictée : le chuchotement qui suit n'est jamais pris pour du silence.
    @Test func aKeyClickDoesNotHideAWhisper() {
        var ear = Ear()
        for _ in 0..<3 { _ = ear.hear(0.12, seconds: 0.02) }
        for _ in 0..<40 { _ = ear.hear(0.000_2, seconds: 0.02) }
        for index in 0..<90 where index % 9 < 7 { #expect(ear.hear(0.002, seconds: 0.02) != .silence) }
    }

    /// Une voix normale laisse de côté le souffle d'une pièce calme, même après une longue pause.
    @Test func aQuietRoomStaysSilentBehindANormalVoice() {
        var ear = Ear()
        #expect(share(of: 0.06, over: 0.000_4, ear: &ear).silent == 0)
        #expect((0..<500).allSatisfy { _ in ear.hear(0.000_6, seconds: 0.02) == .silence })
    }

    @Test func aMissingLevelIsSilence() {
        var ear = Ear()
        #expect(ear.hear(.nan, seconds: 0.02) == .silence && ear.hear(.infinity, seconds: 0.02) == .silence && ear.hear(0, seconds: 0.02) == .silence)
    }
}

struct LevelMeterTests {
    private func sound(_ count: Int, _ value: (Double) -> Double) -> [Int16] {
        (0..<count).map { Int16((value(Double($0) / 16_000) * 32_768).rounded()) }
    }

    private func level(_ samples: [Int16], packet: Int = 320) -> Double {
        var meter = LevelMeter(), last = 0.0
        for start in stride(from: 0, to: samples.count, by: packet) {
            samples.withUnsafeBufferPointer { last = meter.rms(UnsafeBufferPointer(rebasing: $0[start..<min(samples.count, start + packet)])) }
        }
        return last
    }

    @Test func aVoiceKeepsItsLevel() {
        let tone = sound(16_000) { 0.1 * sin(2 * .pi * 500 * $0) }
        #expect(abs(level(tone) - 0.0707) < 0.004)
        // La taille des paquets ne change rien.
        #expect(abs(level(tone, packet: 160) - level(tone)) < 0.004)
    }

    /// Micro au signal décalé, ventilation à 30 Hz : ils ne comptent presque plus.
    @Test func rumbleAndOffsetAreLeftOut() {
        #expect(level(sound(16_000) { _ in 0.05 }) < 0.000_1)
        #expect(level(sound(16_000) { 0.05 * sin(2 * .pi * 30 * $0) }) < 0.01)
    }

    @Test func anEmptyPacketSaysNothing() {
        var meter = LevelMeter()
        #expect([Int16]().withUnsafeBufferPointer { meter.rms($0) } == 0)
    }
}
