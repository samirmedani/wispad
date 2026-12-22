import AppKit
import SwiftUI

/// Le symbole de Wispad : une voix fine comme un souffle, qui enfle et se redresse en curseur de texte.
/// Dessiné par `design/marque.py` ; ici, sa ligne médiane et sa demi-épaisseur, pour pouvoir le tracer peu à peu.
enum WispSpine {
    /// x, y et demi-épaisseur, dans un carré de 100 de côté.
    static let points: [(x: CGFloat, y: CGFloat, half: CGFloat)] = [
        (7.2, 50.4, 1.76), (9.5, 51.1, 1.86), (11.5, 52.3, 1.96), (13.3, 54.0, 2.06), (14.7, 56.0, 2.17),
        (16.2, 57.9, 2.29), (17.8, 59.6, 2.40), (19.9, 60.9, 2.52), (22.2, 61.6, 2.64), (24.6, 61.4, 2.76),
        (26.8, 60.6, 2.89), (28.7, 59.0, 3.01), (30.0, 57.0, 3.14), (30.9, 54.8, 3.27), (31.5, 52.4, 3.40),
        (32.0, 50.1, 3.53), (32.5, 47.7, 3.66), (33.1, 45.4, 3.79), (33.9, 43.1, 3.92), (35.2, 41.1, 4.06),
        (37.0, 39.5, 4.19), (39.3, 38.6, 4.32), (41.7, 38.4, 4.45), (44.0, 39.0, 4.58), (46.0, 40.3, 4.70),
        (47.6, 42.1, 4.83), (48.5, 44.3, 4.95), (49.1, 46.7, 5.08), (49.5, 49.1, 5.20), (49.8, 51.5, 5.31),
        (50.2, 53.9, 5.43), (50.5, 56.2, 5.54), (50.9, 58.6, 5.65), (51.5, 61.0, 5.76), (52.4, 63.2, 5.86),
        (53.6, 65.3, 5.96), (55.2, 67.1, 6.05), (57.1, 68.6, 6.14), (59.2, 69.7, 6.23), (61.5, 70.4, 6.31),
        (63.9, 70.7, 6.39), (66.3, 70.5, 6.46), (68.7, 69.9, 6.53), (70.9, 68.8, 6.59), (72.8, 67.4, 6.60),
        (74.5, 65.7, 6.60), (75.8, 63.7, 6.60), (76.7, 61.5, 6.60), (77.3, 59.1, 6.60), (77.5, 56.7, 6.60),
        (77.6, 54.3, 6.60), (77.6, 51.9, 6.60), (77.6, 49.5, 6.60), (77.6, 47.0, 6.60), (77.6, 44.6, 6.60),
        (77.6, 42.2, 6.60), (77.6, 39.8, 6.60), (77.6, 37.4, 6.60), (77.6, 35.0, 6.60), (77.6, 32.6, 6.60),
        (77.6, 30.1, 6.60), (77.6, 27.7, 6.60), (77.6, 25.3, 6.60), (77.6, 22.9, 6.60), (77.6, 20.5, 6.60),
    ]
    /// Cadre du trait épaisseur comprise : le symbole le remplit, sans marge.
    static let bounds = CGRect(x: 5.4, y: 13.9, width: 78.8, height: 63.4)
}

/// Un trait d'épaisseur variable le long d'une ligne : la même encre pour le symbole et pour la voix en direct.
struct SwellingStroke {
    private(set) var spine: [(point: CGPoint, half: CGFloat)] = []

    mutating func add(_ point: CGPoint, half: CGFloat) { spine.append((point, half)) }

    /// Contour fermé, bouts ronds, courbes passant par le milieu des segments : lisse à toute taille.
    var path: Path {
        var path = Path()
        guard spine.count > 1, let first = spine.first, let last = spine.last else {
            if let only = spine.first {
                path.addEllipse(in: CGRect(x: only.point.x - only.half, y: only.point.y - only.half, width: only.half * 2, height: only.half * 2))
            }
            return path
        }
        var left: [CGPoint] = [], right: [CGPoint] = []
        left.reserveCapacity(spine.count)
        right.reserveCapacity(spine.count)
        for index in spine.indices {
            let before = spine[max(0, index - 1)].point, after = spine[min(spine.count - 1, index + 1)].point
            let dx = after.x - before.x, dy = after.y - before.y
            let length = max(hypot(dx, dy), 0.0001)
            let nx = -dy / length * spine[index].half, ny = dx / length * spine[index].half
            let point = spine[index].point
            left.append(CGPoint(x: point.x + nx, y: point.y + ny))
            right.append(CGPoint(x: point.x - nx, y: point.y - ny))
        }
        path.move(to: left[0])
        Self.smooth(&path, through: left)
        Self.cap(&path, around: last.point, half: last.half, from: left[left.count - 1])
        path.addLine(to: right[right.count - 1])
        Self.smooth(&path, through: right.reversed())
        Self.cap(&path, around: first.point, half: first.half, from: right[0])
        path.closeSubpath()
        return path
    }

