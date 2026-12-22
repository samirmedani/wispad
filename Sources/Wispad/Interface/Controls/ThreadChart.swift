import SwiftUI

/// Une quantité dans le temps, tracée comme la voix de Wispad : un trait qui monte et enfle avec ce qui a été dicté, et
/// finit aujourd'hui par le curseur vermillon.
struct ThreadChart: View {
    struct Point: Equatable, Identifiable {
        var id: Int
        var value: Double
        /// Sous le trait ; vide : pas d'étiquette.
        var tick: String
        /// Au survol : « Lundi 14 : 1 204 mots ».
        var detail: String
    }

    var points: [Point]
    var showsTicks = true
    /// Le dernier point est « maintenant » : le trait s'y termine en curseur.
    var endsNow = true
    var weight: CGFloat = 1
    @Binding var hovered: Int?

    init(points: [Point], showsTicks: Bool = true, endsNow: Bool = true, weight: CGFloat = 1, hovered: Binding<Int?> = .constant(nil)) {
        self.points = points
        self.showsTicks = showsTicks
        self.endsNow = endsNow
        self.weight = weight
        _hovered = hovered
    }

    var body: some View {
        VStack(spacing: 7) {
            GeometryReader { proxy in
                let size = proxy.size
                Canvas { context, size in draw(context, size) }
                    .overlay { marker(size) }
                    .contentShape(Rectangle())
                    .onContinuousHover { phase in
                        switch phase {
                        case .active(let place): hovered = nearest(place.x, width: size.width)
                        case .ended: hovered = nil
                        }
                    }
            }
            if showsTicks {
                GeometryReader { proxy in
                    ForEach(Array(points.enumerated()), id: \.element.id) { index, point in
                        if !point.tick.isEmpty {
                            // Aux deux bouts, l'étiquette reste dans la page.
                            let place = Self.x(index, count: points.count, width: proxy.size.width)
                            let edge: Alignment = place < 30 ? .leading : place > proxy.size.width - 30 ? .trailing : .center
                            Text(point.tick)
                                .font(.system(size: 10, weight: .medium))
                                .monospacedDigit()
                                .foregroundStyle(tickStyle(index))
                                .fixedSize()
                                .frame(width: 60, alignment: edge)
                                .position(x: edge == .leading ? 30 + max(0, place - 4) : edge == .trailing ? min(proxy.size.width, place + 4) - 30 : place, y: 6)
                        }
                    }
                }
                .frame(height: 12)
            }
        }
        .accessibilityElement()
        .accessibilityLabel("Activité")
        .accessibilityValue(points.map(\.detail).joined(separator: ", "))
    }

    private func tickStyle(_ index: Int) -> Color {
        if index == hovered { return .primary }
        return endsNow && index == points.count - 1 ? Palette.voice : Palette.faint
    }

    @ViewBuilder private func marker(_ size: CGSize) -> some View {
        if let hovered, points.indices.contains(hovered) {
            let place = Self.place(hovered, points: points, in: size)
            Circle()
                .fill(Palette.voice)
                .frame(width: 8, height: 8)
                .overlay(Circle().strokeBorder(Palette.paper, lineWidth: 1.5))
                .position(place)
                .allowsHitTesting(false)
        }
    }

    private func nearest(_ x: CGFloat, width: CGFloat) -> Int? {
        guard points.count > 1 else { return points.isEmpty ? nil : 0 }
        let inner = width - Self.margin * 2
        let position = (x - Self.margin) / max(inner, 1) * CGFloat(points.count - 1)
        return min(points.count - 1, max(0, Int(position.rounded())))
    }

    // MARK: Tracé

    private nonisolated static let margin: CGFloat = 8

    private nonisolated static func x(_ index: Int, count: Int, width: CGFloat) -> CGFloat {
        guard count > 1 else { return width / 2 }
        return margin + (width - margin * 2) * CGFloat(index) / CGFloat(count - 1)
    }

