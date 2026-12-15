import SwiftUI
import AppKit
import WispadCore
import os

// MARK: - Bulle de dictée

/// Ce que montre la bulle. Reste figé sur le dernier état pendant la disparition.
enum OverlayMode: Equatable {
    case listening
    case handsFree
    case finishing
    case failure(String)
    /// Information brève hors dictée : seule sa ✕, au survol, est cliquable.
    case notice(String)
    /// Mot déjà ajouté : Oui le garde, Non le retire. Mêmes clics que la bulle en mains libres.
    case learning(String)
    /// Nouvelle version de Wispad : Voir ouvre les notes de version, Ne plus me rappeler ferme le rappel.
    case update(String)

    /// La dictée passe avant un message d'information.
    static func resolve(phase: DictationPhase, notice: String?, confirmsLearning: Bool = false, offersUpdate: Bool = false) -> OverlayMode? {
        if let mode = OverlayMode(phase) { return mode }
        guard let notice else { return nil }
        if offersUpdate { return .update(notice) }
        return confirmsLearning ? .learning(notice) : .notice(notice)
    }

    init?(_ phase: DictationPhase) {
        switch phase {
        case .idle: return nil
        case .starting, .listening(.pushToTalk): self = .listening
        case .listening(.toggle): self = .handsFree
        case .finishing: self = .finishing
        case .failure(let message): self = .failure(message)
        }
    }

    /// Seuls les états à boutons captent la souris, et seulement sur la pilule.
    var isInteractive: Bool {
        switch self {
        case .handsFree, .failure, .notice, .learning, .update: return true
        case .listening, .finishing: return false
        }
    }

    var isLearning: Bool {
        if case .learning = self { return true }
        return false
    }

    /// Message à décompte : ✕ au survol, décompte en pause sous le pointeur. Jamais la bulle d'enregistrement.
    var isMessage: Bool {
        switch self {
        case .failure, .notice, .learning, .update: return true
        case .listening, .handsFree, .finishing: return false
        }
    }

    /// Place à l'écran : celle de la dictée, des alertes de collage ou des messages brefs.
    var role: OverlayRole {
        switch self {
        case .listening, .handsFree, .finishing: return .dictation
        case .failure: return .alerts
        case .notice, .learning, .update: return .info
        }
    }
}

@MainActor
@Observable
final class OverlayState {
    var presented = false
    var mode: OverlayMode = .listening
    var isHovered = false
    /// Mouvement réduit imposé (démo `--reduce-motion`), en plus du réglage système.
    var forcesReduceMotion = false
    /// Cadre réel de la pilule dans le panneau (origine en haut à gauche), remonté par SwiftUI.
    @ObservationIgnored var pillFrame: CGRect = .zero {
        didSet { if pillFrame != oldValue { onPillFrameChange?() } }
    }
    @ObservationIgnored var onPillFrameChange: (() -> Void)?
}

/// Bulle de dictée selon son style. Noir profond : 30 pt, comme toujours. Verre : 40 pt ; à 30 pt, la lentille et les
/// reflets du verre d'Apple ne se voyaient presque pas (mesuré le 21 octobre 2026 sur des captures composées), ils
/// grandissent avec la forme. Le spectre grandit avec la pilule, en dessin net (pas un scaleEffect).
@MainActor
struct PillMetrics {
    let height: CGFloat
    let spectrumPadding: CGFloat
    /// Taille des symboles ✕ et ■ des boutons des mains libres.
    let symbolSize: CGFloat

    static let black = PillMetrics(height: 30, spectrumPadding: 14, symbolSize: 10)
    static let glass = PillMetrics(height: 40, spectrumPadding: 18, symbolSize: 12)

    /// `size` : taille choisie dans Réglages › Bulle (1 = taille d'origine du style). Hauteur arrondie au point.
    static func of(_ style: BubbleStyle, size: Double = 1) -> PillMetrics {
        let base = style == .glass ? glass : black
        guard size != 1 else { return base }
        let factor = CGFloat(size)
        return PillMetrics(height: (base.height * factor).rounded(), spectrumPadding: base.spectrumPadding * factor,
                           symbolSize: base.symbolSize * factor)
    }

    var spectrumScale: CGFloat { height / Self.black.height }
    var cornerRadius: CGFloat { height / 2 }
    /// Pilule à spectre (maintien, mains libres, finalisation) : barres et marges.
    var spectrumWidth: CGFloat { SpectrumBars.width(count: DictationCoordinator.barCount) * spectrumScale + 2 * spectrumPadding }
    /// Distance du centre de la pilule au centre d'un bouton sorti.
    var orbReach: CGFloat { spectrumWidth / 2 + OverlayLayout.orbGap + height / 2 }
    var handsFreeWidth: CGFloat { spectrumWidth + 2 * (OverlayLayout.orbGap + height) }
}

/// Géométrie de la bulle : panneau de taille fixe, pilule ancrée en bas au centre.
@MainActor
enum OverlayLayout {
    /// Assez grand pour l'état d'erreur, l'ombre et le rebond d'apparition : le panneau ne bouge plus.
    static let panelSize = CGSize(width: 560, height: 198)
    /// Bulle de dictée du style par défaut (Noir profond) ; selon le style, `PillMetrics.of(_:)`.
    static let pillHeight = PillMetrics.black.height
    /// Format commun : rectangle compact et badge discret. Les textes longs peuvent revenir à la ligne.
    static let messageHeight: CGFloat = 34
    static let messageBadge: CGFloat = 20
    static let messageCornerRadius: CGFloat = 10
    static let messageMaxWidth: CGFloat = 320
    static let messageMaxHeight: CGFloat = 62
    static let cardMaxHeight: CGFloat = 128
    /// Espace transparent sous la pilule : toute l'ombre portée y tient (flou de 12 pt décalé de 4 pt). À 10 pt, le
    /// bord du panneau la coupait net.
    static let bottomMargin: CGFloat = 32
    static let space = "wispad-overlay"
    static let spectrumPadding = PillMetrics.black.spectrumPadding
    static let spectrumPillWidth = PillMetrics.black.spectrumWidth
    /// Au-delà de l'espacement du conteneur de verre : ✕ et ■ ne fusionnent plus avec la pilule.
    static let orbGap: CGFloat = 8
    static let orbReach = PillMetrics.black.orbReach
    static let handsFreeWidth = PillMetrics.black.handsFreeWidth

    /// Bas de la pilule en coordonnées écran : juste au-dessus du Dock affiché, sinon près du bord
    /// (Dock masqué, sur le côté, ou caché par une app en plein écran).
    static func pillBottom(screen: NSRect, visible: NSRect, dockShown: Bool) -> CGFloat {
        OverlayGeometry.defaultBottom(screen: screen, visible: visible, dockShown: dockShown)
    }

    static func panelFrame(screen: NSRect, visible: NSRect, dockShown: Bool) -> NSRect {
        NSRect(
            x: (visible.midX - panelSize.width / 2).rounded(),
            y: pillBottom(screen: screen, visible: visible, dockShown: dockShown) - bottomMargin,
            width: panelSize.width,
            height: panelSize.height
        )
    }

    /// Panneau dont la bulle a son bas-centre en ce point.
    static func panelFrame(bottomCenter: CGPoint) -> NSRect {
        NSRect(x: (bottomCenter.x - panelSize.width / 2).rounded(), y: (bottomCenter.y - bottomMargin).rounded(),
               width: panelSize.width, height: panelSize.height)
    }

    /// Bas-centre de la bulle dans ce panneau.
    static func bottomCenter(of panel: NSRect) -> CGPoint {
        CGPoint(x: panel.midX, y: panel.minY + bottomMargin)
    }

    /// Taille maximale de ce que montre la bulle dans ce mode, pour la garder à l'écran et hors du champ.
    static func contentSize(for mode: OverlayMode, hasReadyText: Bool, style: BubbleStyle = .black, size: Double = 1) -> CGSize {
        let pill = PillMetrics.of(style, size: size)
        switch mode {
        case .listening, .finishing: return CGSize(width: pill.spectrumWidth, height: pill.height)
        case .handsFree: return CGSize(width: pill.handsFreeWidth, height: pill.height)
        case .failure where hasReadyText: return CGSize(width: messageMaxWidth, height: cardMaxHeight)
        case .failure, .notice, .learning, .update: return CGSize(width: messageMaxWidth, height: messageMaxHeight)
        }
    }

