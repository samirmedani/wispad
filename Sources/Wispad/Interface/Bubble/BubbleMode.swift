import AppKit
import SwiftUI
import WispadCore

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

    var isCapturing: Bool { self == .listening || self == .handsFree }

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
    var mode: OverlayMode = .listening {
        didSet {
            // Le temps affiché en mains libres part du début de l'écoute, double appui compris.
            if mode.isCapturing, !oldValue.isCapturing || !presented { listeningSince = Date() }
        }
    }
    @ObservationIgnored private(set) var listeningSince = Date()
    var isHovered = false
    /// Mouvement réduit imposé (démo `--reduce-motion`), en plus du réglage système.
    var forcesReduceMotion = false
    /// Cadre réel de la bulle dans le panneau (origine en haut à gauche), remonté par SwiftUI.
    @ObservationIgnored var pillFrame: CGRect = .zero {
        didSet { if pillFrame != oldValue { onPillFrameChange?() } }
    }
    @ObservationIgnored var onPillFrameChange: (() -> Void)?
}

/// Mesures de la bulle de dictée à une taille donnée (Réglages › Bulle ; 1 : taille d'origine).
struct BubbleMetrics: Equatable {
    var scale: CGFloat = 1

    init(size: Double = 1) { scale = CGFloat(size) }

    var height: CGFloat { (38 * scale).rounded() }
    /// Bulle maintenue : le trait, de son bord gauche au curseur.
    var width: CGFloat { (148 * scale).rounded() }
    /// Mains libres : Annuler, le trait, le temps, Terminer.
    var handsFreeWidth: CGFloat { (244 * scale).rounded() }
    var control: CGFloat { (26 * scale).rounded() }
    var controlInset: CGFloat { (6 * scale).rounded() }
    var clockWidth: CGFloat { (36 * scale).rounded() }
}

/// Géométrie de la bulle : panneau de taille fixe, bulle ancrée en bas au centre.
@MainActor
enum OverlayLayout {
    /// Assez grand pour la carte, l'ombre et la plus grande taille : le panneau ne bouge plus.
    static let panelSize = CGSize(width: 560, height: 232)
    /// Message bref : même hauteur que la bulle de dictée, deux lignes au plus.
    static let messageHeight: CGFloat = 38
    static let messageMaxWidth: CGFloat = 380
    static let messageMaxHeight: CGFloat = 72
    static let cardWidth: CGFloat = 360
    static let cardMaxHeight: CGFloat = 164
    /// Espace transparent sous la bulle : toute son ombre y tient, sinon le bord du panneau la coupait net.
    static let bottomMargin: CGFloat = 40
    static let space = "wispad-overlay"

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
    static func contentSize(for mode: OverlayMode, hasReadyText: Bool, size: Double = 1) -> CGSize {
        let bubble = BubbleMetrics(size: size)
        switch mode {
        case .listening, .finishing: return CGSize(width: bubble.width, height: bubble.height)
        case .handsFree: return CGSize(width: bubble.handsFreeWidth, height: bubble.height)
        case .failure where hasReadyText: return CGSize(width: cardWidth, height: cardMaxHeight)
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

/// Textes de la bulle : des messages brefs, jamais terminés par un point, quelle que soit leur source (erreur de
/// macOS comprise). Les points de suspension restent.
enum OverlayText {
    static func display(_ message: String) -> String {
        guard message.hasSuffix("."), !message.hasSuffix("...") else { return message }
        return String(message.dropLast())
    }
}

