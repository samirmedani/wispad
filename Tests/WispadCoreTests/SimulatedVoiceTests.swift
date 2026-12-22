import XCTest
@testable import WispadCore

final class SimulatedVoiceTests: XCTestCase {
    private let bandCount = SpectrumAnalyzer.bandCount
    private let frame = 1.0 / 120

    /// Une phrase complète, image par image à 120 Hz.
    private func sentence(from origin: Double = 0) -> [[Float]] {
        (0..<Int(SimulatedVoice.period / frame)).map { SimulatedVoice.bands(at: origin + Double($0) * frame) }
    }

    func testBandsAreBounded() {
        for bands in sentence() {
            XCTAssertEqual(bands.count, bandCount)
            for level in bands {
                XCTAssertGreaterThanOrEqual(level, 0)
                XCTAssertLessThanOrEqual(level, 1)
            }
        }
    }

    func testDeterministicAndRepeatsEachSentence() {
        let period = SimulatedVoice.period
        XCTAssertGreaterThan(period, 3)
        XCTAssertLessThan(period, 10)
        for time in stride(from: 0.0, to: period, by: 0.137) {
            XCTAssertEqual(SimulatedVoice.bands(at: time), SimulatedVoice.bands(at: time))
            let later = SimulatedVoice.bands(at: time + 1_000 * period)
            for (value, expected) in zip(later, SimulatedVoice.bands(at: time)) {
                XCTAssertEqual(value, expected, accuracy: 1e-4)
            }
        }
    }

    func testNoBandStaysStill() {
        let frames = sentence()
        for band in 0..<bandCount {
            let values = frames.map { $0[band] }
            XCTAssertGreaterThan(values.max()! - values.min()!, 0.4, "Bande \(band) presque figée")
        }
    }

    func testEnergyIsStrongestInTheLowsLikeAVoice() {
        let frames = sentence()
        let means = (0..<bandCount).map { band in frames.reduce(0) { $0 + Double($1[band]) } / Double(frames.count) }
        for band in 1..<bandCount { XCTAssertLessThan(means[band], means[band - 1], "Énergie décroissante vers les aigus") }
        XCTAssertLessThan(means[bandCount - 1], means[0] * 0.6)
    }

    func testSyllablesAndPausesLikeSpeech() {
        let lows = sentence().map { $0[0] }
        // Attaques : les graves franchissent 0,4 en montant, une fois par syllabe ou presque.
        let onsets = zip(lows, lows.dropFirst()).filter { pair in pair.0 < 0.4 && pair.1 >= 0.4 }.count
        XCTAssertGreaterThanOrEqual(onsets, 8)
        // Silences : respirations et fin de phrase, sans que la voix se taise la plupart du temps.
        let silent = sentence().filter { $0.max()! < 0.05 }.count
        let share = Double(silent) / Double(lows.count)
        XCTAssertGreaterThan(share, 0.05)
        XCTAssertLessThan(share, 0.4)
        XCTAssertGreaterThan(lows.max()!, 0.8)
    }

    func testMovesSmoothlyFromFrameToFrame() {
        let frames = sentence(from: 0.5) + [SimulatedVoice.bands(at: 0.5 + SimulatedVoice.period)]
        for (previous, next) in zip(frames, frames.dropFirst()) {
            for (before, after) in zip(previous, next) {
                XCTAssertLessThan(abs(after - before), 0.3, "Saut d'une image à l'autre")
            }
        }
    }
}