    private nonisolated static func place(_ index: Int, points: [Point], in size: CGSize) -> CGPoint {
        let top = points.map(\.value).max() ?? 0
        let level = top > 0 ? CGFloat(points[index].value / top) : 0
        return CGPoint(x: x(index, count: points.count, width: size.width), y: size.height - 5 - level * (size.height - 14))
    }

    private func draw(_ context: GraphicsContext, _ size: CGSize) {
        guard points.count > 1 else { return }
        let stroke = Self.stroke(points: points, in: size, weight: weight)
        guard endsNow else {
            context.fill(stroke.path, with: .color(.primary.opacity(0.78)))
            return
        }
        // Le passé en encre ; la dernière journée, vivante, en vermillon.
        let last = Self.x(points.count - 1, count: points.count, width: size.width)
        let before = Self.x(points.count - 2, count: points.count, width: size.width)
        let gradient = Gradient(stops: [
            .init(color: .primary.opacity(0.16), location: 0),
            .init(color: .primary.opacity(0.62), location: max(0.01, before / size.width - 0.02)),
            .init(color: Palette.voice, location: min(1, (before + (last - before) * 0.55) / size.width)),
            .init(color: Palette.voice, location: 1),
        ])
        context.fill(stroke.path, with: .linearGradient(gradient, startPoint: .zero, endPoint: CGPoint(x: size.width, y: 0)))
        let end = Self.place(points.count - 1, points: points, in: size)
        let height: CGFloat = 15 * max(1, weight)
        let caret = CGRect(x: end.x - 1.6 * weight, y: min(size.height - height, max(0, end.y - height / 2)), width: 3.2 * weight, height: height)
        context.fill(Path(roundedRect: caret, cornerRadius: caret.width / 2), with: .color(Palette.voice))
    }

    nonisolated static func stroke(points: [Point], in size: CGSize, weight: CGFloat) -> SwellingStroke {
        var stroke = SwellingStroke()
        let places = points.indices.map { place($0, points: points, in: size) }
        guard places.count > 1 else { return stroke }
        let slopes = Self.slopes(places)
        let bottom = size.height - 5, reach = max(1, size.height - 14)
        for index in 0..<(places.count - 1) {
            let a = places[index], b = places[index + 1]
            let width = b.x - a.x
            let steps = max(4, Int(width / 2.5))
            for step in 0..<steps {
                let t = CGFloat(step) / CGFloat(steps), t2 = t * t, t3 = t2 * t
                let y = (2 * t3 - 3 * t2 + 1) * a.y + (t3 - 2 * t2 + t) * width * slopes[index]
                    + (3 * t2 - 2 * t3) * b.y + (t3 - t2) * width * slopes[index + 1]
                stroke.add(CGPoint(x: a.x + width * t, y: y), half: (0.75 + max(0, min(1, (bottom - y) / reach)) * 1.35) * weight)
            }
        }
        if let last = places.last { stroke.add(last, half: (0.75 + max(0, min(1, (bottom - last.y) / reach)) * 1.35) * weight) }
        return stroke
    }

    /// Pentes d'une courbe qui passe par chaque point sans jamais dépasser ses voisins (Fritsch et Carlson) : un jour
    /// vide reste à zéro, un sommet reste un sommet.
    private nonisolated static func slopes(_ points: [CGPoint]) -> [CGFloat] {
        let secants = (0..<(points.count - 1)).map { (points[$0 + 1].y - points[$0].y) / max(0.0001, points[$0 + 1].x - points[$0].x) }
        var slopes = points.indices.map { index -> CGFloat in
            guard index > 0 else { return secants[0] }
            guard index < points.count - 1 else { return secants[index - 1] }
            let before = secants[index - 1], after = secants[index]
            return before * after <= 0 ? 0 : (before + after) / 2
        }
        for index in secants.indices {
            guard secants[index] != 0 else {
                slopes[index] = 0
                slopes[index + 1] = 0
                continue
            }
            let a = slopes[index] / secants[index], b = slopes[index + 1] / secants[index]
            let size = hypot(a, b)
            guard size > 3 else { continue }
            slopes[index] = 3 * a / size * secants[index]
            slopes[index + 1] = 3 * b / size * secants[index]
        }
        return slopes
    }
}
