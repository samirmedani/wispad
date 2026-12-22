import SwiftUI

/// L'audio d'une dictée, dessiné comme la voix de la bulle : une seule ligne, plate dans les silences. Ce qui est déjà
/// lu est vermillon ; cliquer ou glisser déplace la lecture.
struct AudioThread: View {
    var envelope: AudioEnvelope
    /// Part déjà lue, de 0 à 1.
    var played: Double
    var duration: TimeInterval
    var onSeek: (TimeInterval) -> Void
    var onDrag: (Bool) -> Void = { _ in }
    @State private var dragging = false
    @State private var pointer: CGFloat?

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            Canvas { context, size in
                let path = Self.stroke(envelope, in: size).path
                context.fill(path, with: .color(.primary.opacity(0.24)))
                guard played > 0 else { return }
                context.clip(to: Path(CGRect(x: 0, y: 0, width: size.width * played, height: size.height)))
                context.fill(path, with: .color(Palette.voice))
            }
            .overlay(alignment: .leading) {
                // Le curseur : le bout droit du symbole de Wispad.
                Capsule()
                    .fill(Palette.voice)
                    .frame(width: 3, height: size.height * 0.72)
                    .offset(x: min(size.width - 3, max(0, size.width * played - 1.5)))
                    .opacity(played > 0 || dragging ? 1 : 0)
            }
            .overlay(alignment: .leading) {
                if let pointer, !dragging {
                    Capsule().fill(.primary.opacity(0.3)).frame(width: 1.5, height: size.height * 0.72).offset(x: pointer)
                }
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { value in
                    if !dragging {
                        dragging = true
                        onDrag(true)
                    }
                    onSeek(time(at: value.location.x, width: size.width))
                }
                .onEnded { value in
                    onSeek(time(at: value.location.x, width: size.width))
                    dragging = false
                    onDrag(false)
                })
            .onContinuousHover { phase in
                if case .active(let point) = phase { pointer = point.x } else { pointer = nil }
            }
        }
        .accessibilityElement()
        .accessibilityLabel("Position dans l'audio")
        .accessibilityValue("\(ClockText.short(duration * played)) sur \(ClockText.short(duration))")
        .accessibilityAdjustableAction { direction in
            let step = max(1, duration / 20)
            onSeek(min(duration, max(0, duration * played + (direction == .increment ? step : -step))))
        }
    }

    private func time(at x: CGFloat, width: CGFloat) -> TimeInterval {
        duration * Double(min(1, max(0, x / max(width, 1))))
    }

    static func stroke(_ envelope: AudioEnvelope, in size: CGSize) -> SwellingStroke {
        var stroke = SwellingStroke()
        let middle = size.height / 2
        let step: CGFloat = 2
        let wave: CGFloat = 11
        var x: CGFloat = 1.5
        while x <= size.width - 1.5 {
            let position = Double(x / max(size.width, 1))
            let level = CGFloat(envelope.level(at: position))
            // Les bouts se posent à plat, comme le trait de la marque.
            let edge = min(1, min(x, size.width - x) / 14)
            let lift = sin(x / wave * 2 * .pi) * level * edge * (middle - 4)
            stroke.add(CGPoint(x: x, y: middle + lift), half: 0.85 + level * edge * 1.15)
            x += step
        }
        return stroke
    }
}

/// Durées affichées à côté d'un audio : « 0:07 », « 1:02:10 ».
enum ClockText {
    static func short(_ value: TimeInterval) -> String {
        guard value.isFinite else { return "0:00" }
        let seconds = Int(max(0, value).rounded(.down))
        if seconds >= 3_600 { return String(format: "%d:%02d:%02d", seconds / 3_600, seconds / 60 % 60, seconds % 60) }
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }
}
