import SwiftUI
import AppKit

/// Apparence de l'app : celle de macOS (par défaut), claire ou sombre. La bulle reste toujours noire.
enum AppAppearance: String, Codable, CaseIterable, Identifiable {
    case system, light, dark

    var id: String { rawValue }

    var title: String {
        switch self {
        case .system: return String(localized: "Système")
        case .light: return String(localized: "Clair")
        case .dark: return String(localized: "Sombre")
        }
    }

    var symbol: String {
        switch self {
        case .system: return "circle.lefthalf.filled"
        case .light: return "sun.max"
        case .dark: return "moon"
        }
    }

    /// `nil` : l'app suit macOS, y compris quand il passe seul du clair au sombre.
    var nsAppearance: NSAppearance? {
        switch self {
        case .system: return nil
        case .light: return NSAppearance(named: .aqua)
        case .dark: return NSAppearance(named: .darkAqua)
        }
    }
}

/// Applique l'apparence à toute l'app. Changée à la main, les fenêtres ouvertes passent de l'une à l'autre en fondu
/// (sauf avec « Réduire les animations ») ; au lancement, elle est posée avant toute fenêtre.
@MainActor
enum AppearanceSwitcher {
    static func apply(_ appearance: AppAppearance, animated: Bool) {
        let target = appearance.nsAppearance
        guard NSApp.appearance?.name != target?.name else { return }
        if animated, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            // La bulle (panneau) n'est pas concernée : elle garde son apparence sombre.
            for window in NSApp.windows where window.isVisible && !(window is NSPanel) {
                guard let layer = window.contentView?.layer else { continue }
                let fade = CATransition()
                fade.type = .fade
                fade.duration = 0.3
                fade.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                layer.add(fade, forKey: "wispad.appearance")
            }
        }
        NSApp.appearance = target
    }
}
