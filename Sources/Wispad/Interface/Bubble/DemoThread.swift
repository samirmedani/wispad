import SwiftUI
import WispadCore

/// Le trait animé par une phrase simulée : ni micro, ni réseau. Au repos, il garde l'onde d'une phrase en cours.
struct DemoThread: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var voice = DemoVoice()
    var isPlaying = true

    var body: some View {
        let moves = isPlaying && !reduceMotion
        TimelineView(.animation(minimumInterval: 1.0 / 60, paused: !moves)) { timeline in
            VoiceThread(string: voice.string(at: timeline.date, moves: moves))
        }
    }
}

@MainActor
private final class DemoVoice {
    private var string = VoiceString()
    private var seconds = 0.0
    private var last: Date?

    init() {
        for _ in 0..<54 { speak(for: 1.0 / 60) }
    }

    func string(at date: Date, moves: Bool) -> VoiceString {
        defer { last = moves ? date : nil }
        if moves, let last { speak(for: min(0.1, max(0, date.timeIntervalSince(last)))) }
        return string
    }

    private func speak(for elapsed: Double) {
        seconds += elapsed
        string.advance(by: elapsed, bands: SimulatedVoice.bands(at: seconds))
    }
}
