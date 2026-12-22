import Foundation

/// Garde de l'écoute du clavier (KeyboardTap), vérifiée toutes les 3 s et à chaque coupure signalée par macOS.
/// Placée en tête de la session, l'écoute voit passer et peut avaler chaque frappe de toutes les apps : réarmée
/// après le retrait d'une autorisation, elle peut retenir le clavier de tout le Mac. Elle n'est donc réarmée qu'avec
/// les autorisations de son installation ; sinon elle est retirée, puis réinstallée quand elles reviennent. Rien n'est
/// jamais demandé à macOS ici.
public struct KeyboardTapWatch: Equatable, Sendable {
    public enum Decision: Equatable, Sendable {
        /// Rien à faire.
        case keep
        /// Écoute coupée par macOS (lenteur, saisie sécurisée, veille) : la réarmer, ses autorisations sont là.
        case reenable
        /// Une autorisation de l'installation a été retirée : retirer l'écoute, sans jamais la réarmer.
        case remove
        /// Pas d'écoute : essayer de l'installer.
        case install
    }

    /// Autorisations présentes à la dernière installation réussie ; nil tant qu'aucune n'a réussi.
    public private(set) var installedWith: KeyboardPermissions?

    public init() {}

    /// Une écoute vient d'être installée avec ces autorisations.
    public mutating func installed(with permissions: KeyboardPermissions) {
        installedWith = permissions
    }

    /// Une autorisation présente à l'installation manque maintenant.
    public func withdrawn(_ now: KeyboardPermissions) -> Bool {
        guard let installedWith else { return false }
        return now.access != .everywhere || (now.listenRefused && !installedWith.listenRefused)
    }

    /// Écoute installée, active ou coupée par macOS.
    public func installedTap(enabled: Bool, permissions now: KeyboardPermissions) -> Decision {
        if withdrawn(now) { return .remove }
        return enabled ? .keep : .reenable
    }

    /// Pas d'écoute (jamais installée, invalidée par macOS ou retirée) : installée dès que Wispad a accès à tout, sauf si
    /// la surveillance de l'entrée, là au départ, a été retirée depuis.
    public func missingTap(_ now: KeyboardPermissions) -> Decision {
        now.access == .everywhere && !withdrawn(now) ? .install : .keep
    }
}
