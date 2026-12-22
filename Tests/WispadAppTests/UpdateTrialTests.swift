import Foundation
import Testing
@testable import WispadApp
@testable import WispadCore

/// Essai d'une nouvelle version : les deux veilles exécutées pour de vrai dans un dossier temporaire, avec de faux
/// `open`, `pgrep` et `sleep` (rien ne s'ouvre sur ce Mac, rien n'attend), puis le retour à l'ancienne version sur de
/// vrais dossiers.
@Suite(.serialized)
struct UpdateTrialTests {
    // MARK: - Aide de relance

    /// La nouvelle version a lancé sa propre veille : l'aide part sans toucher à la copie de secours.
    @Test func theHelperLeavesOnceTheNewVersionWatchesItself() async throws {
        let lab = try WatchLab()
        try lab.fakeOpen(#": > "\#(lab.witness.path)""#)
        #expect(await lab.run(lab.relaunch()) == 0)
        #expect(lab.opened == ["-g \(lab.app.path) --args --updated"])
        #expect(lab.restored.isEmpty)
    }

    /// macOS refuse d'ouvrir la nouvelle version (exécutable, signature) : l'ancienne revient et se rouvre en sachant
    /// laquelle a échoué.
    @Test func theHelperRestoresAVersionMacOSRefusesToOpen() async throws {
        let lab = try WatchLab()
        try lab.fakeOpen(#"case "$*" in *--updated*) exit 1;; esac"#)
        #expect(await lab.run(lab.relaunch()) == 0)
        #expect(lab.opened == Array(repeating: "-g \(lab.app.path) --args --updated", count: 3)
                + ["-g \(lab.app.path) --args --background --reverted 9.9.9"])
        #expect(lab.restored == ["--restore \(lab.app.path)"])
    }

    /// Ouverte, puis morte avant d'avoir pu lancer sa veille (bibliothèque absente) : plus aucun Wispad, retour.
    @Test func theHelperRestoresAVersionThatDiesBeforeWatchingItself() async throws {
        let lab = try WatchLab()
        #expect(await lab.run(lab.relaunch()) == 0)
        #expect(lab.restored == ["--restore \(lab.app.path)"])
        #expect(lab.opened.last == "-g \(lab.app.path) --args --background --reverted 9.9.9")
    }

    /// Version qui tourne sans connaître l'essai (retour vers une 0.9) : jamais retirée. Elle efface elle-même la copie,
    /// ou l'aide s'en va au bout de deux minutes.
    @Test func theHelperNeverRemovesARunningVersion() async throws {
        let lab = try WatchLab()
        lab.wispadRuns = true
        #expect(await lab.run(lab.relaunch()) == 0)
        #expect(lab.restored.isEmpty && lab.opened.count == 1)
        let older = try WatchLab()
        try older.fakeOpen(#"/bin/rm -rf "\#(older.backup.path)""#)
        #expect(await older.run(older.relaunch()) == 0)
        #expect(older.restored.isEmpty && older.opened.count == 1)
    }

    /// Relance ordinaire (micro bloqué) : aucune copie de secours, rien à surveiller.
    @Test func anOrdinaryRelaunchOnlyOpensTheApp() async throws {
        let lab = try WatchLab()
        #expect(await lab.run(lab.relaunch(backup: nil)) == 0)
        #expect(lab.opened.count == 1 && lab.restored.isEmpty)
        try lab.fakeOpen("exit 1")
        #expect(await lab.run(lab.relaunch(backup: nil)) == 1)
        #expect(lab.restored.isEmpty)
    }

    // MARK: - Veille de la nouvelle version

    private func watch(_ lab: WatchLab, folder: URL? = nil) -> [String] {
        CrashWatch.arguments(pid: Int32.max, app: lab.app, guardFile: (folder ?? lab.data).appendingPathComponent("garde"))
    }

    /// Plantage, ou app figée qu'on force à quitter, pendant l'essai : l'ancienne version revient tout de suite.
    @Test func aCrashDuringTheTrialRestoresTheFormerVersion() async throws {
        let lab = try WatchLab()
        await lab.run(watch(lab), end: "")
        #expect(lab.restored == ["--restore \(lab.app.path)"])
        #expect(lab.opened == ["-g \(lab.app.path) --args --background --reverted 9.9.9"])
        #expect(lab.leftovers.isEmpty)
    }

    /// Dossier de Wispad impossible à écrire, donc aucun témoin du lancement : l'essai se surveille quand même.
    @Test func theTrialIsWatchedEvenWithoutALaunchMarker() async throws {
        let lab = try WatchLab()
        await lab.run(watch(lab, folder: lab.root.appendingPathComponent("absent")), end: "")
        #expect(lab.restored == ["--restore \(lab.app.path)"])
        #expect(lab.opened == ["-g \(lab.app.path) --args --background --reverted 9.9.9"])
    }

    /// Fermeture voulue pendant l'essai : rien n'est remis ni rouvert, l'essai reprendra au lancement suivant.
    @Test func quittingDuringTheTrialRestoresNothing() async throws {
        let lab = try WatchLab()
        await lab.run(watch(lab), end: "propre", report: true)
        #expect(lab.restored.isEmpty && lab.opened.isEmpty)
        #expect(lab.leftovers.isEmpty)
    }

    /// Hors essai, comme avant : relance une fois si macOS a écrit un rapport, jamais deux fois en deux minutes, jamais
    /// sans rapport.
    @Test func outsideATrialACrashRelaunchesOnce() async throws {
        let lab = try WatchLab(trial: false)
        await lab.run(watch(lab), end: "", report: true)
        #expect(lab.opened == ["-g \(lab.app.path) --args --background --recovered"])
        await lab.run(watch(lab), end: "", report: true)
        #expect(lab.opened.count == 1)
        let quiet = try WatchLab(trial: false)
        await quiet.run(watch(quiet), end: "")
        #expect(quiet.opened.isEmpty && quiet.restored.isEmpty)
    }

    /// Copie de secours inutilisable : la nouvelle version, seule restante, est relancée comme après tout plantage.
    @Test func aFailedRestoreFallsBackToTheOrdinaryRelaunch() async throws {
        let lab = try WatchLab()
        try lab.fakeBackup("exit 1")
        await lab.run(watch(lab), end: "", report: true)
        #expect(lab.opened == ["-g \(lab.app.path) --args --background --recovered"])
    }

    // MARK: - Retour en arrière

    /// L'ancienne version reprend sa place, celle qui a échoué est effacée et notée ; rien d'autre ne reste.
    @Test func restoringPutsTheFormerVersionBackAndNotesTheFailedOne() throws {
        let lab = try WatchLab()
        let defaults = try #require(UserDefaults(suiteName: lab.suite))
        try lab.makeApp(lab.app, version: "1.1.0")
        try lab.makeApp(lab.backup, version: "1.0.0")
        #expect(UpdateTrial.isOpen(for: lab.app))
        #expect(UpdateTrial.restore(lab.backup, to: lab.app, defaults: defaults, isIntact: { _ in true }, lock: { {} }) == "1.1.0")
        #expect(UpdateTools.bundleVersion(lab.app) == "1.0.0")
        #expect(lab.apps == ["Wispad.app"])
        #expect(UpdateTrial.failedVersion(defaults: defaults) == SemanticVersion("1.1.0"))
        // Réessayée à la main et réussie : de nouveau comme les autres.
        UpdateTrial.forgetFailure(of: "1.0.0", defaults: defaults)
        #expect(UpdateTrial.failedVersion(defaults: defaults) != nil)
        UpdateTrial.forgetFailure(of: "1.1.0", defaults: defaults)
        #expect(UpdateTrial.failedVersion(defaults: defaults) == nil)
    }

    /// Nouvelle version disparue de sa place (effacée à moitié, à la main) : l'ancienne y revient quand même.
    @Test func restoringWorksWithoutTheFailedVersion() throws {
        let lab = try WatchLab()
        let defaults = try #require(UserDefaults(suiteName: lab.suite))
        try FileManager.default.removeItem(at: lab.app)
        try lab.makeApp(lab.backup, version: "1.0.0")
        #expect(UpdateTrial.restore(lab.backup, to: lab.app, defaults: defaults, isIntact: { _ in true }, lock: { {} }) == "")
        #expect(UpdateTools.bundleVersion(lab.app) == "1.0.0")
        #expect(UpdateTrial.failedVersion(defaults: defaults) == nil)
    }

    /// Copie abîmée, autre Wispad en train d'installer, ou paquet qui n'est pas la copie de secours de cette app : rien
    /// ne bouge.
    @Test func restoringRefusesAnythingButAnIntactBackup() throws {
        let lab = try WatchLab()
        let defaults = try #require(UserDefaults(suiteName: lab.suite))
        try lab.makeApp(lab.app, version: "1.1.0")
        try lab.makeApp(lab.backup, version: "1.0.0")
        let other = lab.root.appendingPathComponent("Autre.app", isDirectory: true)
        try lab.makeApp(other, version: "1.0.0")
        #expect(UpdateTrial.restore(lab.backup, to: lab.app, defaults: defaults, isIntact: { _ in false }, lock: { {} }) == nil)
        #expect(UpdateTrial.restore(lab.backup, to: lab.app, defaults: defaults, isIntact: { _ in true }, lock: { nil }) == nil)
        #expect(UpdateTrial.restore(other, to: lab.app, defaults: defaults, isIntact: { _ in true }, lock: { {} }) == nil)
        #expect(UpdateTrial.restore(lab.backup, to: other, defaults: defaults, isIntact: { _ in true }, lock: { {} }) == nil)
        #expect(UpdateTools.bundleVersion(lab.app) == "1.1.0" && UpdateTools.bundleVersion(lab.backup) == "1.0.0")
        #expect(UpdateTrial.failedVersion(defaults: defaults) == nil)
    }

    @Test func onlyTheRestoreCommandIsHandledBeforeTheLaunch() {
        #expect(UpdateTrial.run(["Wispad"]) == nil)
        #expect(UpdateTrial.run(["Wispad", "--background", "--reverted", "1.1.0"]) == nil)
        // Ce processus de test n'est la copie de secours de rien.
        #expect(UpdateTrial.run(["Wispad", "--restore", "/Applications/Rien.app"]) == 1)
    }

    @Test func theFormerVersionKnowsWhichOneFailed() {
        #expect(UpdateTrial.revertedVersion(in: ["Wispad", "--background", "--reverted", "1.1.0"]) == "1.1.0")
        #expect(UpdateTrial.revertedVersion(in: ["Wispad", "--background", "--reverted", ""]) == "")
        #expect(UpdateTrial.revertedVersion(in: ["Wispad", "--reverted"]) == "")
        #expect(UpdateTrial.revertedVersion(in: ["Wispad", "--background"]) == nil)
        #expect(UpdateTrial.revertedMessage(failed: "1.1.0", installed: "1.0.0").contains("1.1.0"))
        #expect(UpdateTrial.revertedMessage(failed: "", installed: "1.0.0").contains("1.0.0"))
    }
}

/// Dossier où une veille tourne pour de vrai : ses outils y sont faux et notent ce qu'ils reçoivent.
private final class WatchLab {
    let root: URL
    let app: URL
    let backup: URL
    let witness: URL
    /// Dossier de Wispad : la veille y garde ses témoins.
    let data: URL
    let suite = "wispad.tests.essai.\(UUID().uuidString)"

    init(trial: Bool = true) throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("wispad-essai-\(UUID().uuidString)", isDirectory: true)
        app = root.appendingPathComponent("Wispad.app", isDirectory: true)
        backup = UpdateInstallRules.backupURL(for: app)
        witness = root.appendingPathComponent("temoin")
        data = root.appendingPathComponent("donnees", isDirectory: true)
        for folder in ["outils", "donnees", "temporaire", "Library/Logs/DiagnosticReports", "Wispad.app"] {
            try FileManager.default.createDirectory(at: root.appendingPathComponent(folder), withIntermediateDirectories: true)
        }
        try fakeOpen("")
        try tool("pgrep", #"[ -e "\#(root.path)/en-marche" ]"#)
        if trial { try fakeBackup("echo 9.9.9") }
    }

    deinit {
        try? FileManager.default.removeItem(at: root)
        UserDefaults.standard.removePersistentDomain(forName: suite)
    }

    var wispadRuns = false {
        didSet {
            let flag = root.appendingPathComponent("en-marche")
            if wispadRuns { FileManager.default.createFile(atPath: flag.path, contents: nil) } else { try? FileManager.default.removeItem(at: flag) }
        }
    }

    func fakeOpen(_ body: String) throws { try tool("open", "echo \"$*\" >> \"\(root.path)/ouvertures\"\n" + body) }

    /// Ancienne version : son exécutable note comment il est appelé.
    func fakeBackup(_ body: String) throws {
        let programs = backup.appendingPathComponent("Contents/MacOS", isDirectory: true)
        try FileManager.default.createDirectory(at: programs, withIntermediateDirectories: true)
        try executable(programs.appendingPathComponent("Wispad"), "echo \"$*\" >> \"\(root.path)/retours\"\n" + body)
    }

    func makeApp(_ bundle: URL, version: String) throws {
        let contents = bundle.appendingPathComponent("Contents", isDirectory: true)
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: ["CFBundleShortVersionString": version], format: .xml, options: 0)
            .write(to: contents.appendingPathComponent("Info.plist"))
    }

    var opened: [String] { lines("ouvertures") }
    var restored: [String] { lines("retours") }
    /// Ce que la veille aurait laissé dans le dossier temporaire.
    var leftovers: [String] { names(root.appendingPathComponent("temporaire")) }
    /// Paquets .app du dossier, cachés compris.
    var apps: [String] { names(root).filter { $0.hasSuffix(".app") } }

    func relaunch(backup: URL?) -> [String] {
        UpdateTools.relaunchCommand(pid: Int32.max, app: app, arguments: ["--updated"], backup: backup, witness: witness)
    }

    func relaunch() -> [String] { relaunch(backup: backup) }

    /// Lance la veille jusqu'à sa fin. `end` : ce que Wispad écrit en se fermant (vide : il plante) ; `report` : macOS
    /// écrit un rapport de plantage après le départ de la veille.
    @discardableResult
    func run(_ command: [String], end: String = "", report: Bool = false) async -> Int32 {
        var script = command[1].replacingOccurrences(of: "/bin/sleep", with: "/usr/bin/true")
        for name in ["/usr/bin/open", "/usr/bin/pgrep"] {
            script = script.replacingOccurrences(of: name, with: tools.appendingPathComponent(URL(fileURLWithPath: name).lastPathComponent).path)
        }
        let arguments = [command[0], script] + command.dropFirst(2)
        let marker = data.appendingPathComponent(".veille")
        try? FileManager.default.removeItem(at: marker)
        let reports = root.appendingPathComponent("Library/Logs/DiagnosticReports")
        let environment = ProcessInfo.processInfo.environment
            .merging(["HOME": root.path, "TMPDIR": root.appendingPathComponent("temporaire").path]) { $1 }
        return await BlockingQueue.run(label: "wispad.tests.veille") { () -> Int32 in
            let process = Process()
            let input = Pipe()
            process.executableURL = URL(fileURLWithPath: "/bin/sh")
            process.arguments = Array(arguments)
            process.environment = environment
            process.standardInput = input
            process.standardError = FileHandle.nullDevice
            guard (try? process.run()) != nil else { return -1 }
            try? input.fileHandleForReading.close()
            if report {
                // La veille prend l'heure avant d'attendre : un rapport plus ancien ne compte pas.
                let deadline = Date().addingTimeInterval(20)
                while !FileManager.default.fileExists(atPath: marker.path), Date() < deadline { usleep(5_000) }
                usleep(20_000)
                try? Data().write(to: reports.appendingPathComponent("Wispad-\(UUID().uuidString).ips"))
            }
            input.fileHandleForWriting.write(Data(end.utf8))
            try? input.fileHandleForWriting.close()
            process.waitUntilExit()
            return process.terminationStatus
        }
    }

    private var tools: URL { root.appendingPathComponent("outils", isDirectory: true) }

    private func tool(_ name: String, _ body: String) throws { try executable(tools.appendingPathComponent(name), body) }

    private func executable(_ url: URL, _ body: String) throws {
        try ("#!/bin/sh\n" + body + "\n").write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
    }

    private func lines(_ name: String) -> [String] {
        let text = (try? String(contentsOf: root.appendingPathComponent(name), encoding: .utf8)) ?? ""
        return text.split(separator: "\n").map(String.init)
    }

    private func names(_ folder: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted()
    }
}