    private static func smooth(_ path: inout Path, through points: [CGPoint]) {
        guard points.count > 2 else {
            points.dropFirst().forEach { path.addLine(to: $0) }
            return
        }
        for index in 1..<(points.count - 1) {
            let middle = CGPoint(x: (points[index].x + points[index + 1].x) / 2, y: (points[index].y + points[index + 1].y) / 2)
            path.addQuadCurve(to: middle, control: points[index])
        }
        path.addLine(to: points[points.count - 1])
    }

    private static func cap(_ path: inout Path, around center: CGPoint, half: CGFloat, from start: CGPoint) {
        let angle = atan2(start.y - center.y, start.x - center.x)
        path.addArc(center: center, radius: half, startAngle: .radians(angle), endAngle: .radians(angle - .pi), clockwise: true)
    }
}

/// Le symbole. `progress` : part déjà tracée, de la voix au curseur.
struct WispSymbol: Shape {
    var progress: CGFloat = 1

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func path(in rect: CGRect) -> Path {
        let bounds = WispSpine.bounds
        let scale = min(rect.width / bounds.width, rect.height / bounds.height)
        let origin = CGPoint(x: rect.midX - bounds.width * scale / 2, y: rect.midY - bounds.height * scale / 2)
        func place(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: origin.x + (x - bounds.minX) * scale, y: origin.y + (y - bounds.minY) * scale)
        }
        var stroke = SwellingStroke()
        let last = CGFloat(WispSpine.points.count - 1) * min(1, max(0, progress))
        for (index, spot) in WispSpine.points.enumerated() where CGFloat(index) <= last {
            stroke.add(place(spot.x, spot.y), half: spot.half * scale)
        }
        // Bout en cours de tracé, entre deux points.
        let whole = Int(last), part = last - CGFloat(whole)
        if part > 0.01, whole + 1 < WispSpine.points.count {
            let a = WispSpine.points[whole], b = WispSpine.points[whole + 1]
            stroke.add(place(a.x + (b.x - a.x) * part, a.y + (b.y - a.y) * part), half: (a.half + (b.half - a.half) * part) * scale)
        }
        return stroke.path
    }
}

/// Icône de la barre des menus. Au repos, le symbole en gabarit (macOS choisit sa couleur) ; un état se lit à sa forme
/// autant qu'à sa couleur.
@MainActor
enum StatusGlyph: Hashable {
    case idle, listening, working, delivered, attention

    var image: NSImage {
        if let ready = Self.cache[self] { return ready }
        let image = draw()
        Self.cache[self] = image
        return image
    }

    private static var cache: [StatusGlyph: NSImage] = [:]

    private func draw() -> NSImage {
        let size = NSSize(width: 21, height: 18)
        let glyph = self
        let image = NSImage(size: size, flipped: true) { _ in
            let symbol = WispSymbol().path(in: CGRect(x: 1, y: 2.2, width: 17, height: 13.6))
            // En couleur, l'image n'est plus un modèle : le reste du symbole suit lui-même la barre claire ou sombre.
            let color: NSColor = glyph == .listening ? NSColor(Palette.voice) : glyph == .attention ? .labelColor : .black
            color.withAlphaComponent(glyph == .working ? 0.45 : 1).setFill()
            NSBezierPath(cgPath: symbol.cgPath).fill()
            switch glyph {
            case .delivered, .attention:
                let dot = NSRect(x: 0.5, y: 10.5, width: 6, height: 6)
                (glyph == .attention ? NSColor(Palette.caution) : .black).setFill()
                NSBezierPath(ovalIn: dot).fill()
            case .idle, .listening, .working: break
            }
            return true
        }
        image.isTemplate = self != .listening && self != .attention
        // Redessinée à chaque fois avec l'apparence de la barre où elle se trouve (une par écran).
        if !image.isTemplate { image.cacheMode = .never }
        return image
    }
}
