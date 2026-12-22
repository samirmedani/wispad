import Foundation
import Testing
@testable import WispadCore

struct VoiceTailTests {
    private func pcm(_ values: [Int16]) -> Data {
        values.withUnsafeBytes { Data($0) }
    }

    @Test func anUnusedOrSilentMicrophoneNeedsNoTail() {
        var tail = VoiceTail()
        #expect(!tail.needsMoreAudio(at: 0))
        tail.note(rms: VoiceTail.rms(pcm16: pcm(Array(repeating: 0, count: 160))), at: 1)
        #expect(!tail.needsMoreAudio(at: 1))
    }

    @Test func aVoicedLastPacketGetsItsNaturalEnding() {
        var tail = VoiceTail()
        let voiced = pcm(Array(repeating: Int16(3_000), count: 160))
        tail.note(rms: VoiceTail.rms(pcm16: voiced), at: 1)
        #expect(tail.needsMoreAudio(at: 1))
        tail.note(rms: 0, at: 1.01)
        #expect(tail.needsMoreAudio(at: 1.01))
        tail.note(rms: 0, at: 1.10)
        #expect(tail.needsMoreAudio(at: 1.10))
        tail.note(rms: 0, at: 1.16)
        #expect(!tail.needsMoreAudio(at: 1.16))
    }

    /// « ven… » relâché pendant la coupure du « t » : la fin du mot reste attendue, puis le silence ferme le micro.
    @Test func aConsonantGapInsideAWordDoesNotCloseTheTail() {
        var tail = VoiceTail()
        var time = 1.0
        for _ in 0..<20 { tail.note(rms: 0.1, at: time); time += 0.01 }
        for _ in 0..<8 { tail.note(rms: 0, at: time); time += 0.01 }
        #expect(tail.needsMoreAudio(at: time - 0.01))
        for _ in 0..<15 { tail.note(rms: 0.08, at: time); time += 0.01 }
        #expect(tail.needsMoreAudio(at: time - 0.01))
        for _ in 0..<16 { tail.note(rms: 0, at: time); time += 0.01 }
        #expect(!tail.needsMoreAudio(at: time - 0.01))
    }

    @Test func theWaitStaysBoundedBelowASecond() {
        #expect(VoiceTail.maximumWait <= 0.6)
        #expect(VoiceTail.quietSeconds < VoiceTail.maximumWait)
    }

    @Test func aLongFinalPauseAddsNoWait() {
        var tail = VoiceTail()
        tail.note(rms: 0.1, at: 1)
        tail.note(rms: 0, at: 1.2)
        #expect(!tail.needsMoreAudio(at: 1.2))
    }

    @Test func aStoppedMicrophoneCannotKeepTheTailWaiting() {
        var tail = VoiceTail()
        tail.note(rms: 0.1, at: 1)
        #expect(!tail.needsMoreAudio(at: 1.11))
    }

    @Test func waitingWithoutANewPacketIsNotProofOfSilence() {
        var tail = VoiceTail()
        tail.note(rms: 0.1, at: 1)
        #expect(tail.needsMoreAudio(at: 1.05))
        tail.note(rms: 0.1, at: 1.08)
        #expect(tail.needsMoreAudio(at: 1.09))
    }

    @Test(arguments: [0.002, 0.004]) func quietRoomNoiseAfterSpeechDoesNotReopenTheTail(noise: Double) {
        var tail = VoiceTail()
        tail.note(rms: 0.1, at: 1)
        for index in 1...500 { tail.note(rms: noise, at: 1 + Double(index) / 100) }
        #expect(!tail.needsMoreAudio(at: 6))
        tail.note(rms: noise * 3, at: 6.01)
        #expect(tail.needsMoreAudio(at: 6.01))
    }

    @Test func thePeakAdaptsAfterTheSpeakerGetsQuieter() {
        var tail = VoiceTail()
        var time = 1.0
        func say(_ level: Double, _ seconds: Double) {
            for _ in 0..<Int(seconds / 0.02) { tail.note(rms: level, at: time); time += 0.02 }
        }
        say(0.5, 1)
        say(0.000_4, 3)
        say(0.005, 0.3)
        #expect(tail.needsMoreAudio(at: time - 0.02))
        say(0.000_4, 0.2)
        #expect(!tail.needsMoreAudio(at: time - 0.02))
    }

    /// Un mot chuchoté a la même fin qu'un mot dit à voix haute.
    @Test func aWhisperedWordKeepsItsEnding() {
        var tail = VoiceTail()
        var time = 1.0
        for index in 0..<60 { tail.note(rms: index % 10 < 7 ? 0.000_9 : 0.000_1, at: time); time += 0.02 }
        for _ in 0..<5 { tail.note(rms: 0.000_9, at: time); time += 0.02 }
        #expect(tail.needsMoreAudio(at: time - 0.02))
    }

    /// Un ventilateur n'est pas une voix : il n'ajoute aucune attente.
    @Test func aSteadyFanAddsNoWait() {
        var tail = VoiceTail()
        for index in 0..<100 { tail.note(rms: 0.006 * (index.isMultiple(of: 3) ? 1.15 : 0.95), at: 1 + Double(index) * 0.02) }
        #expect(!tail.needsMoreAudio(at: 2.98))
    }

    @Test func rmsIsSignedSymmetricAndHandlesEmptyBuffers() {
        #expect(VoiceTail.rms(pcm16: Data()) == 0)
        #expect(VoiceTail.rms(pcm16: Data([1])) == 0)
        #expect(abs(VoiceTail.rms(pcm16: pcm([3_000, -3_000])) - 3_000.0 / 32_768) < 0.000_001)
    }

    @Test func invalidOrOutOfOrderObservationsCannotExtendTheTail() {
        var tail = VoiceTail()
        tail.note(rms: 0.1, at: 1)
        tail.note(rms: .infinity, at: 2)
        tail.note(rms: 0.2, at: 0)
        #expect(!tail.needsMoreAudio(at: 2))
        #expect(!tail.needsMoreAudio(at: .nan))
    }
}
