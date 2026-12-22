import Foundation
import Testing
@testable import WispadApp
@testable import WispadCore

/// Rangement dans Applications, sur de vrais dossiers temporaires. Signature, fermeture et réouverture sont simulées :
/// rien ne s'ouvre ni ne se ferme sur ce Mac.
@MainActor
struct AppMoverTests {
    @Test func fromItsDiskImageWispadMovesThenReopens() async throws {
        let lab = try MoveLab()
        let mover = lab.mover()
        #expect(mover.destination == lab.applications)
        await mover.move(arguments: ["--section", "home"], beforeQuit: { lab.steps.append("fenêtres") })
        #expect(UpdateTools.bundleVersion(lab.target) == "1.0.0")
        #expect(lab.names(lab.applications) == ["Wispad.app"])
        #expect(lab.steps == ["quitter les autres", "rouvrir Applications/Wispad.app --moved --section home", "fenêtres", "fermeture", "arrêt forcé"])
        // Gardée, la quarantaine ferait ouvrir la copie depuis un dossier protégé. L'original n'est pas touché.
        #expect(lab.quarantined(lab.source) == 3 && lab.quarantined(lab.target) == 0)
    }

    /// Compte standard, dossier Applications du compte encore absent : il est créé.
    @Test func aStandardAccountGetsItsOwnFolder() async throws {
        let lab = try MoveLab()
        lab.administrator = false
        let mover = lab.mover()
        #expect(mover.destination == lab.account)
        await mover.move()
        #expect(UpdateTools.bundleVersion(lab.account.appendingPathComponent("Wispad.app")) == "1.0.0")
        #expect(lab.names(lab.applications).isEmpty)
    }

    @Test func anOlderVersionIsReplacedAndANewerOneOpensInstead() async throws {
        let older = try MoveLab(installed: "0.9.11")
        await older.mover().move()
        #expect(UpdateTools.bundleVersion(older.target) == "1.0.0" && older.names(older.applications) == ["Wispad.app"])
        for installed in ["1.0.0", "1.0.1"] {
            let lab = try MoveLab(installed: installed)
            try lab.quarantine(lab.target)
            await lab.mover().move()
            #expect(UpdateTools.bundleVersion(lab.target) == installed)
            // Gardée, macOS refusait de la rouvrir et Wispad disparaissait.
            #expect(lab.quarantined(lab.target) == 0)
            // Peut-être déjà ouvert : il vient devant, sans quitter.
            #expect(lab.steps == ["rouvrir Applications/Wispad.app --moved", "fermeture", "arrêt forcé"])
        }
    }

    /// Chaque empêchement a sa raison, et laisse Applications comme avant.
    @Test func nothingChangesWhenItCannotMove() async throws {
        let cases: [(AppMoveFailure, (inout UpdateSystem) -> Void)] = [
            (.busy, { $0.lock = { nil } }),
            (.occupied, { $0.verify = { _, _ in false } }),
            (.otherOpen, { $0.quitOthers = { false } }),
            (.copy, { $0.copy = { _, _ in throw UpdateFailure.copy } }),
            (.signature, { $0.verify = { url, _ in !url.lastPathComponent.hasPrefix(".") } }),
            (.copy, { $0.swap = { _, _ in throw UpdateFailure.replace } }),
        ]
        for (reason, sabotage) in cases {
            let lab = try MoveLab(installed: "0.9.11")
            let mover = lab.mover()
            sabotage(&mover.system)
            await mover.move()
            #expect(mover.failure == reason && !mover.isMoving, "\(reason)")
            #expect(UpdateTools.bundleVersion(lab.target) == "0.9.11", "\(reason)")
            #expect(lab.names(lab.applications) == ["Wispad.app"], "\(reason)")
            #expect(!lab.steps.contains("fermeture"), "\(reason)")
        }
        #expect(Set(cases.map(\.0.message)).count == 5)
    }

    @Test func onlyAMisplacedReleaseIsMoved() async throws {
        let lab = try MoveLab()
        #expect(lab.mover(kind: .development).destination == nil)
        let unsigned = lab.mover()
        unsigned.system.teamID = { nil }
        #expect(unsigned.destination == nil)
        let placed = lab.mover()
        placed.system.appURL = { lab.target }
        placed.system.isReadOnlyVolume = { _ in false }
        #expect(placed.destination == nil)
        await placed.move()
        #expect(lab.steps.isEmpty)
    }

