import AppKit
import SwiftUI
import WispadCore

/// Secours du lancement. Une version arrêtée deux fois de suite avant une minute, ou qui ne sait pas lire ses données,
/// propose la précédente avant de refaire ce qui l'arrête. L'essai d'une mise à jour (`UpdateTrial`) revient seul en
/// arrière quand l'ancienne version est restée à côté ; ici elle n'y est pas : 1.0 installée par une 0.9, qui n'en garde
/// pas de copie, ou panne apparue plus tard.
@MainActor
@Observable
final class StartupRescue {
    enum Reason: Equatable {
        case unfinishedLaunches
        /// Le message de l'erreur, tel que macOS ou la base le donne.
        case unreadableData(String)
    }

    enum Step: Equatable {
        case question
        case searching
        /// Installation en cours ou échouée : `installer.phase` dit où elle en est.
        case installing
        /// GitHub ne répond pas, ou n'a pas de version plus ancienne pour ce Mac.
        case unavailable
        /// Wispad ne peut pas être remplacé là où il est : la page de la version s'est ouverte.
        case page
    }

    let version: String
    let reason: Reason
    private(set) var step = Step.question
    let installer = UpdateInstaller()
    @ObservationIgnored var fetchHistory: () async -> [ReleaseInfo]? = { await ReleaseFeed().history() }
    @ObservationIgnored var mac = HostMac.current
    @ObservationIgnored var defaults = UserDefaults.standard
    @ObservationIgnored private let onOpenAnyway: () -> Void
    @ObservationIgnored private var window: NSWindow?

    init(version: String, reason: Reason, openAnyway: @escaping () -> Void = {}) {
        self.version = version
        self.reason = reason
        onOpenAnyway = openAnyway
    }

    // MARK: - Lancements inachevés

    /// Un seul arrêt peut être un hasard, et la veille (`CrashWatch`) a déjà rouvert Wispad une fois.
    static let limit = 2
    private static let key = "wispad.launch.unfinished"

    /// Compte ce lancement, et rend le nombre de ceux de la même version qui, juste avant, se sont arrêtés trop tôt.
    static func begin(_ version: String, defaults: UserDefaults = .standard) -> Int {
        let record = defaults.dictionary(forKey: key)
        let unfinished = record?["version"] as? String == version ? record?["count"] as? Int ?? 0 : 0
        defaults.set(["version": version, "count": unfinished + 1] as [String: Any], forKey: key)
        // L'arrêt peut suivre de très près.
        defaults.synchronize()
        return unfinished
    }

    /// Lancement réussi : une minute de marche, ou une fermeture normale.
    static func finish(defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: key)
    }

    // MARK: - Retour à la version d'avant

    var isBusy: Bool { step == .searching || installer.isBusy }

    /// Installe la plus récente des versions plus anciennes que ce Mac sait ouvrir, avec les mêmes vérifications qu'une
    /// mise à jour. Celle qui s'arrête n'est plus proposée d'elle-même sur ce Mac.
    func goBack() async {
        guard !isBusy else { return }
        step = .searching
        let releases = (await fetchHistory() ?? []).filter { $0.obstacle(on: mac) == nil }
        guard let release = ReleaseCheck.previous(releases, before: SemanticVersion(version)).first else {
            step = .unavailable
            return
        }
        let started = installer.install(release, kind: .release, installed: version, target: release.version,
                                        isIdle: { true }, relaunchArguments: { ["--updated"] },
                                        beforeQuit: { [weak self] in self?.window?.orderOut(nil) })
        if started { UpdateTrial.noteFailure(of: version, defaults: defaults) }
        step = started ? .installing : .page
    }

    func openAnyway() {
        window?.orderOut(nil)
        window = nil
        onOpenAnyway()
    }

    func show() {
        let window = NSWindow(contentViewController: NSHostingController(rootView: StartupRescueView(rescue: self)))
        window.title = AppIdentity.displayName
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.backgroundColor = NSColor(Palette.paper)
        window.styleMask = [.titled]
        window.isReleasedWhenClosed = false
        window.center()
        self.window = window
        NSApp.setActivationPolicy(.regular)
        if CommandLine.arguments.contains("--background") {
            window.orderFront(nil)
        } else {
            WindowStage.bringToFront(window)
        }
    }
}