    /// Le Dock est-il affiché sur cet écran ? Dans un espace plein écran il est caché, mais visibleFrame
    /// lui garde sa place : seule la présence de sa fenêtre à l'écran le dit.
    /// `windows` vient de CGWindowListCopyWindowInfo, origine en haut à gauche de l'écran principal.
    static func dockShown(on screen: NSRect, primaryHeight: CGFloat, windows: [[String: Any]], dockPIDs: Set<pid_t>) -> Bool {
        let level = Int(CGWindowLevelForKey(.dockWindow))
        return windows.contains { window in
            guard let pid = window[kCGWindowOwnerPID as String] as? pid_t, dockPIDs.contains(pid),
                  window[kCGWindowLayer as String] as? Int == level,
                  let bounds = window[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: bounds as CFDictionary) else { return false }
            let flipped = NSRect(x: rect.minX, y: primaryHeight - rect.maxY, width: rect.width, height: rect.height)
            return flipped.intersects(screen)
        }
    }

    /// Le point écran (origine en bas à gauche) tombe-t-il sur la pilule, dont le cadre est exprimé
    /// dans le panneau avec l'origine en haut à gauche, comme SwiftUI le donne ?
    static func pill(_ pill: CGRect, in panel: NSRect, contains point: NSPoint, slack: CGFloat = 2) -> Bool {
        guard !pill.isEmpty else { return false }
        let local = CGPoint(x: point.x - panel.minX, y: panel.maxY - point.y)
        return pill.insetBy(dx: -slack, dy: -slack).contains(local)
    }

    /// Le pointeur a-t-il bougé depuis l'apparition du message ? Resté immobile, il était là avant lui : le message
    /// paru dessous n'est pas survolé et son décompte court (carte posée sur la zone de saisie, 22 novembre 2026).
    static func pointerMoved(from resting: CGPoint, to point: CGPoint, tolerance: CGFloat = 3) -> Bool {
        abs(point.x - resting.x) > tolerance || abs(point.y - resting.y) > tolerance
    }
}

enum OverlayStyle {
    static let red = Color(red: 1, green: 0.23, blue: 0.21)
    /// Spectre d'une dictée servie par un relais (OpenAI quand xAI ou DeepSeek ne répondent pas).
    static let relay = Color(red: 0.06, green: 0.72, blue: 0.56)
    static let green = Color(red: 0.3, green: 0.85, blue: 0.45)
    /// Nouvelle version disponible.
    static let update = Color(red: 0.38, green: 0.66, blue: 1)
    /// Verre fumé noir : verre « clear » teinté, qui reste noir sur fond clair comme sur fond sombre.
    /// La teinte fait partie du verre : elle suit ses fusions et ses morphoses.
    static let glassTint = Color.black.opacity(0.85)
    /// Repli avant macOS 26 : matériau sombre presque opaque.
    static let background = Color.black.opacity(0.86)
    /// Reflet discret sur le haut du bord, éteint à mi-hauteur pour ne pas souligner les jonctions.
    static let rim = LinearGradient(
        stops: [
            .init(color: .white.opacity(0.32), location: 0),
            .init(color: .white.opacity(0), location: 0.45),
            .init(color: .white.opacity(0), location: 0.8),
            .init(color: .white.opacity(0.08), location: 1),
        ],
        startPoint: .top,
        endPoint: .bottom
    )

    /// Vive : la bulle doit être là dès que la dictée démarre, pas 350 ms plus tard.
    static let appear = Animation.spring(response: 0.18, dampingFraction: 0.86)
    static let disappear = Animation.spring(response: 0.32, dampingFraction: 0.92)
    static let morph = Animation.spring(response: 0.4, dampingFraction: 0.8)
    static let fade = Animation.easeInOut(duration: 0.2)

    /// Ombre portée sous la bulle : douce et large, elle la détache du fond comme les éléments flottants de macOS.
    /// Dessinée hors de la forme seulement, pour ne pas assombrir le verre. Le panneau lui laisse toute sa place
    /// (`OverlayLayout.bottomMargin`) : coupée par son bord, elle faisait un rectangle sombre sous la bulle.
    static let shadowOpacity = 0.26
    static let shadowRadius: CGFloat = 12
    static let shadowOffset: CGFloat = 4
}

/// Ombre portée d'une forme, sans la zone de la forme elle-même : sous un verre transparent, une ombre pleine
/// l'assombrirait de l'intérieur.
struct ShapeShadow<S: Shape>: View {
    var shape: S
    var opacity: Double = OverlayStyle.shadowOpacity

    var body: some View {
        shape.fill(Color.black.opacity(opacity))
            .blur(radius: OverlayStyle.shadowRadius)
            .offset(y: OverlayStyle.shadowOffset)
            .mask {
                ZStack {
                    Rectangle().padding(-80)
                    shape.blendMode(.destinationOut)
                }
                .compositingGroup()
            }
            .allowsHitTesting(false)
    }
}

/// Verre transparent de Wispad : aucun flou, ce qu'il y a derrière reste net. Un voile (blanc en apparence claire,
/// noir en sombre), un reflet sur le haut, des bords intérieurs plus denses comme l'épaisseur d'une lentille, un
/// liseré lumineux et une ombre douce hors de la forme suffisent à le lire comme du verre.
struct GlassLens<S: Shape>: View {
    var shape: S
    var veil: Double
    var dark: Bool
    /// Ombre portée ; éteinte pour un bouton caché sous la pilule.
    var shadow = true

    var body: some View {
        let tone = dark ? Color.black : Color.white
        ZStack {
            ShapeShadow(shape: shape, opacity: shadow ? OverlayStyle.shadowOpacity : 0)
            shape.fill(tone.opacity(veil))
            // Reflet : le haut du verre capte la lumière, puis s'éteint avant le milieu.
            shape.fill(LinearGradient(stops: [
                .init(color: .white.opacity(dark ? 0.14 : 0.3), location: 0),
                .init(color: .white.opacity(0), location: 0.5),
            ], startPoint: .top, endPoint: .bottom))
            // Épaisseur : un dégradé sombre le long du bord intérieur, plus marqué en bas.
            shape.stroke(LinearGradient(colors: [.black.opacity(dark ? 0.18 : 0.08), .black.opacity(dark ? 0.4 : 0.2)],
                                        startPoint: .top, endPoint: .bottom), lineWidth: 6)
                .blur(radius: 3)
                .clipShape(shape)
            // Liseré : lumière en haut à gauche, rappel plus discret en bas à droite.
            shape.stroke(LinearGradient(stops: [
                .init(color: .white.opacity(0.85), location: 0),
                .init(color: .white.opacity(0.18), location: 0.45),
                .init(color: .white.opacity(0.08), location: 0.7),
                .init(color: .white.opacity(0.4), location: 1),
            ], startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 2)
                .clipShape(shape)
        }
        .allowsHitTesting(false)
    }
}

/// Textes de la bulle : des messages brefs, jamais terminés par un point, quelle que soit leur source (erreur de
/// macOS comprise). Les points de suspension restent.
enum OverlayText {
    static func display(_ message: String) -> String {
        guard message.hasSuffix("."), !message.hasSuffix("...") else { return message }
        return String(message.dropLast())
    }
}

/// Canevas fixe du panneau ; la pilule y naît, change de forme et disparaît sans que la fenêtre bouge.
struct OverlayBar: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion

    var body: some View {
        let state = model.overlay.state
        let reduceMotion = systemReduceMotion || state.forcesReduceMotion
        ZStack(alignment: .bottom) {
            Color.clear
            if state.presented {
                OverlayCluster(mode: state.mode)
                    .background {
                        GeometryReader { proxy in
                            Color.clear.preference(key: OverlayPillFrameKey.self, value: proxy.frame(in: .named(OverlayLayout.space)))
                        }
                    }
                    .transition(reduceMotion ? .opacity : .overlayBirth)
            }
        }
        // Au niveau du canevas : la position de la pilule s'anime avec sa largeur, elle reste centrée.
        .animation(reduceMotion ? OverlayStyle.fade : OverlayStyle.morph, value: state.mode)
        .padding(.bottom, OverlayLayout.bottomMargin)
        .frame(width: OverlayLayout.panelSize.width, height: OverlayLayout.panelSize.height)
        .coordinateSpace(.named(OverlayLayout.space))
        .onPreferenceChange(OverlayPillFrameKey.self) { frame in
            state.pillFrame = frame
        }
        .environment(\.overlayReduceMotion, reduceMotion)
    }
}

