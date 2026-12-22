import Foundation

/// Où Wispad est installé, et ce que ce compte peut y faire. Ne lit rien lui-même : `AppMover` et `UpdateInstaller`
/// donnent ce qu'ils ont vu du disque.
public struct AppLocation: Equatable, Sendable {
    public enum Place: Equatable, Sendable {
        /// Dossier Applications du Mac, ou l'un de ses sous-dossiers.
        case applications
        /// Dossier Applications du compte (~/Applications).
        case userApplications
        /// Image disque, ou tout autre volume en lecture seule.
        case diskImage
        /// Copie protégée que macOS ouvre à la place d'une app téléchargée et jamais rangée (« translocation »).
        case translocated
        /// Téléchargements, Bureau, autre disque…
        case elsewhere
    }

    public let place: Place
    /// Ce compte peut remplacer l'app là où elle est : la mise à jour en un clic y marche.
    public let isReplaceable: Bool
    /// Dossier où la ranger, sans mot de passe ; nil si elle est déjà au bon endroit, ou s'il n'y en a pas de meilleur.
    public let destination: URL?

    /// - Parameters:
    ///   - isWritable: dossier et app modifiables par ce compte.
    ///   - canUseApplications: faux pour un compte standard, qui ne peut rien poser dans le dossier Applications du Mac.
    public init(app: URL, applications: URL, userApplications: URL, onReadOnlyVolume: Bool, isWritable: Bool,
                canUseApplications: Bool) {
        let folder = app.deletingLastPathComponent().standardizedFileURL.path + "/"
        func isIn(_ root: URL) -> Bool { folder.hasPrefix(root.standardizedFileURL.path + "/") }
        if app.path.contains("/AppTranslocation/") {
            place = .translocated
        } else if onReadOnlyVolume {
            place = .diskImage
        } else if isIn(applications) {
            place = .applications
        } else if isIn(userApplications) {
            place = .userApplications
        } else {
            place = .elsewhere
        }
        isReplaceable = app.pathExtension == "app" && isWritable && place != .translocated && place != .diskImage
        switch place {
        case _ where app.pathExtension != "app": destination = nil
        case .applications: destination = isReplaceable ? nil : userApplications
        case .userApplications: destination = nil
        case .diskImage, .translocated, .elsewhere: destination = canUseApplications ? applications : userApplications
        }
    }
}
