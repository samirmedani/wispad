import Foundation
import Testing
@testable import WispadApp
@testable import WispadCore

@MainActor
struct BuildStatusTests {
    /// Relevé des appels faits par les fermetures simulées.
    @MainActor final class Recorder {
        var available: [SemanticVersion] = []
        var requests = 0
        var freshnessRequests = 0
    }

    private static func release(_ version: String) -> ReleaseInfo {
        ReleaseInfo(version: SemanticVersion(version) ?? SemanticVersion(major: 0, minor: 0, patch: 0), tag: "v" + version,
                    notes: "", pageURL: ReleaseCheck.releasesURL, diskImage: nil)
    }

    @Test func versionLineShowsVersionAndShortCommit() {
        let status = BuildStatus(info: ["CFBundleShortVersionString": "0.1.0", BuildStatus.commitInfoKey: "0123abcdef"])
        #expect(status.kind == .development)
        #expect(status.versionLine == "Wispad 0.1 · 0123abc")
    }

    @Test func versionLineWithoutBuildCommitShowsOnlyTheVersion() {
        let status = BuildStatus(info: ["CFBundleShortVersionString": "0.1.0"])
        #expect(status.commit == nil)
        #expect(status.versionLine == "Wispad 0.1")
        // Sans commit, la version reste comparable à une release ; le diagnostic de commits reste inconnu.
        #expect(status.freshness == .unknown)
    }