private struct OverlayPillFrameKey: PreferenceKey {
    static let defaultValue = CGRect.zero
    static func reduce(value: inout CGRect, nextValue: () -> CGRect) {
        let next = nextValue()
        if !next.isEmpty { value = next }
    }
}

/// Apparition : la pilule naît d'un point de 12 pt en bas, s'étire avec un ressort et sort du flou.
/// Animable : la taille réelle est lue à chaque image, le point est le même quelle que soit la largeur.
struct OverlayBirth: ViewModifier, Animatable {
    nonisolated var progress: CGFloat

    nonisolated var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func body(content: Content) -> some View {
        let progress = progress
        content.visualEffect { effect, proxy in
            let dot: CGFloat = 12
            let width = max(proxy.size.width, dot)
            let height = max(proxy.size.height, dot)
            let scale = CGSize(
                width: dot / width + (1 - dot / width) * progress,
                height: dot / height + (1 - dot / height) * progress
            )
            return effect
                .scaleEffect(scale, anchor: .bottom)
                .blur(radius: max(0, 1 - progress) * 6)
                .opacity(Double(min(1, max(0, progress))))
        }
    }
}

extension AnyTransition {
    static var overlayBirth: AnyTransition {
        .modifier(active: OverlayBirth(progress: 0), identity: OverlayBirth(progress: 1))
    }
}

extension EnvironmentValues {
    /// Faux pour les rendus hors écran : ImageRenderer ne dessine pas le Liquid Glass.
    @Entry var overlayGlass = true
    /// Mouvement réduit de la bulle, posé par OverlayBar (réglage système ou démo).
    @Entry var overlayReduceMotion = false
}

/// Pilule et boutons en verre fumé. Les boutons ✕ et ■ vivent sous la pilule : en mains libres ils en
/// sortent en glissant et le verre les garde soudés à elle ; ensuite ils s'y fondent de nouveau.
struct OverlayCluster: View {
    @Environment(AppModel.self) private var model
    @Environment(\.overlayReduceMotion) private var reduceMotion
    @Environment(\.overlayGlass) private var glassEnabled
    @Namespace private var glass
    var mode: OverlayMode

    /// ✕ et ■ existent-ils dans la vue ? Toujours quand ils glissent hors de la pilule ; en mouvement
    /// réduit, seulement en mains libres : dans un GlassEffectContainer, l'opacité n'efface pas le verre
    /// d'un bouton caché, que le conteneur dessine lui-même.
    static func showsOrbs(_ mode: OverlayMode, reduceMotion: Bool) -> Bool {
        mode == .handsFree || !reduceMotion
    }

    var body: some View {
        let style = model.settings.bubbleStyle
        ZStack {
            if mode.isMessage {
                // Les messages ont leur propre surface système, quel que soit le style du spectre.
                MessageBubble(mode: mode)
                    .transition(Self.swap)
            } else {
                // Verre fumé noir, ou verre transparent clair ou sombre comme l'app.
                dictation
                    .modifier(BubbleScheme(style: style))
                    .transition(Self.swap)
            }
        }
        .environment(\.bubbleStyle, style)
        .environment(\.bubbleGlass, model.settings.bubbleGlass)
        .environment(\.bubbleSize, model.settings.bubbleSize)
    }

    /// De la bulle de dictée à un message, et retour : fondu avec un léger rebond depuis le bas.
    private static var swap: AnyTransition {
        .opacity.combined(with: .scale(scale: 0.94, anchor: .bottom))
    }

    @ViewBuilder private var dictation: some View {
        let lens = model.settings.bubbleStyle == .glass && model.settings.bubbleGlass.isLens
        if lens {
            // Verre transparent : chaque forme porte sa propre ombre, rien ne se dessine sous la pilule.
            cluster(glassy: false)
        } else if #available(macOS 26, *), glassEnabled {
            GlassEffectContainer(spacing: OverlayLayout.orbGap - 2) { cluster(glassy: true) }
        } else {
            cluster(glassy: false).shadow(color: .black.opacity(0.3), radius: 6, y: 2)
        }
    }

    private func cluster(glassy: Bool) -> some View {
        let coordinator = model.coordinator
        let pill = PillMetrics.of(model.settings.bubbleStyle, size: model.settings.bubbleSize)
        let handsFree = mode == .handsFree
        let reach = handsFree ? pill.orbReach : 0
        // Sous la pilule, le verre se confond avec elle ; sans verre, le bouton caché doit s'effacer.
        let hiddenOpacity: Double = glassy ? 1 : 0
        let orbScale: CGFloat = handsFree ? 1 : 0.5
        return ZStack {
            // Mouvement réduit : les boutons paraissent en fondu à leur place, sans glisser.
            if Self.showsOrbs(mode, reduceMotion: reduceMotion) {
                OverlayOrbButton(symbol: "xmark", tint: model.settings.bubbleStyle == .glass ? Color.primary.opacity(0.8) : .white.opacity(0.78),
                                 help: String(localized: "Annuler (Échap)"), glassID: "cancel", namespace: glass, revealed: handsFree) {
                    coordinator.cancel()
                }
                .scaleEffect(orbScale)
                .offset(x: -reach)
                .opacity(handsFree ? 1 : hiddenOpacity)
                .transition(.opacity)
                OverlayOrbButton(symbol: "stop.fill", tint: OverlayStyle.red, help: String(localized: "Terminer"), glassID: "stop", namespace: glass, revealed: handsFree) {
                    model.hotkeys?.sessionEnded()
                    let send = NSEvent.modifierFlags.contains(.shift)
                    coordinator.enqueue { coordinator.endCapture(sendAfterPaste: send) }
                }
                .scaleEffect(orbScale)
                .offset(x: reach)
                .opacity(handsFree ? 1 : hiddenOpacity)
                .transition(.opacity)
            }
            OverlayPill(mode: mode)
                .overlayGlass(RoundedRectangle(cornerRadius: pill.cornerRadius, style: .continuous), id: "pill", in: glass)
        }
        // La mise en page suit les boutons sortis : centrage et zone cliquable couvrent ✕ et ■.
        .frame(width: handsFree ? pill.handsFreeWidth : nil)
    }
}

/// Contenu de la bulle de dictée : spectre ou vague de finalisation, en fondu enchaîné. Les messages ont leur bulle.
struct OverlayPill: View {
    @Environment(\.bubbleStyle) private var style
    @Environment(\.bubbleSize) private var size
    var mode: OverlayMode

    var body: some View {
        let pill = PillMetrics.of(style, size: size)
        ZStack {
            switch mode {
            case .listening, .handsFree:
                LiveSpectrum()
                    .padding(.horizontal, pill.spectrumPadding)
                    .transition(.opacity.combined(with: .scale(scale: 0.85)))
            case .finishing:
                ProcessingBars()
                    .padding(.horizontal, pill.spectrumPadding)
                    .transition(.opacity.combined(with: .scale(scale: 0.85)))
            case .failure, .notice, .learning, .update:
                EmptyView()
            }
        }
        .frame(minHeight: pill.height)
    }
}

extension View {
    /// Liquid Glass noir sur macOS 26+, matériau sombre avant.
    func overlayGlass<S: InsettableShape>(_ shape: S, id: String, in namespace: Namespace.ID, interactive: Bool = false, rim: Bool = true) -> some View {
        modifier(OverlayGlass(shape: shape, id: id, namespace: namespace, interactive: interactive, rim: rim))
    }
}

private struct OverlayGlass<S: InsettableShape>: ViewModifier {
    @Environment(\.overlayGlass) private var glassEnabled
    @Environment(\.overlayReduceMotion) private var reduceMotion
    @Environment(\.bubbleStyle) private var style
    @Environment(\.bubbleGlass) private var glassSettings
    @Environment(\.colorScheme) private var scheme
    var shape: S
    var id: String
    var namespace: Namespace.ID
    var interactive: Bool
    var rim: Bool

