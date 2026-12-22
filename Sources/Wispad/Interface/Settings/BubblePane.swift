import AppKit
import SwiftUI
import WispadCore

struct BubblePane: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let placement = model.settings.overlayPlacement
        SettingsPage(pane: .bubble, subtitle: String(localized: "Ce que tu vois pendant que tu parles.")) {
            VStack(alignment: .leading, spacing: 12) {
                BubbleStage()
                Text("Fais-la glisser là où tu la veux. Un double clic la remet à sa place.")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
            SettingGroup {
                SettingToggle(String(localized: "Afficher la bulle"),
                              String(localized: "Sans elle, l'icône de la barre des menus montre que Wispad écoute. Les messages s'affichent toujours."),
                              isOn: model.setting(\.showsBubble))
                SettingSlider(title: String(localized: "Taille"), isLive: true,
                              value: Binding(get: { model.settings.bubbleSize }, set: { model.settings.bubbleSize = $0 }),
                              range: AppSettings.bubbleSizeRange, step: 0.1,
                              text: { $0.formatted(.percent.precision(.fractionLength(0))) }, finished: { model.saveSettings() })
                SettingRow(String(localized: "Place")) {
                    Picker("Place", selection: Binding(get: { BubbleSpot(placement.anchor(for: .dictation)) },
                                                       set: { spot in if spot != .custom { model.placeBubble(.bubble, at: spot.anchor) } })) {
                        ForEach(BubbleSpot.choices(for: placement.anchor(for: .dictation)), id: \.self) { Text($0.title).tag($0) }
                    }
                }
            }
            SettingGroup(String(localized: "Messages"), note: String(localized: "Mot appris, texte à coller soi-même, micro qui ne répond pas.")) {
                SettingToggle(String(localized: "Au même endroit que la bulle"), isOn: model.setting(\.overlayPlacement.messagesFollowSpectrum))
                if !placement.messagesFollowSpectrum {
                    SettingToggle(String(localized: "Ne jamais couvrir le champ où j'écris"), isOn: model.setting(\.overlayPlacement.avoidsInput))
                }
            }
        }
        .animation(Motion.quick, value: placement.messagesFollowSpectrum)
    }
}

extension AppModel {
    /// Pose la bulle, ou les messages, à cet endroit de l'écran ; nil : la place d'origine.
    func placeBubble(_ item: BubbleStage.Item, at anchor: OverlayAnchor?) {
        for role in item.roles { settings.overlayPlacement.setAnchor(anchor, for: role) }
        saveSettings()
    }
}

/// Places toutes prêtes, pour qui préfère un menu à la souris.
enum BubbleSpot: CaseIterable, Hashable {
    case bottom, top, bottomLeft, bottomRight, custom

    init(_ anchor: OverlayAnchor?) {
        self = Self.allCases.first { $0 != .custom && $0.anchor == anchor } ?? .custom
    }

    /// « Ma place » n'est proposée que si la bulle a été posée ailleurs.
    static func choices(for anchor: OverlayAnchor?) -> [BubbleSpot] {
        allCases.filter { $0 != .custom || BubbleSpot(anchor) == .custom }
    }

    var anchor: OverlayAnchor? {
        switch self {
        case .bottom, .custom: return nil
        case .top: return OverlayAnchor(x: 0.5, y: 1)
        case .bottomLeft: return OverlayAnchor(x: 0, y: 0)
        case .bottomRight: return OverlayAnchor(x: 1, y: 0)
        }
    }

    var title: String {
        switch self {
        case .bottom: return String(localized: "En bas, au centre")
        case .top: return String(localized: "En haut, au centre")
        case .bottomLeft: return String(localized: "En bas à gauche")
        case .bottomRight: return String(localized: "En bas à droite")
        case .custom: return String(localized: "Où je l'ai posée")
        }
    }
}

/// Maquette de l'écran : la bulle s'y pose à la souris, une grille l'aimante légèrement.
struct BubbleStage: View {
    enum Item: Hashable {
        case bubble, messages

        /// Alertes et messages brefs se posent ensemble.
        var roles: [OverlayRole] { self == .bubble ? [.dictation] : [.info, .alerts] }
        var label: String { self == .bubble ? String(localized: "Bulle") : String(localized: "Messages") }
    }

    @Environment(AppModel.self) private var model
    @State private var dragging: (item: Item, anchor: OverlayAnchor)?
    @State private var grab = CGSize.zero
    @State private var isHovered = false
    private static let space = "bubble-stage"

