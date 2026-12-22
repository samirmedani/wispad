import Foundation
import Testing
@testable import WispadCore

struct SpeechPauseTests {
    private let packet = 0.02

    /// Paquets de 20 ms au même niveau ; rend les changements annoncés.
    private func feed(_ pause: inout SpeechPause, rms: Double, seconds: Double) -> [SpeechPause.Change] {
        (0..<Int((seconds / packet).rounded())).compactMap { _ in pause.note(rms: rms, seconds: packet) }
    }

    @Test func aSilentMicrophoneNeverPauses() {
        var pause = SpeechPause()
        #expect(feed(&pause, rms: 0.0004, seconds: 3).isEmpty)
        #expect(pause.silence == nil)
        #expect(!pause.isPaused)
    }

    @Test func aRealPauseIsAnnouncedOnceThenItsEnd() {
        var pause = SpeechPause()
        #expect(feed(&pause, rms: 0.08, seconds: 1).isEmpty)
        #expect(feed(&pause, rms: 0.0005, seconds: 0.34).isEmpty)
        #expect(feed(&pause, rms: 0.0005, seconds: 1) == [.paused])
        #expect(pause.isPaused)
        #expect(feed(&pause, rms: 0.08, seconds: 0.5) == [.resumed])
        #expect(!pause.isPaused)
        #expect(feed(&pause, rms: 0.0005, seconds: 0.6) == [.paused])
    }

    /// La coupure d'un « t » ou l'espace entre deux mots n'est pas une pause.
    @Test func theGapBetweenTwoWordsIsNotAPause() {
        var pause = SpeechPause()
        for _ in 0..<12 {
            #expect(feed(&pause, rms: 0.08, seconds: 0.3).isEmpty)
            #expect(feed(&pause, rms: 0.0005, seconds: 0.2).isEmpty)
        }
        #expect(!pause.isPaused)
    }

    @Test func theSilenceBeforeTheReleaseIsMeasuredInReceivedSound() {
        var pause = SpeechPause()
        _ = feed(&pause, rms: 0.08, seconds: 1)
        #expect(pause.silence == 0)
        _ = feed(&pause, rms: 0.0005, seconds: 0.8)
        #expect(abs((pause.silence ?? 0) - 0.8) < 0.001)
        #expect(abs((pause.voicedThrough ?? 0) - 1) < 0.001)
        #expect(abs(pause.heardSeconds - 1.8) < 0.001)
    }

    /// Fond de pièce plus fort que le plancher : la pause se voit quand même, et le fond ne passe jamais pour une reprise.
    @Test(arguments: [0.002, 0.004]) func roomNoiseDoesNotHideAPause(noise: Double) {
        var pause = SpeechPause()
        _ = feed(&pause, rms: 0.1, seconds: 1.5)
        #expect(feed(&pause, rms: noise, seconds: 6) == [.paused])
    }

    /// Le point posé par le moteur à chaque pause ne dit pas que la phrase est finie ; son dernier mot, si.
    @Test func aPauseInsideASentenceShowsInItsLastWord() {
        for text in ["On a choisi la", "On a choisi la.", "Il faut ranger la cave et", "Je pense que", "Il manque l'", "C'est…", "We need the"] {
            #expect(SpeechPause.isHesitation(after: text), "\(text)")
        }
        for text in ["On a choisi la peinture.", "Tu pars avec qui ?", "Tu pars avec qui?", "D'accord", "Il y en a", "", "…"] {
            #expect(!SpeechPause.isHesitation(after: text), "\(text)")
        }
    }

    @Test func invalidPacketsChangeNothing() {
        var pause = SpeechPause()
        #expect(pause.note(rms: 0.1, seconds: 0) == nil)
        #expect(pause.note(rms: 0.1, seconds: .nan) == nil)
        #expect(pause.note(rms: .infinity, seconds: 0.02) == nil)
        #expect(pause.silence == nil)
    }
}