    func body(content: Content) -> some View {
        // Verre transparent : ses propres reflets, sans le liseré du verre fumé.
        let clear = style == .glass
        // Le contenu reste dans la forme pendant qu'elle s'étire : il se dévoile au lieu de déborder.
        let clipped = content
            .clipShape(shape)
            .overlay(
                shape.strokeBorder(OverlayStyle.rim, lineWidth: 0.7)
                    .opacity(rim && !clear ? 1 : 0)
                    .animation(.easeOut(duration: 0.12), value: rim)
            )
        if clear, glassSettings.isLens {
            clipped.background {
                GlassLens(shape: shape, veil: glassSettings.lensVeil, dark: scheme == .dark, shadow: rim)
            }
        } else if #available(macOS 26, *), glassEnabled {
            clipped
                .glassEffect((clear ? glassSettings.glass(for: scheme) : Glass.clear.tint(OverlayStyle.glassTint)).interactive(interactive), in: shape)
                .glassEffectID(id, in: namespace)
                .glassEffectTransition(reduceMotion ? .materialize : .matchedGeometry)
                // Ombre portée du verre transparent seulement : le verre fumé noir garde son allure.
                .background { if clear { ShapeShadow(shape: shape, opacity: rim ? OverlayStyle.shadowOpacity : 0) } }
        } else if clear {
            clipped
                .background(shape.fill(glassSettings.tint(for: scheme) ?? .clear))
                .background(shape.fill(Material.regularMaterial))
        } else {
            clipped
                .background(shape.fill(OverlayStyle.background))
                .background(shape.fill(.ultraThinMaterial))
        }
    }
}

/// Lit le spectre lui-même : seul ce petit morceau se redessine à la cadence du spectre.
struct LiveSpectrum: View {
    @Environment(AppModel.self) private var model
    @Environment(\.bubbleStyle) private var style
    @Environment(\.bubbleSize) private var size

    var body: some View {
        let coordinator = model.coordinator
        let tint = coordinator.relay == nil ? OverlayStyle.red : OverlayStyle.relay
        SpectrumBars(levels: coordinator.spectrumMeter.levels, color: tint.opacity(coordinator.isListening ? 1 : 0.45),
                     scale: PillMetrics.of(style, size: size).spectrumScale)
            .lensHalo()
    }
}

extension View {
    /// Sous le verre transparent, le fond reste net : un halo fin (blanc en apparence claire, noir en sombre) garde le
    /// spectre et les symboles lisibles sur un fond de leur couleur.
    func lensHalo() -> some View {
        modifier(LensHalo())
    }
}

private struct LensHalo: ViewModifier {
    @Environment(\.bubbleStyle) private var style
    @Environment(\.bubbleGlass) private var glassSettings
    @Environment(\.colorScheme) private var scheme

    @ViewBuilder func body(content: Content) -> some View {
        if style == .glass, glassSettings.isLens {
            content.shadow(color: scheme == .dark ? .black.opacity(0.6) : .white.opacity(0.75), radius: 1.2)
        } else {
            content
        }
    }
}

/// Dessin de spectre sans allocation de tableau `[Float]` ni multiples `Path` par image.
private struct SpectrumCanvas: View {
    var count: Int
    var color: Color
    var scale: CGFloat
    var levelAt: (Int) -> Float

    var body: some View {
        let barWidth = SpectrumBars.barWidth * scale
        let minimumHeight = SpectrumBars.minimumHeight * scale
        let spacing = SpectrumBars.spacing * scale
        let corner = CGSize(width: barWidth / 2, height: barWidth / 2)
        Canvas { context, size in
            var path = Path()
            var x: CGFloat = 0
            for index in 0..<count {
                let height = minimumHeight + CGFloat(min(1, max(0, levelAt(index)))) * (size.height - minimumHeight)
                let bar = CGRect(x: x, y: (size.height - height) / 2, width: barWidth, height: height)
                path.addRoundedRect(in: bar, cornerSize: corner)
                x += barWidth + spacing
            }
            context.fill(path, with: .color(self.color))
        }
        .frame(width: SpectrumBars.width(count: count) * scale, height: SpectrumBars.height * scale)
    }
}

/// Spectre symétrique : graves au centre, aigus sur les bords.
struct SpectrumBars: View {
    var levels: [Float]
    var color: Color
    /// Agrandissement net (pas un `scaleEffect`, qui flouterait le dessin) : 1 dans la bulle.
    var scale: CGFloat = 1

    static let barWidth: CGFloat = 3
    static let spacing: CGFloat = 2.5
    static let height: CGFloat = 16
    static let minimumHeight: CGFloat = 3

    var body: some View {
        let levels = levels
        SpectrumCanvas(count: levels.count, color: color, scale: scale) { levels[$0] }
    }

    static func width(count: Int) -> CGFloat {
        CGFloat(count) * barWidth + CGFloat(max(0, count - 1)) * spacing
    }
}

/// Vague grise discrète pendant la transcription et la correction.
struct ProcessingBars: View {
    @Environment(\.overlayReduceMotion) private var reduceMotion
    @Environment(\.bubbleStyle) private var style
    @Environment(\.bubbleSize) private var size
    @Environment(AppModel.self) private var model

    var body: some View {
        let idle = style == .glass ? Color.primary.opacity(0.5) : Color.white.opacity(0.55)
        let color = model.coordinator.relay == nil ? idle : OverlayStyle.relay.opacity(0.8)
        let scale = PillMetrics.of(style, size: size).spectrumScale
        TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { timeline in
            let time = timeline.date.timeIntervalSinceReferenceDate
            SpectrumCanvas(count: DictationCoordinator.barCount, color: color, scale: scale) { index in
                Self.level(at: time, index: index, reduceMotion: reduceMotion)
            }
            .lensHalo()
        }
    }

    static func level(at time: Double, index: Int, reduceMotion: Bool) -> Float {
        if reduceMotion {
            let wave: Double = sin(time * 2)
            return Float(0.22 + 0.08 * wave)
        }
        let phase: Double = time * 5.5 - Double(index) * 0.6
        let wave: Double = (1 + sin(phase)) / 2
        return Float(0.16 + 0.26 * wave)
    }

    /// Hauteurs de la vague à cet instant. Conservé pour compatibilité ; le rendu passe par `level(at:index:reduceMotion:)` sans allouer.
    static func levels(at time: Double, reduceMotion: Bool) -> [Float] {
        (0..<DictationCoordinator.barCount).map { level(at: time, index: $0, reduceMotion: reduceMotion) }
    }
}

/// Bouton rond en verre, soudé à la pilule en mains libres. Caché, il reste sous la pilule, inerte.
struct OverlayOrbButton: View {
    @Environment(\.bubbleStyle) private var style
    @Environment(\.bubbleSize) private var size
    var symbol: String
    var tint: Color
    var help: String
    var glassID: String
    var namespace: Namespace.ID
    var revealed: Bool
    var action: () -> Void

    var body: some View {
        let pill = PillMetrics.of(style, size: size)
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: pill.symbolSize, weight: .bold))
                .foregroundStyle(tint)
                .lensHalo()
                .opacity(revealed ? 1 : 0)
                // L'icône s'efface avant que le bouton ne repasse sur le spectre, et revient une fois sorti.
                .animation(revealed ? .easeIn(duration: 0.18).delay(0.08) : .easeOut(duration: 0.1), value: revealed)
                .frame(width: pill.height, height: pill.height)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .overlayGlass(Circle(), id: glassID, in: namespace, interactive: revealed, rim: revealed)
        .allowsHitTesting(revealed)
        .accessibilityHidden(!revealed)
        .help(help)
        .accessibilityLabel(help)
    }
}

// MARK: - Messages

/// Genre d'un message : son icône et sa couleur.
enum MessageKind {
    case success, info, relay, error, update, ready, learning

    var symbol: String {
        switch self {
        case .success: return "checkmark"
        case .info: return "info"
        case .relay: return "arrow.triangle.branch"
        case .error: return "exclamationmark"
        case .update: return "arrow.down"
        case .ready: return "doc"
        case .learning: return "sparkles"
        }
    }

    var tint: Color {
        switch self {
        case .success: return OverlayStyle.green
        case .info: return Color(nsColor: .systemGray)
        case .relay: return OverlayStyle.relay
        case .error: return OverlayStyle.red
        case .update: return OverlayStyle.update
        case .ready: return .secondary
        case .learning: return Color(red: 0.72, green: 0.49, blue: 1)
        }
    }
}

