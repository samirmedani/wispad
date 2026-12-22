import SwiftUI
import WispadCore

/// Le trait de la bulle : une ligne entre par la gauche, vibre avec la voix et finit en curseur de texte. C'est le
/// symbole de Wispad, vivant.
///
/// Écoute : vermillon, et l'onde court vers le curseur. Fin de dictée : la ligne se tend et devient blanche de gauche à
/// droite, la voix devient du texte.
struct VoiceThread: View {
    /// Ce que montre le trait, hors de l'onde elle-même.
    enum Tone: Equatable {
        /// Le micro s'ouvre : trait éteint.
        case opening
        case voice
        /// Un service de secours transcrit, ou quelque chose cloche.
        case caution
        /// Aucun son n'arrive.
        case silent
    }

    var string: VoiceString
    var tone: Tone = .voice
    /// Part déjà devenue du texte, de 0 à 1 ; nil pendant l'écoute.
    var written: CGFloat?
    /// 1 : la voix agite la ligne ; 0 : ligne tendue.
    var liveliness: CGFloat = 1
    var reduceMotion = false

    var body: some View {
        Canvas { context, size in
            let path = Self.stroke(in: size, string: string, liveliness: liveliness, reduceMotion: reduceMotion).path
            context.fill(path, with: shading(size))
        }
        .accessibilityHidden(true)
    }

    private func shading(_ size: CGSize) -> GraphicsContext.Shading {
        let color: Color
        switch tone {
        case .opening: color = Palette.voiceOnInk.opacity(0.5)
        case .voice: color = Palette.voiceOnInk
        case .caution: color = Palette.cautionOnInk
        case .silent: color = .white.opacity(0.4)
        }
        // La ligne naît du noir de la bulle, à gauche.
        let birth = min(0.14, 18 / max(size.width, 1))
        var stops: [Gradient.Stop]
        if let written {
            let front = written * 1.16
            stops = [.init(color: .white.opacity(0), location: 0), .init(color: .white, location: birth)]
            stops.append(.init(color: .white, location: max(birth, min(1, front - 0.16))))
            stops.append(.init(color: front >= 1.15 ? .white : color, location: max(birth, min(1, front))))
            stops.append(.init(color: front >= 1.15 ? .white : color, location: 1))
        } else {
            stops = [.init(color: color.opacity(0), location: 0), .init(color: color, location: birth), .init(color: color, location: 1)]
        }
        return .linearGradient(Gradient(stops: stops), startPoint: .zero, endPoint: CGPoint(x: size.width, y: 0))
    }

    /// Vitesse de l'onde, en points par seconde à la hauteur d'origine : elle traverse la bulle en moins d'une demi-seconde.
    private static let speed: CGFloat = 250

    static func stroke(in size: CGSize, string: VoiceString, liveliness: CGFloat = 1, reduceMotion: Bool = false) -> SwellingStroke {
        var stroke = SwellingStroke()
        let unit = size.height / 38
        // Le symbole tient à droite, à sa vraie forme ; la ligne qui l'amène s'étire avec la bulle.
        let scale = 21.5 * unit / WispSpine.bounds.height
        let origin = CGPoint(x: size.width - 15 * unit - WispSpine.bounds.width * scale, y: (size.height - WispSpine.bounds.height * scale) / 2)
        func place(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: origin.x + (x - WispSpine.bounds.minX) * scale, y: origin.y + (y - WispSpine.bounds.minY) * scale)
        }
        let start = WispSpine.points[0]
        let joint = place(start.x, start.y)
        let reach = size.height * 0.5 - 6.5 * unit
        let thin = start.half * scale + 0.25 * unit

        func wave(at x: CGFloat) -> VoiceString.Point {
            // Mouvement réduit : le trait enfle avec la voix, sans onde.
            if reduceMotion { return VoiceString.Point(offset: 0, swell: string.point(age: 0.03).swell) }
            return string.point(age: Double(max(0, x) / (speed * unit)))
        }
        var x: CGFloat = -4 * unit
        let step = 2.2 * unit
        while x < joint.x - step * 0.5 {
            let point = wave(at: x)
            // L'onde sort du bord sans coupure et s'apaise avant le symbole.
            let entry = smooth(x / (14 * unit)), exit = smooth((joint.x - x) / (16 * unit))
            let lift = CGFloat(point.offset) * liveliness * (0.3 + 0.7 * entry) * exit
            stroke.add(CGPoint(x: x, y: joint.y + lift * reach), half: thin + CGFloat(point.swell) * liveliness * 1.55 * unit * (0.4 + 0.6 * exit))
            x += step
        }
        // Le symbole : ses creux respirent avec l'onde qui arrive, le curseur reste droit.
        for spot in WispSpine.points {
            let place = place(spot.x, spot.y)
            let point = wave(at: place.x)
            let wavy = smooth((58 - spot.x) / 30)
            let breath = 1 + CGFloat(point.swell) * liveliness * 0.42 * wavy
            // Ligne tendue : les creux se redressent, il ne reste que la ligne et le curseur.
            let rest = joint.y + (place.y - joint.y) * breath
            stroke.add(CGPoint(x: place.x, y: rest), half: max(thin, spot.half * scale) * (1 + 0.16 * CGFloat(point.swell) * liveliness))
        }
        return stroke
    }

    private static func smooth(_ value: CGFloat) -> CGFloat {
        let t = min(1, max(0, value))
        return t * t * (3 - 2 * t)
    }
}

/// Niveaux de la voix en direct, isolés : seule la ligne de la bulle se redessine à la cadence de l'écran.
@MainActor
@Observable
final class VoiceMeter {
    private(set) var string = VoiceString()
    /// Dernières bandes reçues : l'accueil agite son propre trait avec la même voix.
    private(set) var bands: [Float] = []

    func advance(by elapsed: Double, bands: [Float]) {
        self.bands = bands
        // Silence installé : rien à redessiner.
        if bands.allSatisfy({ $0 <= 0 }), string.isStill { return }
        string.advance(by: elapsed, bands: bands)
    }

    func reset() {
        string = VoiceString()
        bands = []
    }
}
