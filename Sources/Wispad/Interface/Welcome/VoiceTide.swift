import SwiftUI
import WispadCore

/// La voix (vermillon, en haut) et le texte (papier, en bas). Leur frontière est le trait de la bulle, à la taille de la
/// fenêtre : la voix la secoue par la gauche.
struct TideShape: Shape {
    var level: CGFloat
    var string: VoiceString
    /// Le papier, sous la frontière, au lieu de la voix.
    private(set) var isPaper = false
    /// Écart le plus grand à la ligne de repos.
    static let swing: CGFloat = 46

    init(level: CGFloat, string: VoiceString) {
        self.level = level
        self.string = string
    }

    var paper: TideShape {
        var copy = self
        copy.isPaper = true
        return copy
    }

    func path(in rect: CGRect) -> Path {
        let far = isPaper ? rect.maxY : rect.minY
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: far))
        path.addLine(to: CGPoint(x: rect.minX, y: height(at: 0, in: rect)))
        // Des courbes par les milieux : aucune facette, même sur une grande vague.
        let step: CGFloat = 6
        var last = CGPoint(x: rect.minX, y: height(at: 0, in: rect)), x: CGFloat = step
        while x < rect.width + step {
            let point = CGPoint(x: rect.minX + x, y: height(at: x, in: rect))
            path.addQuadCurve(to: CGPoint(x: (last.x + point.x) / 2, y: (last.y + point.y) / 2), control: last)
            last = point
            x += step
        }
        path.addLine(to: last)
        path.addLine(to: CGPoint(x: rect.maxX, y: far))
        path.closeSubpath()
        return path
    }

    private func height(at x: CGFloat, in rect: CGRect) -> CGFloat {
        let share = x / max(rect.width, 1)
        let point = string.point(age: Double(share) * 0.95)
        return rect.minY + level + CGFloat(point.offset) * Self.swing * (1 - 0.6 * share)
    }
}

/// D'où vient la voix qui agite la frontière.
enum TideVoice: Equatable {
    case still
    /// Une phrase simulée.
    case demo
    /// Le micro de l'étape Micro.
    case microphone
    /// La dictée en cours.
    case dictation
}

/// Le mouvement de la frontière : l'onde de la voix, et sa hauteur qui change d'étape en étape avec un peu d'élan.
@MainActor
@Observable
final class TideMotion {
    /// Part de la fenêtre où la frontière s'est posée, sans plus rien qui l'agite ; nil : elle bouge.
    private(set) var rest: CGFloat?
    @ObservationIgnored private var string = VoiceString()
    @ObservationIgnored private var share: CGFloat?
    @ObservationIgnored private var speed: CGFloat = 0
    @ObservationIgnored private var last: Date?
    @ObservationIgnored private var seconds = 0.0

    /// La frontière à cet instant, en route vers `target` (part de la fenêtre).
    func shape(at date: Date, target: CGFloat, height: CGFloat, bands: (Double) -> [Float]) -> TideShape {
        let elapsed = min(0.1, max(0, last.map { date.timeIntervalSince($0) } ?? 0))
        last = max(date, last ?? date)
        seconds += elapsed
        let from = share ?? target
        move(from: from, to: target, during: elapsed)
        var bands = bands(seconds)
        // Une frontière qui se déplace clapote.
        let ripple = Float(min(0.42, abs(speed) * 0.3))
        if ripple > 0.02, bands.allSatisfy({ $0 < ripple }) { bands = [ripple, ripple * 0.4, 0, 0, 0] }
        string.advance(by: elapsed, bands: bands)
        let settled = share == target && string.isStill ? target : nil
        // Dit après l'image : une vue n'en change pas une autre pendant qu'elle se dessine.
        if settled != rest { Task { rest = settled } }
        return TideShape(level: (share ?? target) * height, string: string)
    }

    private func move(from: CGFloat, to target: CGFloat, during elapsed: Double) {
        var share = from, left = elapsed
        while left > 0 {
            let step = min(left, 1.0 / 240)
            left -= step
            speed += (150 * (target - share) - 21 * speed) * step
            share += speed * step
        }
        if abs(target - share) < 0.0005, abs(speed) < 0.002 {
            share = target
            speed = 0
        }
        self.share = share
    }
}

