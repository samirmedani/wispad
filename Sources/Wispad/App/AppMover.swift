import Foundation
import Observation
import os
import WispadCore

/// Ce qui a empêché de ranger Wispad dans Applications. Rien n'est alors changé, sauf pour `relaunch`.
enum AppMoveFailure: Equatable {
    /// Un autre Wispad installe une mise à jour.
    case busy
    /// Une app du même nom, qui n'est pas un Wispad intact du même développeur, occupe la place.
    case occupied
    /// Un autre Wispad, ouvert, n'a pas voulu quitter.
    case otherOpen
    case copy
    /// La copie n'a pas la signature de Wispad : celui qui tourne est incomplet ou modifié.
    case signature
    /// Wispad est rangé, mais n'a pas pu se rouvrir.
    case relaunch
}

/// Range Wispad dans Applications, sans mot de passe, puis le rouvre de là. Aucun écran ici.
///
/// Pour l'accueil, avant les autorisations (données à une copie protégée par macOS, elles se perdent) :
/// - `model.mover.destination` : le dossier à proposer. Nil quand il n'y a rien à faire : déjà au bon endroit, ou build
///   de développement. Dossier du compte (~/Applications) si celui du Mac est réservé aux administrateurs.
/// - `await model.mover.move()` : copie, vérifie, quitte et rouvre Wispad devant, avec `--moved` puis `arguments`. Ne
///   revient que si cela échoue, avec la raison dans `failure` (`message` : le texte à montrer). `isMoving` est vrai
///   pendant ce temps. `beforeQuit` referme une feuille ouverte, qui empêcherait macOS de quitter.
///
/// Réglages, clés et historique ne bougent pas. L'original reste où il est, image disque ou Téléchargements : y toucher
/// ferait demander par macOS l'accès à ce dossier. Une version plus récente déjà rangée n'est jamais remplacée : c'est
/// elle qui s'ouvre.
@MainActor
@Observable
final class AppMover {
    private(set) var isMoving = false
    private(set) var failure: AppMoveFailure?
    @ObservationIgnored var system = UpdateSystem()
    @ObservationIgnored private let kind: BuildKind
    private static let log = Logger.wispad("rangement")
    /// Dit à la nouvelle instance qu'elle vient d'être rangée.
    static let argument = "--moved"

    init(kind: BuildKind = BuildKind(info: Bundle.main.infoDictionary)) {
        self.kind = kind
    }

    /// Lu une fois : l'app ne change pas de place pendant qu'elle tourne.
    @ObservationIgnored private(set) lazy var destination: URL? =
        kind == .release && system.teamID() != nil ? system.location.destination : nil

    func move(arguments: [String] = [], beforeQuit: @MainActor () -> Void = {}) async {
        guard !isMoving, let destination, let team = system.teamID() else { return }
        isMoving = true
        failure = nil
        let reason = await place(in: destination, teamID: team, arguments: arguments, beforeQuit: beforeQuit)
        Self.log.error("rangement impossible : \(String(describing: reason), privacy: .public)")
        failure = reason
        isMoving = false
    }

    private func place(in folder: URL, teamID: String, arguments: [String], beforeQuit: @MainActor () -> Void) async -> AppMoveFailure {
        let system = self.system
        guard let unlock = system.lock() else { return .busy }
        defer { unlock() }
        let source = system.appURL()
        let target = folder.appendingPathComponent(AppIdentity.displayName + ".app", isDirectory: true)
        var upToDate = false
        if system.exists(target) {
            guard await system.verify(target, teamID) else { return .occupied }
            upToDate = !UpdateInstallRules.isNewer(system.bundleVersion(source), than: system.bundleVersion(target) ?? "")
            // Encore en quarantaine, elle ne se rouvrirait pas : macOS attend un accord déjà donné à celle-ci. Même
            // développeur, signature vérifiée à l'instant.
            if upToDate { UpdateTools.clearQuarantine(target) }
        }
        if !upToDate {
            guard await system.quitOthers() else { return .otherOpen }
            if let problem = await copy(source, to: target, teamID: teamID) { return problem }
        }
        guard system.reopen(target, [Self.argument] + arguments) else { return .relaunch }
        Self.log.notice("rangé dans Applications : réouverture")
        beforeQuit()
        await system.terminate()
        system.forceQuit()
        return .relaunch
    }

    /// La copie attend à côté de sa place, cachée, et n'y entre que vérifiée : jamais une app à moitié copiée.
    private func copy(_ source: URL, to target: URL, teamID: String) async -> AppMoveFailure? {
        let system = self.system
        let staged = UpdateInstallRules.stagingURL(for: target)
        system.remove(staged)
        do {
            try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try await system.copy(source, staged)
        } catch {
            system.remove(staged)
            return .copy
        }
        UpdateTools.clearQuarantine(staged)
        guard await system.verify(staged, teamID) else {
            system.remove(staged)
            return .signature
        }
        let placed = system.exists(target) ? (try? system.swap(staged, target)) != nil : system.move(staged, target)
        // Après un échange, l'ancienne version ; après un échec, la copie.
        system.remove(staged)
        return placed ? nil : .copy
    }
}

extension AppMoveFailure {
    var message: String {
        switch self {
        case .busy: return String(localized: "Un autre Wispad installe une mise à jour : réessaie dans un instant.")
        case .occupied: return String(localized: "Une autre app nommée Wispad est déjà dans Applications : mets-la à la corbeille, puis réessaie.")
        case .otherOpen: return String(localized: "Un autre Wispad est ouvert : quitte-le, puis réessaie.")
        case .copy: return String(localized: "La copie dans Applications a échoué : glisse toi-même Wispad dans ce dossier.")
        case .signature: return String(localized: "Ce Wispad est incomplet ou modifié : télécharge-le de nouveau.")
        case .relaunch: return String(localized: "Wispad est rangé mais n'a pas pu se rouvrir : quitte-le, puis ouvre-le depuis Applications.")
        }
    }
}
