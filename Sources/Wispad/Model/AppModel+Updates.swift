import Foundation
import WispadCore

/// Mises à jour : rappel, installation, retour à une version précédente.
extension AppModel {
    /// Version plus récente trouvée par la vérification : rappelée une seule fois par version dans la bulle, quand
    /// elle se libère après une dictée ; jamais pendant la configuration guidée.
    func noteAvailableRelease(_ release: ReleaseInfo) {
        guard onboarding == nil, !checkingForUpdates,
              UpdateReminder.shouldRemind(release.version, lastReminded: settings.updateRemindedVersion) else { return }
        coordinator.offerUpdate(release)
    }

    /// Le rappel vient de paraître dans la bulle : il ne reviendra plus pour cette version.
    func noteUpdateReminded(_ version: SemanticVersion) {
        setDisplayChoice(\.updateRemindedVersion, version.description)
    }

    /// Ouvre la fenêtre sur la mise à jour : notes de version et bouton d'installation.
    func showUpdate(_ release: ReleaseInfo) {
        updateSheet = release
        open(.update)
    }

    func showAvailableUpdate() {
        if case .available(let release) = BuildStatus.shared.display { showUpdate(release) }
    }

    func closeUpdate() { onClose?(.update) }

    func updateWindowClosed() {
        updater.dismissFailure()
        updateSheet = nil
    }

    /// « Nouveautés de cette version » (Réglages › À propos) : les notes de la version installée, dans la fenêtre de mise à
    /// jour, sans installation. Faux si GitHub ne les rend pas (hors ligne, version de développement).
    @discardableResult
    func showWhatsNew() async -> Bool {
        guard let version = BuildStatus.shared.version.flatMap(SemanticVersion.init),
              let release = await BuildStatus.shared.release(version) else {
            statusBanner = String(localized: "Nouveautés indisponibles pour l'instant : vérifie ta connexion.")
            return false
        }
        showUpdate(release)
        return true
    }

    /// « Rechercher une mise à jour » (menu, Réglages › À propos) : une version plus récente ouvre tout de suite la
    /// fenêtre de mise à jour, sans rappel dans la bulle ensuite.
    func checkForUpdates() {
        Task { @MainActor [weak self] in
            guard let self else { return }
            checkingForUpdates = true
            let release = await BuildStatus.shared.checkNow()
            checkingForUpdates = false
            guard let release else { return }
            noteUpdateReminded(release.version)
            showUpdate(release)
        }
    }

    /// « Mettre à jour » : installation en un clic, suivie dans la fenêtre de mise à jour. Si elle ne peut pas se faire
    /// ici (dossier non modifiable, release sans disque…), la page de la release s'ouvre à la place.
    func installUpdate(_ release: ReleaseInfo) {
        let status = BuildStatus.shared
        guard let version = status.version else { return }
        let started = updater.install(
            release, kind: status.kind, installed: version,
            isIdle: { [weak self] in self?.readyForUpdate == true }, relaunchArguments: { Self.updatedArguments }
        )
        if started { updateSheet = release }
    }

    /// « Ranger et relancer » (fenêtre de mise à jour) : Wispad se rouvre depuis Applications, sur le même écran, et la
    /// mise à jour peut alors se faire en un clic.
    func moveToApplications() {
        Task { [mover, settings] in
            await mover.move(arguments: ["--section", settings.mainTab.rawValue])
        }
    }

    /// La nouvelle version confirme la mise à jour par la bulle seule, sans rouvrir de fenêtre.
    static let updatedArguments = ["--updated"]

    /// Lit sur GitHub les versions précédentes. Faux sans réponse (hors ligne, GitHub limité).
    @discardableResult
    func loadPreviousReleases() async -> Bool {
        let status = BuildStatus.shared
        guard let all = await status.fetchHistory() else { return false }
        previousReleases = ReleaseCheck.previous(all.filter { $0.obstacle(on: status.mac) == nil },
                                                 before: status.version.flatMap(SemanticVersion.init))
        return true
    }

    /// « Revenir en arrière » (Réglages › À propos), après confirmation : la même installation en un clic
    /// qu'une mise à jour, mêmes vérifications, pour exactement cette version plus ancienne. La version quittée n'est
    /// plus rappelée dans la bulle ; Réglages › À propos la propose toujours, pour revenir quand on veut.
    func revert(to release: ReleaseInfo) {
        let status = BuildStatus.shared
        guard let version = status.version, let current = SemanticVersion(version), release.version < current else { return }
        let started = updater.install(
            release, kind: status.kind, installed: version, target: release.version,
            isIdle: { [weak self] in self?.readyForUpdate == true }, relaunchArguments: { Self.updatedArguments }
        )
        if started, UpdateReminder.shouldRemind(current, lastReminded: settings.updateRemindedVersion) {
            noteUpdateReminded(current)
        }
    }

    /// Premier lancement après une mise à jour : la bulle le confirme, sans fenêtre ni prise de focus.
    func announceUpdated(installed: String = BuildStatus.shared.versionName) {
        coordinator.announce(String(localized: "Wispad \(installed) est installé"), relay: false)
    }
}