/// Bouton d'un message : un titre, une action, le premier plan pour l'action à ne pas manquer.
struct MessageAction {
    var title: String
    var prominent = false
    var help: String?
    var perform: () -> Void
}

extension EnvironmentValues {
    /// Style de la bulle et verre du style Verre, posés par OverlayCluster depuis Réglages › Bulle.
    @Entry var bubbleStyle = BubbleStyle.black
    @Entry var bubbleGlass = BubbleGlass()
    /// Taille de la bulle de dictée (Réglages › Bulle), 1 à la taille d'origine du style.
    @Entry var bubbleSize = 1.0
}

/// Messages : un bandeau bref ou une carte pour récupérer le texte.
struct MessageBubble: View {
    @Environment(AppModel.self) private var model
    var mode: OverlayMode

    var body: some View {
        let style = model.settings.bubbleStyle
        MessageWidth(maxWidth: OverlayLayout.messageMaxWidth) {
            content
        }
        .modifier(BubbleScheme(style: style))
    }

    @ViewBuilder private var content: some View {
        let coordinator = model.coordinator
        switch mode {
        case .failure(let message):
            failure(message)
                .id(message)
                .transition(.opacity)
        case .notice(let message):
            MessageLine(kind: coordinator.noticeIsRelay ? .relay : coordinator.noticeIsInfo ? .info : .success,
                        message: message, countdown: coordinator.noticeTimer.countdown, onDismiss: coordinator.closeMessage)
                .id(message)
                .transition(.opacity)
        case .learning(let message):
            learning(fallback: message)
                .id(message)
                .transition(.opacity)
        case .update(let message):
            MessageLine(kind: .update, message: message, countdown: coordinator.noticeTimer.countdown,
                        onDismiss: coordinator.closeMessage, actions: [
                            MessageAction(title: String(localized: "Voir")) { coordinator.openUpdateOffer() },
                            MessageAction(title: String(localized: "Ne plus me rappeler")) { coordinator.declineUpdateOffer() },
                        ])
                .id(message)
                .transition(.opacity)
        case .listening, .handsFree, .finishing:
            EmptyView()
        }
    }

    /// Texte prêt à copier en carte ; « Copié » après Copier ; erreur sur une ligne, avec Historique si la dictée y est.
    @ViewBuilder private func failure(_ message: String) -> some View {
        let coordinator = model.coordinator
        let countdown = coordinator.failureTimer.countdown
        if coordinator.failureCopied {
            MessageLine(kind: .success, message: message, countdown: countdown, onDismiss: coordinator.closeMessage)
        } else if coordinator.failureText != nil {
            MessageCard(kind: .ready, title: String(localized: "Texte prêt à copier"),
                        message: coordinator.failureDetail ?? message, countdown: countdown,
                        onDismiss: coordinator.closeMessage, actions: [
                            MessageAction(title: String(localized: "Coller")) { coordinator.pasteReadyText() },
                            MessageAction(title: String(localized: "Copier"), prominent: true) { coordinator.copyReadyText() },
                        ])
        } else if !coordinator.failureOffersHistory {
            MessageLine(kind: .error, message: message, countdown: countdown, onDismiss: coordinator.closeMessage)
        } else {
            MessageLine(kind: .error, message: message, countdown: countdown, onDismiss: coordinator.closeMessage, actions: [
                MessageAction(title: String(localized: "Historique")) {
                    coordinator.dismissFailure()
                    model.open(.home)
                },
            ])
        }
    }

    /// Ajouts au dictionnaire : une ligne discrète, comme « Collé », avec Voir et Retirer. Un mot appris n'a pas besoin
    /// d'une carte.
    private func learning(fallback: String) -> some View {
        let coordinator = model.coordinator
        let terms = coordinator.learningOfferedTerms
        return MessageLine(
            kind: .learning, message: terms.isEmpty ? fallback : DictationCoordinator.learnedLine(terms),
            countdown: coordinator.noticeTimer.countdown, onDismiss: coordinator.closeMessage, actions: [
                MessageAction(title: String(localized: "Voir")) {
                    model.setDisplayChoice(\.dictionaryOriginFilter, .learned)
                    model.setDisplayChoice(\.dictionaryPeriod, .all)
                    coordinator.acceptLearning()
                    model.open(.dictionary)
                },
                MessageAction(title: String(localized: "Retirer"),
                              help: terms.count > 1 ? String(localized: "Retirer ces ajouts et ne plus les apprendre automatiquement")
                                  : String(localized: "Retirer ce mot et ne plus l'apprendre automatiquement")) {
                    coordinator.declineLearning()
                },
            ]
        )
    }
}

/// Le noir profond et le verre fumé sont toujours sombres ; le verre transparent suit l'apparence du panneau, donc
/// celle de l'app.
struct BubbleScheme: ViewModifier {
    var style: BubbleStyle

    @ViewBuilder func body(content: Content) -> some View {
        if style == .black {
            content.environment(\.colorScheme, .dark)
        } else {
            content
        }
    }
}

/// Propose au plus `maxWidth` à son contenu et prend sa taille : un message long passe à la ligne avant le bord du
/// panneau, un message court garde sa largeur (la zone cliquable de la bulle reste celle du message).
private struct MessageWidth: Layout {
    var maxWidth: CGFloat

    private func proposal(for proposal: ProposedViewSize, in width: CGFloat? = nil) -> ProposedViewSize {
        let offered = width ?? proposal.width ?? maxWidth
        return ProposedViewSize(width: min(offered, maxWidth), height: proposal.height)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        subviews.first?.sizeThatFits(self.proposal(for: proposal)) ?? .zero
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: CGPoint(x: bounds.midX, y: bounds.midY), anchor: .center,
                              proposal: self.proposal(for: proposal, in: bounds.width))
    }
}

/// Le matériau système compose la carte après sa mise en page. Pas de liseré ni de reflet dessiné par Wispad.
private struct MessageSurface<S: Shape>: ViewModifier {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.overlayGlass) private var glassEnabled
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    var shape: S

    @ViewBuilder func body(content: Content) -> some View {
        if #available(macOS 26, *), glassEnabled, !reduceTransparency {
            content.glassEffect(.regular, in: shape)
        } else {
            // Ancien macOS, transparence réduite ou capture hors écran : surface mate et lisible.
            content.background {
                shape.fill(Color(white: scheme == .dark ? 0.15 : 0.94))
                    .shadow(color: .black.opacity(0.18), radius: 6, y: 3)
            }
        }
    }
}

/// Icône discrète avec un anneau fin qui se vide pendant le décompte, figé au survol.
struct CountdownBadge: View {
    var kind: MessageKind
    var size: CGFloat
    var countdown: MessageCountdown?
    var closing = false

    var body: some View {
        ZStack {
            Image(systemName: closing ? "xmark" : kind.symbol)
                .font(.system(size: size * (closing ? 0.43 : 0.59), weight: .medium))
                .foregroundStyle(closing ? Color.primary : kind.tint)
            // Seul l'anneau se redessine à chaque image ; figé quand le décompte est en pause.
            if let countdown, !closing {
                TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: countdown.isPaused)) { timeline in
                    Circle().inset(by: 1)
                        .trim(from: 0, to: CGFloat(countdown.fraction(at: timeline.date)))
                        .stroke(kind.tint.opacity(0.38), style: StrokeStyle(lineWidth: 1, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                }
            }
        }
        .frame(width: size, height: size)
        .animation(OverlayStyle.fade, value: closing)
    }
}

/// Une ligne : pastille à décompte, texte de 13 points (deux lignes au plus), boutons. Au survol, la pastille devient
/// la ✕ et le décompte s'arrête ; rien ne bouge.
struct MessageLine: View {
    @Environment(AppModel.self) private var model
    var kind: MessageKind
    var message: String
    var countdown: MessageCountdown?
    var onDismiss: (() -> Void)?
    var actions: [MessageAction] = []