    var body: some View {
        GeometryReader { proxy in
            let sketch = ScreenSketch(size: proxy.size, screen: Self.screen)
            ZStack(alignment: .topLeading) {
                StageBackdrop(sketch: sketch, showsGrid: dragging != nil)
                ForEach(items, id: \.self) { item in
                    let frame = sketch.frame(for: anchor(of: item), token: tokenSize(item, sketch: sketch))
                    token(item, sketch: sketch)
                        .frame(width: frame.width, height: frame.height)
                        .position(x: frame.midX, y: frame.midY)
                        .gesture(drag(item, frame: frame, sketch: sketch))
                        .simultaneousGesture(TapGesture(count: 2).onEnded { place(item, nil) })
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(item.label)
                        .accessibilityValue(BubbleSpot(model.settings.overlayPlacement.anchor(for: item.roles[0])).title)
                        .accessibilityAdjustableAction { direction in
                            let current = anchor(of: item) ?? OverlayAnchor(x: 0.5, y: 0)
                            place(item, OverlayAnchor(x: current.x, y: current.y + (direction == .increment ? 0.125 : -0.125)))
                        }
                }
            }
            .animation(dragging == nil ? Motion.settle : nil, value: model.settings.overlayPlacement)
            .animation(Motion.quick, value: model.settings.bubbleSize)
        }
        .coordinateSpace(.named(Self.space))
        .aspectRatio(Self.screen.width / max(1, Self.screen.height), contentMode: .fit)
        .onHover { isHovered = $0 }
    }

    private static var screen: CGSize { NSScreen.main?.frame.size ?? CGSize(width: 1512, height: 982) }

    private var items: [Item] { model.settings.overlayPlacement.messagesFollowSpectrum ? [.bubble] : [.bubble, .messages] }

    private func anchor(of item: Item) -> OverlayAnchor? {
        if let dragging, dragging.item == item { return dragging.anchor }
        let placement = model.settings.overlayPlacement
        if let own = placement.anchor(for: item.roles[0]) { return own }
        // Messages jamais posés : au-dessus de la bulle, là où ils se voient et s'attrapent.
        guard item == .messages else { return nil }
        let bubble = placement.anchor(for: .dictation) ?? OverlayAnchor(x: 0.5, y: 0)
        return OverlayAnchor(x: bubble.x, y: bubble.y > 0.5 ? bubble.y - 0.14 : bubble.y + 0.14)
    }

    /// Un peu plus grande que nature : lisible et facile à saisir.
    private func tokenSize(_ item: Item, sketch: ScreenSketch) -> CGSize {
        guard item == .bubble else { return CGSize(width: 92, height: 24) }
        let metrics = metrics(sketch)
        return CGSize(width: metrics.width, height: metrics.height)
    }

    private func metrics(_ sketch: ScreenSketch) -> BubbleMetrics {
        BubbleMetrics(size: model.settings.bubbleSize * max(0.66, sketch.scale * 1.5))
    }

    @ViewBuilder private func token(_ item: Item, sketch: ScreenSketch) -> some View {
        let isLifted = dragging?.item == item
        Group {
            if item == .bubble {
                DemoThread(isPlaying: isHovered || isLifted)
                    .modifier(BubbleSurface(cornerRadius: metrics(sketch).height / 2))
                    .opacity(model.settings.showsBubble ? 1 : 0.35)
            } else {
                Text(item.label)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .modifier(BubbleSurface(cornerRadius: 12))
            }
        }
        .scaleEffect(isLifted ? 1.06 : 1)
        .animation(Motion.quick, value: isLifted)
        .contentShape(Rectangle().inset(by: -8))
        .pointerStyleGrab(isLifted)
    }

    private func drag(_ item: Item, frame: CGRect, sketch: ScreenSketch) -> some Gesture {
        DragGesture(minimumDistance: 2, coordinateSpace: .named(Self.space))
            .onChanged { value in
                if dragging?.item != item {
                    grab = CGSize(width: value.startLocation.x - frame.midX, height: value.startLocation.y - frame.maxY)
                }
                let point = CGPoint(x: value.location.x - grab.width, y: value.location.y - grab.height)
                let next = sketch.anchor(bottomCenter: point, token: frame.size)
                // Un cran discret du trackpad quand la bulle se cale au centre ou contre un bord.
                if let current = dragging?.anchor, !ScreenSketch.isSettled(current), ScreenSketch.isSettled(next) {
                    NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
                }
                dragging = (item, next)
            }
            .onEnded { _ in
                if let dragging { place(item, dragging.anchor) }
                dragging = nil
            }
    }

    /// Posée au centre, tout en bas : c'est sa place d'origine, juste au-dessus du Dock.
    private func place(_ item: Item, _ anchor: OverlayAnchor?) {
        model.placeBubble(item, at: anchor == OverlayAnchor(x: 0.5, y: 0) && item == .bubble ? nil : anchor)
    }
}

/// Géométrie de la maquette : de la place choisie au cadre dessiné, et l'inverse.
struct ScreenSketch: Equatable {
    var size: CGSize
    var screen: CGSize
    static let columns = 12, rows = 8