    /// « Signaler un problème » reprend la version et le commit de la barre latérale, et la version de macOS.
    @Test func bugReportCarriesTheSidebarVersion() {
        let macOS = OperatingSystemVersion(majorVersion: 15, minorVersion: 3, patchVersion: 1)
        let status = BuildStatus(info: ["CFBundleShortVersionString": "0.1.0", BuildStatus.commitInfoKey: "0123abcdef"])
        #expect(status.bugReportURL(system: macOS).absoluteString
            == "https://github.com/samirmedani/wispad/issues/new?template=bug.yml&version=0.1.0%20%C2%B7%200123abc&macos=macOS%2015.3.1")
        // Version absente de l'Info.plist : « — » dans la barre latérale, le commit seul dans le ticket.
        let unversioned = BuildStatus(info: [BuildStatus.commitInfoKey: "0123abcdef"])
        #expect(unversioned.versionLine == "Wispad — · 0123abc")
        #expect(unversioned.bugReportURL(system: macOS).absoluteString
            == "https://github.com/samirmedani/wispad/issues/new?template=bug.yml&version=0123abc&macos=macOS%2015.3.1")
    }

    @Test func freshnessLabels() {
        #expect(BuildFreshness.upToDate.label == "À jour")
        #expect(BuildFreshness.behind(1).label == "1 commit de retard")
        #expect(BuildFreshness.behind(12).label == "12 commits de retard")
        #expect(BuildFreshness.unknown.label == nil)
    }

    /// Release installée depuis le .dmg : la version seule, comparée à la dernière release ; un échec de la vérification
    /// (hors ligne, limite de l'API, tag mal formé) ne change rien à l'écran.
    @Test func releaseComparesItsVersionToTheLatestRelease() {
        let status = BuildStatus(info: ["CFBundleShortVersionString": "0.1.1", BuildStatus.commitInfoKey: "0123abcdef",
                                        BuildKind.infoKey: true])
        #expect(status.kind == .release)
        #expect(status.versionLine == "Wispad 0.1.1")
        #expect(status.display == .unknown)
        let recorder = Recorder()
        status.onAvailable = { recorder.available.append($0.version) }
        let newer = Self.release("0.1.2")
        status.apply(.release(newer))
        #expect(status.display == .available(newer))
        #expect(status.available == newer)
        #expect(recorder.available == [newer.version])
        for failure in [ReleaseCheckResult.unreachable, .rateLimited(retryAfter: 60), .unusable] {
            status.apply(failure)
            #expect(status.display == .available(newer))
        }
        #expect(recorder.available == [newer.version])
        status.apply(.release(Self.release("0.1.1")))
        #expect(status.display == .upToDate)
        #expect(status.available == nil)
    }

    @Test func releaseChecksTheLatestReleaseInTheBackground() async throws {
        let status = BuildStatus(info: ["CFBundleShortVersionString": "0.1.1", BuildKind.infoKey: true])
        let newer = Self.release("0.1.2")
        status.fetchLatest = { .release(newer) }
        status.start(delay: .zero)
        // La vérification part en tâche de faible priorité : sur une machine de CI chargée (les tests se partagent le
        // fil principal), 3 s ne suffisaient pas toujours. La boucle s'arrête dès que la release est vue.
        let deadline = Date().addingTimeInterval(15)
        while status.available == nil, Date() < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(status.available == newer)
    }

    /// « Rechercher une mise à jour » : la release trouvée est rendue tout de suite, puis une nouvelle recherche attend
    /// la fin de la pause, sans requête.
    @Test func manualCheckFindsTheReleaseThenWaitsForTheCooldown() async {
        let status = BuildStatus(info: ["CFBundleShortVersionString": "0.1.1", BuildKind.infoKey: true])
        let newer = Self.release("0.1.2")
        let recorder = Recorder()
        status.fetchLatest = { @MainActor in
            recorder.requests += 1
            return .release(newer)
        }
        #expect(await status.checkNow() == newer)
        #expect(status.manualPhase == .finished(.available))
        #expect(status.coolingDown)
        #expect(await status.checkNow() == nil)
        #expect(recorder.requests == 1)
    }

    /// Recherche à la main sans réponse : rien de trouvé, l'échec se dit, et la pause vaut aussi.
    @Test func manualCheckSaysWhenGitHubCannotBeReached() async {
        let status = BuildStatus(info: ["CFBundleShortVersionString": "0.1.1", BuildKind.infoKey: true])
        status.fetchLatest = { .unreachable }
        #expect(await status.checkNow() == nil)
        #expect(status.manualPhase == .finished(.failed))
        #expect(status.coolingDown)
    }

    private static func labelled(_ version: String, _ label: String) -> ReleaseInfo {
        var release = release(version)
        release.diskImage = DiskImageAsset(url: ReleaseCheck.releasesURL.appendingPathComponent("download/v\(version)/Wispad.dmg"),
                                           requirement: MacRequirement(label: label))
        return release
    }

    /// Dernière version réservée à un macOS plus récent : ce Mac se voit proposer la plus récente qu'il sait ouvrir, et
    /// la liste des versions n'est lue que dans ce cas.
    @Test func aMacIsOfferedTheNewestVersionItCanOpen() async {
        let status = BuildStatus(info: ["CFBundleShortVersionString": "1.0.0", BuildKind.infoKey: true])
        status.mac = HostMac(system: MacOSVersion(major: 14), processor: .intel)
        let recorder = Recorder()
        let reachable = Self.labelled("1.1.0", "macOS 14.0, arm64 et x86_64")
        let newest = Self.labelled("1.2.0", "macOS 26.0, arm64 et x86_64")
        status.fetchLatest = { .release(newest) }
        status.fetchHistory = { @MainActor in
            recorder.requests += 1
            return [newest, reachable, Self.release("1.0.0")]
        }
        #expect(await status.checkNow() == reachable)
        #expect(status.display == .available(reachable))
        #expect(status.outOfReach == newest)
        #expect(recorder.requests == 1)

        let recent = BuildStatus(info: ["CFBundleShortVersionString": "1.0.0", BuildKind.infoKey: true])
        recent.mac = HostMac(system: MacOSVersion(major: 26), processor: .intel)
        recent.fetchLatest = { .release(newest) }
        recent.fetchHistory = {
            Issue.record("la liste n'est pas nécessaire")
            return nil
        }
        #expect(await recent.checkNow() == newest)
        #expect(recent.outOfReach == nil)
    }

    /// Rien de plus récent pour ce Mac : la recherche à la main le dit, avec la raison ; rien n'est proposé.
    @Test func manualCheckSaysWhyTheNewestVersionIsNotForThisMac() async {
        let newest = Self.labelled("1.2.0", "macOS 26.0, arm64")
        let mine = Self.labelled("1.1.0", "macOS 14.0, arm64 et x86_64")
        for (mac, expected) in [
            (HostMac(system: MacOSVersion(major: 15), processor: .appleSilicon), MacObstacle.system(MacOSVersion(major: 26))),
            (HostMac(system: MacOSVersion(major: 26), processor: .intel), .processor),
        ] {
            let status = BuildStatus(info: ["CFBundleShortVersionString": "1.1.0", BuildKind.infoKey: true])
            status.mac = mac
            status.fetchLatest = { .release(newest) }
            status.fetchHistory = { [newest, mine] }
            #expect(await status.checkNow() == nil)
            let outcome = ManualCheckOutcome.outOfReach(newest.version, expected)
            #expect(status.manualPhase == .finished(outcome))
            #expect(outcome.message.hasPrefix("Wispad 1.2 "))
            #expect(outcome.message.contains("macOS 26") == (expected != .processor))
            #expect(status.display == .upToDate)
        }
    }

    /// Liste illisible : rien n'est proposé (surtout pas la version que ce Mac ne sait pas ouvrir), nouvel essai plus tôt.
    @Test func aVersionThisMacCannotOpenIsNeverOfferedForLackOfTheList() async {
        let status = BuildStatus(info: ["CFBundleShortVersionString": "1.0.0", BuildKind.infoKey: true])
        status.mac = HostMac(system: MacOSVersion(major: 14), processor: .intel)
        let newest = Self.labelled("1.2.0", "macOS 26.0, arm64")
        status.fetchLatest = { .release(newest) }
        status.fetchHistory = { nil }
        #expect(await status.checkNow() == nil)
        #expect(status.available == nil)
        #expect(status.manualPhase == .finished(.failed))
    }

    /// Version retirée après avoir échoué sur ce Mac : plus de rappel ni de « Mettre à jour » pour elle, une recherche à
    /// la main la retrouve, et la suivante est proposée comme d'habitude.
    @Test func aVersionThatFailedHereIsNeverOfferedAgainOnItsOwn() async {
        let status = BuildStatus(info: ["CFBundleShortVersionString": "1.0.0", BuildKind.infoKey: true])
        status.failedVersion = SemanticVersion("1.1.0")
        let recorder = Recorder()
        status.onAvailable = { recorder.available.append($0.version) }
        let failed = Self.release("1.1.0")
        status.apply(.release(failed))
        #expect(status.available == nil && status.display == .setAside(failed))
        #expect(recorder.available.isEmpty)
        #expect(BuildStatus.setAsideMessage(failed).contains("La 1.1 n'a pas démarré"))
        status.fetchLatest = { .release(failed) }
        #expect(await status.checkNow() == failed)
        #expect(status.manualPhase == .finished(.available))
        #expect(recorder.available.isEmpty)
        let next = Self.release("1.1.1")
        status.apply(.release(next))
        #expect(status.available == next)
        #expect(recorder.available == [next.version])
    }

    /// L'aide et la mise à jour partagent les métadonnées : une version absente n'est jamais inventée.
    @Test func releaseWithoutVersionDoesNotOfferAnUpdate() {
        let status = BuildStatus(info: [BuildKind.infoKey: true, BuildStatus.commitInfoKey: "0123abcdef"])
        let recorder = Recorder()
        status.onAvailable = { recorder.available.append($0.version) }
        status.apply(.release(Self.release("0.1.2")))
        #expect(status.version == nil)
        #expect(status.versionLine == "Wispad —")
        #expect(status.display == .unknown)
        #expect(status.available == nil)
        #expect(recorder.available.isEmpty)
        let query = URLComponents(url: status.bugReportURL(), resolvingAgainstBaseURL: false)?.queryItems
        #expect(query?.first(where: { $0.name == "version" })?.value == "0123abc")
    }

    /// Une installation locale sans commit gravé doit aussi découvrir une release publique plus récente.
    @Test func developmentBuildChecksForReleasesWithoutACommit() async throws {
        let status = BuildStatus(info: ["CFBundleShortVersionString": "0.1.1"])
        let recorder = Recorder()
        let later = Self.release("0.1.2")
        status.fetchLatest = {
            await MainActor.run { recorder.requests += 1 }
            return .release(later)
        }
        status.start(delay: .zero)
        let deadline = Date().addingTimeInterval(15)
        while status.available == nil, Date() < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(recorder.requests == 1)
        #expect(status.display == .available(later))
        #expect(status.available == later)
    }

    /// Un commit privé introuvable ne doit ni masquer la nouvelle version, ni déclencher sa comparaison inutile.
    @Test func developmentManualCheckOffersTheReleaseBeforeCheckingItsPrivateCommit() async {
        let status = BuildStatus(info: ["CFBundleShortVersionString": "0.6.5", BuildStatus.commitInfoKey: "0123abcdef"])
        let newer = Self.release("0.6.6")
        let recorder = Recorder()
        status.fetchLatest = { .release(newer) }
        status.fetchFreshness = { @MainActor _ in
            recorder.freshnessRequests += 1
            return .unknown
        }
        #expect(await status.checkNow() == newer)
        #expect(status.manualPhase == .finished(.available))
        #expect(status.display == .available(newer))
        #expect(recorder.freshnessRequests == 0)
        #expect(status.coolingDown)
    }

    /// La recherche de release a réussi : le seul commit inconnu ne justifie pas le voyant orange.
    @Test func developmentPrivateCommitDoesNotTurnASuccessfulReleaseCheckIntoAFailure() async {
        let status = BuildStatus(info: ["CFBundleShortVersionString": "0.6.6", BuildStatus.commitInfoKey: "0123abcdef"])
        let recorder = Recorder()
        let older = Self.release("0.6.5")
        status.fetchLatest = { .release(older) }
        status.fetchFreshness = { @MainActor _ in
            recorder.freshnessRequests += 1
            return .unknown
        }
        #expect(await status.checkNow() == nil)
        #expect(status.manualPhase == .finished(.upToDate))
        #expect(status.display == .development(.unknown))
        #expect(recorder.freshnessRequests == 1)
    }

    /// Le diagnostic de main reste disponible quand la release ne peut pas être lue.
    @Test func developmentFallsBackToItsCommitWhenTheReleaseIsUnreachable() async {
        let status = BuildStatus(info: ["CFBundleShortVersionString": "0.6.6", BuildStatus.commitInfoKey: "0123abcdef"])
        status.fetchLatest = { .unreachable }
        status.fetchFreshness = { _ in .behind(2) }
        #expect(await status.checkNow() == nil)
        #expect(status.manualPhase == .finished(.behind))
        #expect(status.display == .development(.behind(2)))
    }

    /// Une limitation de l'API arrête aussi le diagnostic secondaire et la seconde demande à la main.
    @Test func developmentRateLimitDoesNotTriggerACommitRequest() async {
        let status = BuildStatus(info: ["CFBundleShortVersionString": "0.6.6", BuildStatus.commitInfoKey: "0123abcdef"])
        let recorder = Recorder()
        status.fetchLatest = { @MainActor in
            recorder.requests += 1
            return .rateLimited(retryAfter: 600)
        }
        status.fetchFreshness = { @MainActor _ in
            recorder.freshnessRequests += 1
            return .unknown
        }
        #expect(await status.checkNow() == nil)
        #expect(status.manualPhase == .finished(.rateLimited))
        #expect(status.coolingDown)
        #expect(await status.checkNow() == nil)
        #expect(recorder.requests == 1)
        #expect(recorder.freshnessRequests == 0)
    }

    @Test func installProgressLabels() {
        #expect(UpdateInstaller.Phase.downloading(nil).detailText == "Téléchargement…")
        let downloading = UpdateInstaller.Phase.downloading(0.42).detailText
        #expect(downloading.hasPrefix("Téléchargement…") && downloading.contains("42"))
        // Le trait n'avance que dans un sens, et finit avec la relance.
        let steps: [UpdateInstaller.Phase] = [.downloading(nil), .downloading(0.5), .downloading(1), .verifying, .installing, .relaunching]
        #expect(steps.map(\.share) == steps.map(\.share).sorted() && steps.last?.share == 1)
        #expect(UpdateInstaller.Phase.failed(.signature).detailText == UpdateFailure.signature.message)
        #expect(UpdateFailure.signature.message.contains("rien n'a été installé"))
        #expect(UpdateFailure.replace.message.contains("reste en place"))
        let tooOld = UpdateFailure.unsupported(.system(MacOSVersion(major: 15, minor: 2)))
        #expect(tooOld.message.contains("macOS 15.2") && tooOld.message.contains("reste en place"))
        #expect(!tooOld.canRetry && !UpdateFailure.unsupported(.processor).canRetry && UpdateFailure.download.canRetry)
    }
}