    /// La fenêtre de mise à jour dit la cause, puis le moyen d'en sortir : se ranger, sinon la page de la release.
    @Test func theUpdateWindowTellsTheCauseAndTheWayOut() {
        let places: [AppLocation.Place] = [.translocated, .diskImage, .applications, .elsewhere]
        let notes = places.map { UpdateInstallObstacle.location($0).note(movable: true) }
        #expect(Set(notes).count == places.count)
        #expect(notes.allSatisfy { $0.contains("relance") && !$0.contains("page de la release") })
        #expect(places.allSatisfy { UpdateInstallObstacle.location($0).note(movable: false).contains("page de la release") })
    }

    /// Aide de réouverture, lancée pour de vrai avec un faux `open` : chemin et arguments n'y sont jamais du code.
    @Test func theReopeningHelperTreatsNamesAsData() async throws {
        let lab = try MoveLab()
        let app = lab.root.appendingPathComponent("A \"; touch injecté; $(touch injecté).app")
        let fake = lab.root.appendingPathComponent("open"), log = lab.root.appendingPathComponent("ouvertures")
        try "#!/bin/sh\nprintf '%s\\n' \"$@\" > \"\(log.path)\"\n".write(to: fake, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fake.path)
        var command = UpdateTools.reopenCommand(pid: Int32.max, app: app, arguments: ["--moved", "$(touch injecté)"])
        command[1] = command[1].replacingOccurrences(of: "/usr/bin/open", with: "\"\(fake.path)\"")
        #expect(await UpdateTools.run("/bin/sh", command).status == 0)
        #expect(try String(contentsOf: log, encoding: .utf8) == "\(app.path)\n--args\n--moved\n$(touch injecté)\n")
    }
}

/// Un Wispad 1.0.0 en quarantaine sur son disque, et des dossiers Applications vides ou déjà occupés.
@MainActor
private final class MoveLab {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("wispad-rangement-\(UUID().uuidString)", isDirectory: true)
    var source: URL { root.appendingPathComponent("Disque/Wispad.app", isDirectory: true) }
    var applications: URL { root.appendingPathComponent("Applications", isDirectory: true) }
    var account: URL { root.appendingPathComponent("Compte/Applications", isDirectory: true) }
    var target: URL { applications.appendingPathComponent("Wispad.app", isDirectory: true) }
    var administrator = true
    var steps: [String] = []

    init(installed: String? = nil) throws {
        try FileManager.default.createDirectory(at: applications, withIntermediateDirectories: true)
        try makeApp(source, version: "1.0.0")
        try quarantine(source)
        if let installed { try makeApp(target, version: installed) }
    }

    deinit { try? FileManager.default.removeItem(at: root) }

    func mover(kind: BuildKind = .release) -> AppMover {
        let mover = AppMover(kind: kind)
        let source = source, applications = applications, administrator = administrator
        mover.system.appURL = { source }
        mover.system.teamID = { "ABCDE12345" }
        mover.system.applications = applications
        mover.system.userApplications = account
        mover.system.isReadOnlyVolume = { _ in true }
        mover.system.isWritable = { administrator || $0 != applications }
        mover.system.verify = { _, _ in true }
        mover.system.lock = { {} }
        mover.system.quitOthers = { self.steps.append("quitter les autres"); return true }
        mover.system.reopen = { app, arguments in
            let place = app.deletingLastPathComponent().lastPathComponent + "/" + app.lastPathComponent
            self.steps.append((["rouvrir", place] + arguments).joined(separator: " "))
            return true
        }
        mover.system.terminate = { self.steps.append("fermeture") }
        mover.system.forceQuit = { self.steps.append("arrêt forcé") }
        return mover
    }

    func quarantine(_ app: URL) throws {
        for item in [app, app.appendingPathComponent("Contents/Info.plist"), app.appendingPathComponent("Contents/MacOS/Wispad")] {
            try #require(setxattr(item.path, "com.apple.quarantine", "0083;00000000;Essai;", 20, 0, 0) == 0)
        }
    }

    func names(_ folder: URL) -> [String] { ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted() }

    func quarantined(_ app: URL) -> Int {
        let content = FileManager.default.enumerator(at: app, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? []
        return ([app] + content).filter { getxattr($0.path, "com.apple.quarantine", nil, 0, 0, 0) > 0 }.count
    }

    private func makeApp(_ bundle: URL, version: String) throws {
        let programs = bundle.appendingPathComponent("Contents/MacOS", isDirectory: true)
        try FileManager.default.createDirectory(at: programs, withIntermediateDirectories: true)
        try Data("essai".utf8).write(to: programs.appendingPathComponent("Wispad"))
        try PropertyListSerialization.data(fromPropertyList: ["CFBundleShortVersionString": version], format: .xml, options: 0)
            .write(to: bundle.appendingPathComponent("Contents/Info.plist"))
    }
}