    var body: some View {
        let closable = model.overlay.state.isHovered && onDismiss != nil
        HStack(spacing: 8) {
            Button { onDismiss?() } label: {
                CountdownBadge(kind: kind, size: OverlayLayout.messageBadge, countdown: countdown, closing: closable)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .allowsHitTesting(closable)
            .help(closable ? String(localized: "Fermer le message") : "")
            .accessibilityLabel("Fermer le message")
            // VoiceOver peut fermer le message sans déplacer le pointeur.
            .accessibilityHidden(onDismiss == nil)
            Text(OverlayText.display(message))
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.primary)
                .lineLimit(actions.isEmpty ? 2 : 3)
                .fixedSize(horizontal: false, vertical: true)
            ForEach(actions.indices, id: \.self) { index in
                MessageButton(action: actions[index])
            }
        }
        .padding(.leading, 8)
        .padding(.trailing, actions.isEmpty ? 12 : 8)
        .padding(.vertical, 6)
        .frame(minHeight: OverlayLayout.messageHeight)
        .modifier(MessageSurface(shape: RoundedRectangle(cornerRadius: OverlayLayout.messageCornerRadius, style: .continuous)))
    }
}

/// Une carte : titre et raison, boutons sur leur ligne, ✕ en haut à droite au survol.
struct MessageCard: View {
    var kind: MessageKind
    var title: String
    var message: String
    var countdown: MessageCountdown?
    var onDismiss: () -> Void
    var actions: [MessageAction]

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .top, spacing: 8) {
                CountdownBadge(kind: kind, size: OverlayLayout.messageBadge, countdown: countdown)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.primary)
                    Text(OverlayText.display(message))
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.top, 1)
                .frame(maxWidth: .infinity, alignment: .leading)
                MessageCloseButton(onDismiss: onDismiss)
            }
            HStack(spacing: 8) {
                Spacer(minLength: 0)
                ForEach(actions.indices, id: \.self) { index in
                    MessageButton(action: actions[index])
                }
            }
        }
        .padding(10)
        .frame(width: OverlayLayout.messageMaxWidth)
        .modifier(MessageSurface(shape: RoundedRectangle(cornerRadius: OverlayLayout.messageCornerRadius, style: .continuous)))
    }
}

/// ✕ d'une carte : place gardée, visible et cliquable seulement sous le pointeur.
private struct MessageCloseButton: View {
    @Environment(AppModel.self) private var model
    var onDismiss: () -> Void

