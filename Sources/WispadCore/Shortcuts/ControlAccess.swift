import Foundation

/// Ce que macOS laisse Wispad faire hors de ses fenêtres : voir le raccourci, lire le champ où l'on écrit, y coller le
/// texte. Une seule autorisation porte les trois.
public enum ControlAccess: String, Codable, Sendable {
    case none
    /// macOS 27.3, « Choisir des apps » : le texte s'écrit dans les apps choisies, mais aucune frappe n'arrive.
    case someApps
    case everywhere

    /// `trusted` : ce que macOS répond à Wispad sur lui-même, « oui » dès qu'une seule app est permise.
    /// `refusedElsewhere` : ce que répond une app que personne ne choisit.
    public init(trusted: Bool, refusedElsewhere: Bool) {
        self = !trusted ? .none : refusedElsewhere ? .someApps : .everywhere
    }
}

/// Autorisations de macOS dont dépend l'écoute du clavier, lues sans rien demander.
public struct KeyboardPermissions: Equatable, Sendable {
    public var access: ControlAccess
    /// Wispad est coupé dans « Surveillance de l'entrée » : l'écoute se crée, mais ne reçoit rien.
    public var listenRefused: Bool

    public init(access: ControlAccess = .none, listenRefused: Bool = false) {
        self.access = access
        self.listenRefused = listenRefused
    }

    public static let all = KeyboardPermissions(access: .everywhere)
}