/// La frontière en ce moment, et la fenêtre qu'elle traverse.
struct Tide {
    var shape = TideShape(level: 0, string: VoiceString())
    var size = CGSize.zero

    static let space = "accueil"
}

extension EnvironmentValues {
    @Entry var tide = Tide()
}

/// Donne la frontière à tout ce qui la suit, une image à la fois : une seule horloge, jamais un titre en retard sur la
/// vague. Plus rien n'est redessiné quand elle est posée.
struct TideStage<Content: View>: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var controller: OnboardingController
    var size: CGSize
    @ViewBuilder var content: Content
    @State private var motion = TideMotion()

    var body: some View {
        let target = controller.tideShare
        TimelineView(.animation(paused: reduceMotion || controller.isSuspended || !isFed && motion.rest == target)) { timeline in
            content.environment(\.tide, Tide(shape: shape(at: timeline.date, target: target), size: size))
        }
        .coordinateSpace(.named(Tide.space))
    }

    private func shape(at date: Date, target: CGFloat) -> TideShape {
        guard !reduceMotion else { return TideShape(level: target * size.height, string: VoiceString()) }
        return motion.shape(at: date, target: target, height: size.height, bands: bands)
    }

    /// Quelque chose agite la frontière.
    private var isFed: Bool {
        switch controller.tideVoice {
        case .still: return false
        case .demo: return true
        case .microphone: return controller.meterOpened
        case .dictation: return controller.model.coordinator.isListening
        }
    }

    private func bands(_ seconds: Double) -> [Float] {
        guard isFed else { return [] }
        switch controller.tideVoice {
        case .still: return []
        case .demo: return SimulatedVoice.bands(at: seconds)
        case .microphone: return controller.sound.bands
        case .dictation: return controller.model.coordinator.voiceMeter.bands
        }
    }
}

struct VoiceTide: View {
    @Environment(\.tide) private var tide

    var body: some View {
        tide.shape.fill(Palette.voiceField).accessibilityHidden(true)
    }
}

/// Les grands titres sont à cheval sur les deux matières : blancs dans la voix, encre sur le papier, vague comprise.
struct TwoMaterials<Content: View>: View {
    @Environment(\.tide) private var tide
    /// Le titre, dans la voix (vrai) ou sur le papier.
    @ViewBuilder var content: (_ inVoice: Bool) -> Content

    var body: some View {
        content(false)
            .foregroundStyle(Palette.title)
            .mask { material(isPaper: true) }
            .overlay {
                content(true)
                    .foregroundStyle(.white)
                    .mask { material(isPaper: false) }
                    .accessibilityHidden(true)
            }
    }

    private func material(isPaper: Bool) -> some View {
        GeometryReader { space in
            let origin = space.frame(in: .named(Tide.space)).origin
            (isPaper ? tide.shape.paper : tide.shape)
                .frame(width: tide.size.width, height: tide.size.height)
                .offset(x: -origin.x, y: -origin.y)
        }
        // Les accents et les jambages dépassent du cadre du texte.
        .padding(-20)
    }
}

/// Curseur de texte qui clignote : là où la voix s'écrit.
struct TextCaret: View {
    var height: CGFloat
    var color = Palette.voice

    var body: some View {
        CaretBeat { visible in
            RoundedRectangle(cornerRadius: 1.5)
                .fill(color)
                .frame(width: max(2, height * 0.075), height: height)
                .opacity(visible ? 1 : 0)
        }
        .accessibilityHidden(true)
    }
}

/// Le rythme du curseur ; fixe quand il attend (`isBlinking`) ou si les animations sont réduites.
struct CaretBeat<Content: View>: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var isBlinking = true
    @ViewBuilder var content: (_ visible: Bool) -> Content

    var body: some View {
        if reduceMotion || !isBlinking {
            content(true)
        } else {
            TimelineView(.periodic(from: .now, by: 0.53)) { timeline in
                content(Int(timeline.date.timeIntervalSinceReferenceDate / 0.53) % 2 == 0)
            }
        }
    }
}