    var body: some View {
        let hovered = model.overlay.state.isHovered
        Button(action: onDismiss) {
            Image(systemName: "xmark")
                .font(.system(size: 8.5, weight: .bold))
                .foregroundStyle(.secondary)
                .frame(width: 22, height: 22)
                .background(Circle().fill(.primary.opacity(0.09)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .opacity(hovered ? 1 : 0)
        .allowsHitTesting(hovered)
        .animation(OverlayStyle.fade, value: hovered)
        .help("Fermer le message")
        .accessibilityLabel("Fermer le message")
    }
}

/// Les boutons macOS restent séparés du matériau de la carte ; seule l'action principale prend l'accent.
private struct MessageButton: View {
    var action: MessageAction

    var body: some View {
        let button = Button(action.title, action: action.perform)
            .controlSize(.small)
            .fixedSize()
            .help(action.help ?? action.title)
        if action.prominent {
            button.buttonStyle(.borderedProminent).tint(Color(nsColor: .controlAccentColor))
        } else {
            button.buttonStyle(.bordered)
        }
    }
}

/// Bulle flottante en bas au centre de l'écran, sans jamais prendre le focus.
/// Le panneau garde une taille fixe ; seule la pilule, à l'intérieur, s'anime.
@MainActor
final class OverlayController {
    private static let log = Logger.wispad("bulle")
    let state = OverlayState()
    private(set) var panel: NSPanel?
    /// Contenu SwiftUI de la bulle, conservé quand le panneau est remplacé.
    private var content: NSView?
    private weak var model: AppModel?
    private var wanted = false
    /// Invalide les retraits en attente quand la bulle revient avant la fin de sa disparition.
    private var presentation = 0
    private var monitors: [Any] = []
    /// Pointeur à l'apparition du message affiché, tant qu'il n'a pas bougé : pas de survol avant un mouvement.
    private var restingPointer: CGPoint?
    private var visibilityTask: Task<Void, Never>?
    private var visibilityRecoveries = 0
    nonisolated(unsafe) private var spaceObserver: NSObjectProtocol?
    nonisolated(unsafe) private var activationObserver: NSObjectProtocol?
    nonisolated(unsafe) private var occlusionObserver: NSObjectProtocol?
    nonisolated(unsafe) private var dockObserver: NSObjectProtocol?
    private var dockCache: (frame: CGRect, shown: Bool, generation: Int, at: Date)?
    /// Avance à chaque changement d'espace (bureau, app en plein écran).
    private(set) var spaceGeneration = 0
    /// Un seul remplacement par espace visité : pas de boucle si un espace refuse aussi le panneau neuf.
    private var replacedGeneration: Int?
    private var spaceReplacements = 0
    /// Faux dans les tests : la bulle suit les phases sans mettre de fenêtre à l'écran.
    var displaysPanel = true
    /// Lecture de `isOnActiveSpace`, remplaçable dans les tests faute d'espace plein écran.
    var isOnActiveSpace: @MainActor (NSWindow) -> Bool = { $0.isOnActiveSpace }
    /// Écrans, pointeur et écran principal lus de macOS ; remplaçables dans les tests pour brancher, débrancher ou
    /// régler autrement des écrans simulés.
    var screens: @MainActor () -> [OverlayScreen] = { NSScreen.screens.compactMap { OverlayScreen($0) } }
    var pointer: @MainActor () -> CGPoint = { NSEvent.mouseLocation }
    var mainScreen: @MainActor () -> UInt32? = { NSScreen.main?.displayID }
    /// Écrans lus au dernier changement : seul un écran branché, débranché, déplacé ou redimensionné déplace la bulle.
    private(set) var knownScreens: [OverlayScreen] = []
    /// Numéro de l'écran où la bulle a été placée : elle y reste tant qu'elle est affichée, même quand les coordonnées
    /// de tous les écrans changent (autre écran principal, autre résolution d'un voisin).
    private var placedScreen: UInt32?
    nonisolated(unsafe) private var screenObserver: NSObjectProtocol?
    /// Aperçu demandé depuis Réglages : le message bref s'affiche à la place de ce rôle.
    var previewRole: OverlayRole?

    var isMonitoringMouse: Bool { !monitors.isEmpty }

    /// Métadonnées de présence seulement, sans le texte d'un message ni la position à l'écran.
    var diagnosticState: OverlayDiagnosticState {
        OverlayDiagnosticState(installed: panel != nil, wanted: wanted,
                               visible: panel?.isVisible == true,
                               onActiveSpace: panel.map(isOnActiveSpace) == true,
                               recoveries: visibilityRecoveries,
                               spaceReplacements: spaceReplacements)
    }

    deinit {
        visibilityTask?.cancel()
        if let spaceObserver { NSWorkspace.shared.notificationCenter.removeObserver(spaceObserver) }
        if let activationObserver { NSWorkspace.shared.notificationCenter.removeObserver(activationObserver) }
        if let occlusionObserver { NotificationCenter.default.removeObserver(occlusionObserver) }
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
        if let dockObserver { DistributedNotificationCenter.default().removeObserver(dockObserver) }
    }

    func install(model: AppModel) {
        self.model = model
        let hosting = FirstMouseHostingView(rootView: OverlayBar().environment(model))
        hosting.sizingOptions = []
        let panel = Self.makePanel(appearance: panelAppearance)
        panel.contentView = hosting
        content = hosting
        self.panel = panel
        observeOcclusion(of: panel)
        state.onPillFrameChange = { [weak self] in self?.updateMouse() }
        observe()
        if let spaceObserver { NSWorkspace.shared.notificationCenter.removeObserver(spaceObserver) }
        spaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.spaceGeneration += 1
                self.dockCache = nil
                // Changement d'espace pendant une dictée : la bulle suit sans attendre la surveillance.
                self.restoreVisibilityIfNeeded()
            }
        }
        if let activationObserver { NSWorkspace.shared.notificationCenter.removeObserver(activationObserver) }
        activationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.dockCache = nil
                self.restoreVisibilityIfNeeded()
            }
        }
        if let dockObserver { DistributedNotificationCenter.default().removeObserver(dockObserver) }
        dockObserver = DistributedNotificationCenter.default().addObserver(
            forName: NSNotification.Name("com.apple.dock.prefchanged"), object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.dockCache = nil }
        }
        knownScreens = screens()
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.screensDidChange() }
        }
        // La toute première lecture de la liste des fenêtres coûte des dizaines de ms : faite d'avance,
        // hors du fil principal, pour ne pas retarder la première bulle.
        DispatchQueue.global(qos: .utility).async {
            _ = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID)
        }
    }

    private func observeOcclusion(of panel: NSPanel) {
        if let occlusionObserver { NotificationCenter.default.removeObserver(occlusionObserver) }
        occlusionObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didChangeOcclusionStateNotification, object: panel, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.restoreVisibilityIfNeeded() }
        }
    }

    /// Sombre pour le noir profond ; pour le verre, celle du réglage Apparence du verre (claire par défaut, ou celle de
    /// l'app), bulle de dictée comprise.
    private var panelAppearance: NSAppearance? {
        guard let settings = model?.settings, settings.bubbleStyle == .glass else { return NSAppearance(named: .darkAqua) }
        return settings.bubbleGlass.appearance.nsAppearance
    }

    /// Réglages › Bulle et messages : le nouveau style ou la nouvelle apparence du verre vaut tout de suite, message
    /// affiché compris.
    func bubbleStyleChanged() {
        panel?.appearance = panelAppearance
    }

    private static func makePanel(appearance: NSAppearance?) -> NSPanel {
        let panel = NSPanel(
            contentRect: NSRect(origin: .zero, size: OverlayLayout.panelSize),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isFloatingPanel = true
        panel.level = .statusBar
        // La bulle accompagne aussi les fenêtres d'autres apps (Stage Manager et plein écran).
        panel.collectionBehavior = [.canJoinAllSpaces, .canJoinAllApplications, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.appearance = appearance
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.canHide = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.isMovable = false
        // Pas de zoom du serveur de fenêtres à l'affichage : seule la pilule s'anime.
        panel.animationBehavior = .none
        panel.ignoresMouseEvents = true
        return panel
    }

    func show() {
        guard panel != nil else { return }
        let appearing = !wanted || !state.presented
        applyPhase(appearing: appearing)
        wanted = true
        presentation += 1
        if displaysPanel {
            replacePanelIfOffActiveSpace()
        }
        if let panel, !panel.isVisible, displaysPanel {
            if let next = target(for: state.mode) {
                panel.setFrame(next.frame, display: false)
                placedScreen = next.screen
            }
            panel.orderFrontRegardless()
        } else {
            moveToTarget()
        }
        if appearing {
            withAnimation(reduceMotion ? OverlayStyle.fade : OverlayStyle.appear) {
                state.presented = true
            }
        }
        updateInteractivity()
        monitorVisibility()
    }

    func hide() {
        guard panel != nil, wanted else { return }
        wanted = false
        visibilityTask?.cancel()
        visibilityTask = nil
        presentation += 1
        let token = presentation
        updateInteractivity()
        withAnimation(reduceMotion ? OverlayStyle.fade : OverlayStyle.disappear, completionCriteria: .removed) {
            state.presented = false
        } completion: { [weak self] in
            self?.orderOut(ifStill: token)
        }
        // Filet si l'animation ne rend pas la main (écran éteint, fenêtre masquée).
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 900_000_000)
            self?.orderOut(ifStill: token)
        }
    }

    private func orderOut(ifStill token: Int) {
        guard !wanted, presentation == token else { return }
        panel?.orderOut(nil)
    }

    /// Réveillée immédiatement par les événements (écran, espace, app active, occlusion), avec un repli lent
    /// à 500 ms tant que la bulle reste affichée si macOS retire ou débranche sans notifier.
    private func monitorVisibility() {
        guard displaysPanel, visibilityTask == nil else { return }
        visibilityTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(nanoseconds: 500_000_000) } catch { return }
                guard !Task.isCancelled else { return }
                self?.restoreVisibilityIfNeeded()
            }
        }
    }

    private func restoreVisibilityIfNeeded() {
        guard wanted, displaysPanel, var panel else { return }
        // La bulle elle-même, pas le panneau transparent qui l'entoure : il peut encore toucher un écran voisin quand la
        // bulle était sur un écran débranché. Sans aucun écran, rien à restaurer.
        let onScreen = !OverlayGeometry.isLost(bubbleFrame(in: panel), among: screens())
        let onActiveSpace = isOnActiveSpace(panel)
        guard !panel.isVisible || !onActiveSpace || !onScreen || panel.alphaValue == 0 else { return }
        visibilityRecoveries += 1
        Self.log.notice("Restauration de la bulle : visible=\(panel.isVisible) espaceActif=\(onActiveSpace) surEcran=\(onScreen)")
        if replacePanelIfOffActiveSpace(), let replacement = self.panel {
            panel = replacement
        }
        if !onScreen, let next = target(for: state.mode) {
            panel.setFrame(next.frame, display: false)
            placedScreen = next.screen
        }
        panel.alphaValue = 1
        panel.orderFrontRegardless()
    }

    /// Cadre de la bulle (taille la plus grande de ce mode) dans ce panneau, en coordonnées écran.
    private func bubbleFrame(in panel: NSPanel) -> CGRect {
        let size = OverlayLayout.contentSize(for: state.mode, hasReadyText: model?.coordinator.failureText != nil,
                                             style: model?.settings.bubbleStyle ?? .black, size: model?.settings.bubbleSize ?? 1)
        return OverlayGeometry.bubble(bottomCenter: OverlayLayout.bottomCenter(of: panel.frame), contentSize: size)
    }

    /// Écran branché ou débranché, autre résolution, autre échelle, autre écran principal : macOS ne déplace pas un
    /// panneau sans barre de titre. La bulle affichée reprend aussitôt sa place sur son écran s'il est toujours là,
    /// sinon sur celui du pointeur ; la zone de saisie, lue dans les coordonnées d'avant, est oubliée. Un Dock ou une
    /// barre des menus qui changent ne déplacent rien : la bulle reste entière sur son écran.
    func screensDidChange() {
        dockCache = nil
        let current = screens()
        let changed = !OverlayScreen.sameDisplays(current, knownScreens)
        knownScreens = current
        guard changed else {
            restoreVisibilityIfNeeded()
            return
        }
        InputZoneTracker.reset()
        guard wanted, displaysPanel, let panel, panel.isVisible, let next = target(for: state.mode) else {
            restoreVisibilityIfNeeded()
            return
        }
        placedScreen = next.screen
        if panel.frame != next.frame {
            panel.setFrame(next.frame, display: false)
        }
    }

    /// macOS ne rattache une fenêtre de tous les bureaux à un espace plein écran qu'à sa toute première
    /// apparition. Une app passée en plein écran ensuite n'affiche donc jamais la bulle, même visible
    /// (journal du 4 octobre 2026 : espaceActif=false pendant toute la dictée). Ni orderFront, ni un
    /// retrait suivi d'un nouvel affichage, ni un changement de collectionBehavior ne l'y ajoutent ;
    /// un panneau neuf rejoint l'espace actif dès son premier affichage. Le contenu SwiftUI le suit.
    @discardableResult
    func replacePanelIfOffActiveSpace() -> Bool {
        guard let old = panel, let content, !isOnActiveSpace(old), replacedGeneration != spaceGeneration else { return false }
        replacedGeneration = spaceGeneration
        spaceReplacements += 1
        let replacement = Self.makePanel(appearance: panelAppearance)
        replacement.setFrame(old.frame, display: false)
        replacement.ignoresMouseEvents = old.ignoresMouseEvents
        let wasVisible = old.isVisible
        old.orderOut(nil)
        old.contentView = NSView()
        replacement.contentView = content
        panel = replacement
        observeOcclusion(of: replacement)
        Self.log.notice("Bulle recréée pour l'espace actif")
        if wasVisible {
            replacement.orderFrontRegardless()
        }
        return true
    }

    private var reduceMotion: Bool {
        state.forcesReduceMotion || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    /// Cadre du panneau pour ce mode : position choisie dans Réglages (sinon au-dessus du Dock, au centre), puis,
    /// pour les messages, décalage hors de la zone de saisie lue au dernier collage dans l'app au premier plan.
    func targetFrame(for mode: OverlayMode) -> NSRect? {
        target(for: mode)?.frame
    }

    /// Cadre du panneau pour ce mode et numéro de l'écran qui l'accueille : celui de la saisie, sinon celui où la bulle
    /// est déjà (pas de saut d'écran en cours de dictée), sinon celui de la souris (`OverlayGeometry.screen`). nil sans
    /// écran : la bulle reste où elle est.
    private func target(for mode: OverlayMode) -> (frame: NSRect, screen: UInt32)? {
        guard let model else { return nil }
        let placement = model.settings.overlayPlacement
        let role = mode.isMessage ? (previewRole ?? mode.role) : mode.role
        let positionRole = placement.positionRole(for: role)
        let referenceSize = mode.isMessage && positionRole == .dictation
            ? OverlayLayout.contentSize(for: .finishing, hasReadyText: false, style: model.settings.bubbleStyle,
                                        size: model.settings.bubbleSize) : nil
        let size = OverlayLayout.contentSize(for: mode, hasReadyText: model.coordinator.failureText != nil,
                                             style: model.settings.bubbleStyle, size: model.settings.bubbleSize)
        let zone = mode.isMessage && placement.shouldAvoidInput && previewRole == nil
            ? InputZoneTracker.zone(frontmost: NSWorkspace.shared.frontmostApplication?.processIdentifier) : nil
        let shown = panel.flatMap { $0.isVisible ? $0 : nil }
        guard let screen = OverlayGeometry.screen(
            among: screens(), zone: zone, shownOn: shown == nil ? nil : placedScreen,
            shownAt: shown.map { OverlayLayout.bottomCenter(of: $0.frame) }, pointer: pointer(), main: mainScreen()
        ) else { return nil }
        let bottomCenter = OverlayGeometry.bottomCenter(on: screen, anchor: placement.anchor(for: positionRole), contentSize: size,
                                                        dockShown: screen.visible.minY > screen.frame.minY + 0.5 && cachedDockShown(onFrame: screen.frame),
                                                        zone: zone,
                                                        referenceSize: referenceSize)
        return (OverlayLayout.panelFrame(bottomCenter: bottomCenter), screen.id)
    }

    private func cachedDockShown(onFrame frame: CGRect) -> Bool {
        let now = Date()
        if let dockCache, dockCache.frame == frame, dockCache.generation == spaceGeneration,
           now.timeIntervalSince(dockCache.at) < 1.0 {
            return dockCache.shown
        }
        let shown = Self.dockShown(onFrame: frame)
        dockCache = (frame, shown, spaceGeneration, now)
        return shown
    }

    /// Bulle déjà affichée dont le mode change de place (fin de dictée → alerte) : elle glisse vers sa nouvelle place.
    func moveToTarget() {
        guard displaysPanel, wanted, let panel, panel.isVisible, let next = target(for: state.mode) else { return }
        placedScreen = next.screen
        let frame = next.frame
        guard abs(frame.minX - panel.frame.minX) > 1 || abs(frame.minY - panel.frame.minY) > 1 else { return }
        if reduceMotion {
            panel.setFrame(frame, display: true)
        } else {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.22
                context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                panel.animator().setFrame(frame, display: true)
            }
        }
    }

    /// Transaction qui pose un nouveau mode. Bulle qui naît : déjà dans le bon état dès la première
    /// image, sans morphose depuis la dictée précédente. Bulle déjà là : le changement s'anime.
    static func modeTransaction(appearing: Bool, reduceMotion: Bool) -> Transaction {
        guard !appearing else {
            var transaction = Transaction()
            transaction.disablesAnimations = true
            return transaction
        }
        return Transaction(animation: reduceMotion ? OverlayStyle.fade : OverlayStyle.morph)
    }

    private func applyPhase(appearing: Bool) {
        guard let model,
              let mode = OverlayMode.resolve(phase: model.coordinator.phase, notice: model.coordinator.notice,
                                             confirmsLearning: model.coordinator.noticeConfirmsLearning,
                                             offersUpdate: model.coordinator.noticeOffersUpdate),
              mode != state.mode else { return }
        withTransaction(Self.modeTransaction(appearing: appearing, reduceMotion: reduceMotion)) {
            state.mode = mode
        }
        restingPointer = mode.isMessage ? pointer() : nil
    }

    /// Lit les fenêtres à l'écran pour savoir si le Dock est affiché sur cet écran (1 à 3 ms une fois
    /// la liste préchauffée par install(), 25 à 30 ms sinon).
    static func dockShown(on screen: NSScreen) -> Bool {
        dockShown(onFrame: screen.frame)
    }

    /// Même lecture, pour l'écran de ce cadre.
    static func dockShown(onFrame frame: CGRect) -> Bool {
        let dockPIDs = Set(NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").map(\.processIdentifier))
        guard !dockPIDs.isEmpty else { return false }
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
        let primaryHeight = NSScreen.screens.first?.frame.maxY ?? frame.maxY
        return OverlayLayout.dockShown(on: frame, primaryHeight: primaryHeight, windows: windows, dockPIDs: dockPIDs)
    }

    /// Maintien et finalisation : tout le panneau laisse passer la souris.
    /// Mains libres et messages : seule la pilule la capte, suivie par des moniteurs de mouvement.
    private func updateInteractivity() {
        guard let panel else { return }
        if wanted && state.mode.isInteractive {
            installMonitors()
            updateMouse()
        } else {
            removeMonitors()
            state.isHovered = false
            panel.ignoresMouseEvents = true
            model?.coordinator.holdMessages(false)
        }
    }

    private func updateMouse() {
        guard let panel, isMonitoringMouse else { return }
        let location = pointer()
        if let resting = restingPointer, OverlayLayout.pointerMoved(from: resting, to: location) { restingPointer = nil }
        // Message paru sous un pointeur immobile : ni ✕, ni pause, et les clics passent à l'app en dessous.
        let inside = restingPointer == nil && OverlayLayout.pill(state.pillFrame, in: panel.frame, contains: location)
        if state.isHovered != inside { state.isHovered = inside }
        // Le décompte d'un message attend tant que le pointeur est dessus ; la bulle d'enregistrement n'en a pas.
        model?.coordinator.holdMessages(inside && state.mode.isMessage)
        if panel.ignoresMouseEvents == inside {
            panel.ignoresMouseEvents = !inside
        }
    }

    private func installMonitors() {
        guard monitors.isEmpty else { return }
        // Global : le curseur au-dessus des autres apps. Local : au-dessus de la bulle, quand elle capte la souris.
        if let global = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged], handler: { [weak self] _ in
            MainActor.assumeIsolated { self?.updateMouse() }
        }) {
            monitors.append(global)
        }
        if let local = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged], handler: { [weak self] event in
            MainActor.assumeIsolated { self?.updateMouse() }
            return event
        }) {
            monitors.append(local)
        }
    }

    private func removeMonitors() {
        for monitor in monitors {
            NSEvent.removeMonitor(monitor)
        }
        monitors.removeAll()
    }

    private func refresh() {
        applyPhase(appearing: !wanted || !state.presented)
        moveToTarget()
        updateInteractivity()
    }

    private func observe() {
        guard let model else { return }
        withObservationTracking {
            _ = model.coordinator.phase
            _ = model.coordinator.notice
            _ = model.coordinator.noticeConfirmsLearning
            _ = model.coordinator.noticeOffersUpdate
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.refresh()
                self.observe()
            }
        }
    }
}

final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
    /// Zone toujours active : une app accessoire, jamais au premier plan, reçoit ainsi les mouvements
    /// au-dessus de sa bulle, et le moniteur local les voit passer.
    private let mouseTracker = NSResponder()
    private var trackingArea: NSTrackingArea?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        guard trackingArea == nil else { return }
        let area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeAlways, .inVisibleRect], owner: mouseTracker, userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
    }
}

extension NSScreen {
    /// Numéro de l'écran pour macOS (`CGDirectDisplayID`) : le même quand l'écran change de place, de résolution ou
    /// devient l'écran principal.
    var displayID: UInt32? {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }
}

extension OverlayScreen {
    /// Écran de macOS tel que la bulle le voit ; nil si son numéro ou son cadre sont illisibles.
    @MainActor init?(_ screen: NSScreen) {
        guard let id = screen.displayID else { return nil }
        self.init(id: id, frame: screen.frame, visible: screen.visibleFrame)
    }
}
