import Foundation
import Testing
@testable import WispadApp
@testable import WispadCore

/// Une 1.0 installée par une 0.9 n'a pas d'ancienne version à côté d'elle : si elle s'arrête à chaque lancement, il
/// faut encore pouvoir en sortir. Préférences temporaires, installation simulée.
@MainActor
struct StartupRescueTests {
    private final class Preferences {
        let suite = "wispad-secours-" + UUID().uuidString
        let defaults: UserDefaults

        init() throws { defaults = try #require(UserDefaults(suiteName: suite)) }

        deinit { UserDefaults.standard.removePersistentDomain(forName: suite) }
    }

    private func release(_ version: String, system: Int = 14) throws -> ReleaseInfo {
        let requirement = MacRequirement(system: MacOSVersion(major: system), processors: [.appleSilicon, .intel])
        return ReleaseInfo(
            version: try #require(SemanticVersion(version)), tag: "v" + version, notes: "",
            pageURL: ReleaseCheck.releasesURL.appendingPathComponent("tag/v" + version),
            diskImage: DiskImageAsset(url: ReleaseCheck.releasesURL.appendingPathComponent("download/v\(version)/Wispad.dmg"),
                                      requirement: requirement)
        )
    }

    private func rescue(_ preferences: Preferences, writable: Bool = true, opened: @escaping @MainActor (URL) -> Void = { _ in }) -> StartupRescue {
        let rescue = StartupRescue(version: "1.0.0", reason: .unfinishedLaunches)
        rescue.defaults = preferences.defaults
        rescue.mac = HostMac(system: MacOSVersion(major: 14, minor: 6), processor: .intel)
        var system = UpdateSystem()
        system.appURL = { URL(fileURLWithPath: "/Applications/Wispad.app") }
        system.teamID = { "ABCDE12345" }
        system.isWritable = { _ in writable }
        system.isReadOnlyVolume = { _ in false }
        system.lock = { {} }
        system.makeWorkspace = { URL(fileURLWithPath: "/private/tmp/wispad-secours-test", isDirectory: true) }
        // L'installation elle-même est essayée dans UpdateInstallerTests.
        system.download = { _, _, _ in throw UpdateFailure.download }
        system.remove = { _ in }
        system.open = opened
        rescue.installer.system = system
        return rescue
    }

    /// Deux arrêts de suite, et le troisième lancement propose d'en sortir. Un lancement réussi, ou une autre version,
    /// remet le compte à zéro.
    @Test func helpComesAfterTwoLaunchesInARowThatStopped() throws {
        let preferences = try Preferences()
        let defaults = preferences.defaults
        #expect(StartupRescue.begin("1.0.0", defaults: defaults) == 0)
        #expect(StartupRescue.begin("1.0.0", defaults: defaults) == 1)
        #expect(StartupRescue.begin("1.0.0", defaults: defaults) == StartupRescue.limit)
        // Fenêtre de secours quittée : elle revient.
        #expect(StartupRescue.begin("1.0.0", defaults: defaults) > StartupRescue.limit)

        #expect(StartupRescue.begin("1.0.1", defaults: defaults) == 0)
        StartupRescue.finish(defaults: defaults)
        #expect(StartupRescue.begin("1.0.1", defaults: defaults) == 0)
    }

    /// La plus récente des versions d'avant que ce Mac sait ouvrir ; celle qui s'arrête n'est plus proposée seule.
    @Test func goingBackInstallsTheLatestEarlierVersionThisMacOpens() async throws {
        let preferences = try Preferences()
        let rescue = rescue(preferences)
        let releases = try [release("0.9.10"), release("1.0.1"), release("0.9.11"), release("1.0.0"), release("0.9.12", system: 26)]
        rescue.fetchHistory = { releases }
        await rescue.goBack()
        #expect(rescue.installer.target == SemanticVersion("0.9.11"))
        #expect(UpdateTrial.failedVersion(defaults: preferences.defaults) == SemanticVersion("1.0.0"))

        // Téléchargement raté : la fenêtre le dit, et on peut réessayer.
        let deadline = ContinuousClock.now + .seconds(30)
        while rescue.isBusy, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        #expect(rescue.installer.phase == .failed(.download))
        #expect(rescue.step == .installing && !rescue.isBusy)
    }

    @Test func withoutAnAnswerFromGitHubItCanBeTriedAgain() async throws {
        let preferences = try Preferences()
        let rescue = rescue(preferences)
        rescue.fetchHistory = { nil }
        await rescue.goBack()
        #expect(rescue.step == .unavailable && !rescue.isBusy)
        #expect(UpdateTrial.failedVersion(defaults: preferences.defaults) == nil)

        let earlier = try release("0.9.11")
        rescue.fetchHistory = { [earlier] }
        await rescue.goBack()
        #expect(rescue.installer.target == earlier.version)
    }

    /// Wispad ouvert là où il ne peut pas être remplacé : la page de cette version s'ouvre, et la fenêtre le dit.
    @Test func whereItCannotBeReplacedThePageOpens() async throws {
        let preferences = try Preferences()
        var opened: [URL] = []
        let rescue = rescue(preferences, writable: false) { opened.append($0) }
        let earlier = try release("0.9.11")
        rescue.fetchHistory = { [earlier] }
        await rescue.goBack()
        #expect(rescue.step == .page && !rescue.isBusy)
        #expect(opened == [earlier.pageURL])
    }
}