    var scale: CGFloat { size.width / max(1, screen.width) }
    var menuBar: CGFloat { max(7, (24 * scale).rounded()) }
    var dock: CGFloat { max(16, (64 * scale).rounded()) }
    var usable: CGRect {
        CGRect(x: 8, y: menuBar + 8, width: max(1, size.width - 16), height: max(1, size.height - menuBar - dock - 20))
    }

    func frame(for anchor: OverlayAnchor?, token: CGSize) -> CGRect {
        let anchor = anchor ?? OverlayAnchor(x: 0.5, y: 0)
        let area = usable
        let midX = area.minX + token.width / 2 + max(0, area.width - token.width) * anchor.x
        let maxY = area.maxY - max(0, area.height - token.height) * anchor.y
        return CGRect(x: midX - token.width / 2, y: maxY - token.height, width: token.width, height: token.height)
    }

    /// Place d'une bulle dont le bas-centre est en ce point, aimantée par la grille.
    func anchor(bottomCenter: CGPoint, token: CGSize) -> OverlayAnchor {
        let area = usable
        let x = (bottomCenter.x - area.minX - token.width / 2) / max(1, area.width - token.width)
        let y = (area.maxY - bottomCenter.y) / max(1, area.height - token.height)
        return OverlayAnchor(x: Double(Self.snapped(x, steps: Self.columns)), y: Double(Self.snapped(y, steps: Self.rows)))
    }

    static func snapped(_ value: CGFloat, steps: Int) -> CGFloat {
        let value = min(1, max(0, value))
        let nearest = (value * CGFloat(steps)).rounded() / CGFloat(steps)
        return abs(nearest - value) < 0.02 ? nearest : value
    }

    /// Calée sur un bord ou au centre.
    static func isSettled(_ anchor: OverlayAnchor) -> Bool {
        [0, 0.5, 1].contains(anchor.x) && [0, 0.5, 1].contains(anchor.y)
    }
}

/// Un écran de papier : la barre des menus, une page où quelqu'un écrit, le Dock.
private struct StageBackdrop: View {
    var sketch: ScreenSketch
    var showsGrid: Bool

    private static let lines: [CGFloat] = [0.72, 0.9, 0.84, 0.94, 0.58]

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        ZStack(alignment: .topLeading) {
            shape.fill(Color.primary.opacity(0.045))
            Rectangle().fill(Color.primary.opacity(0.05)).frame(height: sketch.menuBar)
            page
            Capsule().fill(Color.primary.opacity(0.08))
                .frame(width: sketch.size.width * 0.34, height: sketch.dock - 8)
                .position(x: sketch.size.width / 2, y: sketch.size.height - sketch.dock / 2 - 1)
            if showsGrid { grid.transition(.opacity) }
        }
        .clipShape(shape)
        .overlay(shape.strokeBorder(Palette.hairline))
        .animation(Motion.fade, value: showsGrid)
        .accessibilityHidden(true)
    }

    private var page: some View {
        let width = sketch.size.width * 0.5, height = sketch.size.height * 0.62
        return VStack(alignment: .leading, spacing: height * 0.075) {
            RoundedRectangle(cornerRadius: 2).fill(Color.primary.opacity(0.3)).frame(width: width * 0.34, height: 7)
                .padding(.bottom, height * 0.03)
            ForEach(Self.lines.indices, id: \.self) { index in
                HStack(spacing: 4) {
                    RoundedRectangle(cornerRadius: 2).fill(Color.primary.opacity(0.12))
                        .frame(width: (width - 44) * Self.lines[index], height: 5)
                    if index == Self.lines.count - 1 { Rectangle().fill(Palette.voice).frame(width: 2, height: 13) }
                }
                .frame(height: 13)
            }
        }
        .padding(22)
        .frame(width: width, height: height, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Palette.sheet).shadow(color: .black.opacity(0.07), radius: 10, y: 4))
        .position(x: sketch.size.width / 2, y: sketch.menuBar + sketch.size.height * 0.06 + height / 2)
    }

    private var grid: some View {
        Canvas { context, _ in
            let area = sketch.usable
            for column in 0...ScreenSketch.columns {
                for row in 0...ScreenSketch.rows {
                    let x = area.minX + area.width * CGFloat(column) / CGFloat(ScreenSketch.columns)
                    let y = area.minY + area.height * CGFloat(row) / CGFloat(ScreenSketch.rows)
                    let isAxis = column * 2 == ScreenSketch.columns
                    context.fill(Path(ellipseIn: CGRect(x: x - 1, y: y - 1, width: 2, height: 2)),
                                 with: .color(.primary.opacity(isAxis ? 0.4 : 0.18)))
                }
            }
        }
    }
}

private extension View {
    /// Main ouverte au survol, refermée pendant le déplacement (macOS 15 et suivants).
    @ViewBuilder func pointerStyleGrab(_ isHolding: Bool) -> some View {
        if #available(macOS 15, *) { pointerStyle(isHolding ? .grabActive : .grabIdle) } else { self }
    }
}
