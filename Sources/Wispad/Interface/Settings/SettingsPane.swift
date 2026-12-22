import Foundation

/// Volets de la fenêtre Réglages, dans l'ordre où l'on en a besoin.
enum SettingsPane: String, CaseIterable, Codable, Identifiable {
    case general, dictation, writing, bubble, engines, sync, privacy, permissions, about

    var id: String { rawValue }

    /// Trois familles : dicter, ce qui travaille derrière, Wispad lui-même.
    static let groups: [[SettingsPane]] = [[.general, .dictation, .writing, .bubble], [.engines, .sync], [.privacy, .permissions, .about]]

    var title: String {
        switch self {
        case .general: return String(localized: "Général")
        case .dictation: return String(localized: "Dictée")
        case .writing: return String(localized: "Écriture")
        case .bubble: return String(localized: "Bulle")
        case .engines: return String(localized: "Moteurs")
        case .sync: return String(localized: "Synchro")
        case .privacy: return String(localized: "Confidentialité")
        case .permissions: return String(localized: "Autorisations")
        case .about: return String(localized: "À propos")
        }
    }

    var symbol: String {
        switch self {
        case .general: return "gearshape"
        case .dictation: return "mic"
        case .writing: return "text.cursor"
        case .bubble: return "capsule"
        case .engines: return "cpu"
        case .sync: return "arrow.triangle.2.circlepath"
        case .privacy: return "hand.raised"
        case .permissions: return "checkmark.shield"
        case .about: return "info.circle"
        }
    }
}
