import Foundation
import Testing

/// `scripts/release-checks.sh` exécuté pour de vrai, avec de faux `gh`, `codesign`, `lipo`, `xcrun`, `spctl` et
/// `hdiutil` : rien n'est publié, signé ni monté.
struct ReleaseChecksTests {
    private static let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    private static let team = "EQUIPE"
    private static let engine = "Contents/Frameworks/Moteur.framework/Versions/A/Moteur"

    private struct Outcome {
        var status: Int32
        var output: String
    }

    /// Un disque inventé et ses faux outils, réglés par variables d'environnement.
    private final class Bench {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("wispad-publication-" + UUID().uuidString)
        var environment: [String: String] = [:]
        var image: URL { directory.appendingPathComponent("disque") }
        var app: URL { image.appendingPathComponent("Wispad.app") }

        init(version: String = "1.2.3", release: Bool = true, language: String = "en") throws {
            let files = FileManager.default
            for folder in ["outils", "disque/Wispad.app/Contents/MacOS",
                           "disque/Wispad.app/" + (ReleaseChecksTests.engine as NSString).deletingLastPathComponent] {
                try files.createDirectory(at: directory.appendingPathComponent(folder), withIntermediateDirectories: true)
            }
            try files.createSymbolicLink(atPath: image.appendingPathComponent("Applications").path, withDestinationPath: "/Applications")
            try tool("Wispad", in: app.appendingPathComponent("Contents/MacOS"), "[ \"$1\" = --version ] && echo \"${DEMARRE-\(version)}\"")
            try Data("moteur".utf8).write(to: app.appendingPathComponent(ReleaseChecksTests.engine))
            try Data("texte".utf8).write(to: app.appendingPathComponent("Contents/lisez-moi.txt"))
            var plist: [String: Any] = ["CFBundleShortVersionString": version, "CFBundleDevelopmentRegion": language]
            if release { plist["WispadRelease"] = true }
            try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
                .write(to: app.appendingPathComponent("Contents/Info.plist"))

            let tools = directory.appendingPathComponent("outils")
            try tool("gh", in: tools, "printf '%s' \"$GITHUB\"; exit \"${GITHUB_CODE:-0}\"")
            // Seuls les deux binaires en sont ; le moteur peut différer de l'app.
            try tool("lipo", in: tools, """
                case "$2" in */Moteur) echo "${MOTEUR_ARCHS-arm64}";; */Wispad) echo arm64;; *) exit 1;; esac
                """)
            try tool("codesign", in: tools, """
                [ "$1" = -dvv ] || exit "${SIGNATURE:-0}"
                manque=; case "$2" in */Moteur) manque="$MOTEUR_SANS";; esac
                printf '%s\\n' "Identifier=essai" "CodeDirectory flags=0x10000(runtime)" "Authority=Developer ID Application: Essai" \\
                  "Timestamp=1 janv. 2027 à 10:00:00" "TeamIdentifier=\(ReleaseChecksTests.team)" | grep -v "^${manque:-aucun}" >&2
                """)
            try tool("xcrun", in: tools, "[ \"$1\" = assetutil ] && { printf '%s' \"$CATALOGUE\"; exit; }; exit \"${TICKET:-0}\"")
            try tool("nm", in: tools, "printf '%s\\n' $SYMBOLES")
            try tool("spctl", in: tools, "exit \"${GATEKEEPER:-0}\"")
            try tool("hdiutil", in: tools, """
                echo "$1" >> "$BANC/montages"
                for dernier; do :; done
                if [ "$1" = attach ]; then
                  while [ "$1" != -mountpoint ]; do shift; done
                  cp -R "$BANC/disque/." "$2"
                else
                  find "$dernier" -mindepth 1 -delete
                fi
                """)
        }

        deinit { try? FileManager.default.removeItem(at: directory) }

        private func tool(_ name: String, in folder: URL, _ body: String) throws {
            let file = folder.appendingPathComponent(name)
            try Data("#!/bin/sh\n\(body)\n".utf8).write(to: file)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
        }

        /// Montages et démontages demandés, dans l'ordre.
        var mounts: [String] {
            let text = (try? String(contentsOf: directory.appendingPathComponent("montages"), encoding: .utf8)) ?? ""
            return text.split(separator: "\n").map(String.init)
        }

        func run(_ command: String) throws -> Outcome {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/zsh")
            // Comme release.sh : tout contrôle raté arrête le script.
            process.arguments = ["-f", "-c", "set -euo pipefail; source scripts/release-checks.sh; gatekeeper_pause=0; \(command); print suite"]
            process.currentDirectoryURL = ReleaseChecksTests.root
            process.environment = environment.merging([
                "PATH": directory.appendingPathComponent("outils").path + ":/usr/bin:/bin:/usr/sbin:/sbin",
                "BANC": directory.path, "TMPDIR": directory.path,
            ]) { mine, _ in mine }
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = pipe
            try process.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return Outcome(status: process.terminationStatus, output: String(decoding: data, as: UTF8.self))
        }
    }

    /// Une release partait d'un commit dont les tests échouaient encore, ou n'avaient pas fini.
    @Test(arguments: [
        (#"[{"conclusion":"success"}]"#, "suite"),
        (#"[{"conclusion":"failure"}]"#, "(failure)"),
        (#"[{"conclusion":"cancelled"}]"#, "(cancelled)"),
        (#"[{"conclusion":""}]"#, "(en cours)"),
        ("[]", "(absente)"),
        ("", "(absente)"),
    ])
    func onlyACommitWithGreenChecksIsPublished(answer: String, expected: String) throws {
        let bench = try Bench()
        bench.environment["GITHUB"] = answer
        let outcome = try bench.run("require_green_ci 0123456789abcdef")
        #expect(outcome.output.contains(expected), "\(outcome.output)")
        #expect((outcome.status == 0) == (expected == "suite"))
    }

    @Test func anUnreadableAnswerFromGitHubStopsTheRelease() throws {
        let bench = try Bench()
        bench.environment = ["GITHUB": #"[{"conclusion":"success"}]"#, "GITHUB_CODE": "4"]
        #expect(try bench.run("require_green_ci 0123456789abcdef").status == 1)
    }

    /// Le moteur de voix embarqué est livré sans signature d'équipe : oublié, il empêcherait l'app de s'ouvrir alors
    /// que l'app elle-même est bien signée.
    @Test(arguments: [
        ("TeamIdentifier", "équipe"), ("Authority", "Developer ID"), ("CodeDirectory", "runtime"), ("Timestamp", "horodatage"),
    ])
    func theEmbeddedEngineIsCheckedLikeTheApp(missing: String, reason: String) throws {
        let bench = try Bench()
        let check = "require_release_code '\(bench.app.path)' \(Self.team)"
        #expect(try bench.run(check).status == 0)

        bench.environment["MOTEUR_SANS"] = missing
        let outcome = try bench.run(check)
        #expect(outcome.status == 1)
        #expect(outcome.output.contains(Self.engine) && outcome.output.contains(reason), "\(outcome.output)")
        #expect(!outcome.output.contains("suite"))
    }

    @Test(arguments: ["x86_64", "x86_64 arm64", "arm64e"])
    func everyBinaryIsForAppleSiliconOnly(archs: String) throws {
        let bench = try Bench()
        bench.environment["MOTEUR_ARCHS"] = archs
        let outcome = try bench.run("require_release_code '\(bench.app.path)' \(Self.team)")
        #expect(outcome.status == 1)
        #expect(outcome.output.contains("arm64 seul attendu (\(archs))"))
    }

    @Test func theDiskImageIsReadBackThenUnmounted() throws {
        let bench = try Bench()
        let outcome = try bench.run("require_disk_image Wispad.dmg 1.2.3 \(Self.team)")
        #expect(outcome.status == 0, "\(outcome.output)")
        #expect(bench.mounts == ["attach", "detach"])
    }

    /// Chaque défaut du disque arrête la publication, et le disque est toujours démonté.
    @Test(arguments: [
        (["SIGNATURE": "1"], "signature"),
        (["MOTEUR_SANS": "TeamIdentifier"], "équipe"),
        (["GATEKEEPER": "3"], "refuserait"),
        (["DEMARRE": ""], "ne démarre pas"),
        (["DEMARRE": "1.2.2"], "ne démarre pas"),
    ])
    func aFaultyDiskImageIsNeverPublished(settings: [String: String], reason: String) throws {
        let bench = try Bench()
        bench.environment = settings
        let outcome = try bench.run("require_disk_image Wispad.dmg 1.2.3 \(Self.team)")
        #expect(outcome.status == 1)
        #expect(outcome.output.contains(reason), "\(outcome.output)")
        #expect(bench.mounts == ["attach", "detach"])
    }

    @Test func theDiskImageHoldsTheRightRelease() throws {
        let other = try Bench(version: "1.2.2")
        #expect(try other.run("require_disk_image Wispad.dmg 1.2.3 \(Self.team)").output.contains("n'est pas la 1.2.3"))
        let unmarked = try Bench(release: false)
        #expect(try unmarked.run("require_disk_image Wispad.dmg 1.2.3 \(Self.team)").output.contains("WispadRelease"))
        let unstapled = try Bench()
        unstapled.environment["TICKET"] = "65"
        #expect(try unstapled.run("require_disk_image Wispad.dmg 1.2.3 \(Self.team)").output.contains("ticket"))
        #expect(unstapled.mounts.isEmpty)
    }

    /// Répétition sans compte Apple (équipe « - ») : le disque est relu et démarré, sans rien demander à Apple.
    @Test func aLocallySignedDiskImageIsReadBackWithoutApple() throws {
        let bench = try Bench()
        bench.environment = ["TICKET": "65", "GATEKEEPER": "3", "MOTEUR_SANS": "TeamIdentifier"]
        let outcome = try bench.run("require_disk_image Wispad.dmg 1.2.3 -")
        #expect(outcome.status == 0, "\(outcome.output)")
        bench.environment["MOTEUR_ARCHS"] = "x86_64 arm64"
        #expect(try bench.run("require_disk_image Wispad.dmg 1.2.3 -").output.contains("arm64 seul attendu"))
        bench.environment = ["DEMARRE": ""]
        #expect(try bench.run("require_disk_image Wispad.dmg 1.2.3 -").output.contains("ne démarre pas"))
    }

    /// La liste des outils de développement vient des sources, et un binaire sans symboles ne passe pas pour propre.
    @Test func noDevelopmentToolIsReleased() throws {
        let bench = try Bench()
        let types = try bench.run("development_types").output.split(separator: "\n").map(String.init)
        #expect(types.contains("DevTools") && types.contains("InsertionSelfTest"))
        #expect(!types.contains("AppModel") && !types.contains("WindowTextProbe"))

        let check = "require_no_development_tools Wispad"
        bench.environment["SYMBOLES"] = "_$s6Wispad8AppModelCMa _$s6Wispad15WindowTextProbeOMa"
        #expect(try bench.run(check).status == 0)
        bench.environment["SYMBOLES"] = "_$s6Wispad8AppModelCMa _$s6Wispad8DevToolsOMa"
        let tool = try bench.run(check)
        #expect(tool.status == 1 && tool.output.contains("8DevTools"), "\(tool.output)")
        bench.environment["SYMBOLES"] = ""
        #expect(try bench.run(check).output.contains("illisibles"))
    }

    /// Un Xcode qui ne tirerait plus d'AppIcon.icon les images de macOS 14 et 15 y laisserait une icône vide ; sans l'une
    /// des deux tables, un Mac lirait la mauvaise langue ; sans les licences, l'app n'aurait pas le droit d'être distribuée.
    @Test func everyMacFindsItsIconItsLanguageAndTheLicenses() throws {
        let bench = try Bench()
        let resources = bench.app.appendingPathComponent("Contents/Resources")
        let check = "require_app_resources '\(bench.app.path)'"
        let both = #""AssetType" : "Icon Image", "AssetType" : "IconImageStack""#
        bench.environment["CATALOGUE"] = both
        for (file, reason) in [("AppIcon.icns", "AppIcon.icns"), ("fr.lproj/Localizable.strings", "« fr »"),
                               ("en.lproj/Localizable.strings", "« en »"), ("THIRD-PARTY-NOTICES.md", "licences")] {
            #expect(try bench.run(check).output.contains(reason))
            let url = resources.appendingPathComponent(file)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("contenu".utf8).write(to: url)
        }
        #expect(try bench.run(check).status == 0)
        // Xcode remplace la langue par défaut d'Info.plist par celle du code : seul le paquet compilé fait foi.
        let french = try Bench(language: "fr")
        try FileManager.default.copyItem(at: resources, to: french.app.appendingPathComponent("Contents/Resources"))
        french.environment["CATALOGUE"] = both
        #expect(try french.run("require_app_resources '\(french.app.path)'").output.contains("langue par défaut"))
        bench.environment["CATALOGUE"] = both.replacingOccurrences(of: "Icon Image\"", with: "Autre\"")
        #expect(try bench.run(check).output.contains("macOS 14"))
        bench.environment["CATALOGUE"] = both.replacingOccurrences(of: "IconImageStack", with: "Autre")
        #expect(try bench.run(check).output.contains("macOS 26"))
    }

    /// Les versions publiées jusqu'à la 0.9.11 donnaient le nom du compte de qui les compilait.
    @Test func noPersonalPathIsReleased() throws {
        let bench = try Bench()
        bench.environment["HOME"] = "/dossier/personnel"
        let check = "require_no_home_folder '\(bench.app.path)'"
        #expect(try bench.run(check).status == 0)
        try Data("\0objet /dossier/personnel/projet/Fichier.o\0".utf8).write(to: bench.app.appendingPathComponent(Self.engine))
        let outcome = try bench.run(check)
        #expect(outcome.status == 1 && outcome.output.contains(Self.engine), "\(outcome.output)")
    }

    @Test func gitHubAnnouncesTheDigestThatWasChecked() throws {
        let bench = try Bench()
        bench.environment["GITHUB"] = "sha256:abc"
        #expect(try bench.run("require_published_digest v1.2.3 abc").status == 0)
        #expect(try bench.run("require_published_digest v1.2.3 abd").status == 1)
        bench.environment["GITHUB"] = ""
        #expect(try bench.run("require_published_digest v1.2.3 abc").output.contains("(aucune)"))
    }

    /// release.sh appelle chaque contrôle, au bon moment : la CI avant de compiler, les symboles avant de les retirer, le
    /// disque avant de publier.
    @Test func theReleaseScriptRunsEveryCheckInOrder() throws {
        let script = try String(contentsOf: Self.root.appendingPathComponent("scripts/release.sh"), encoding: .utf8)
        let steps = ["source scripts/release-checks.sh", "\n  require_green_ci ", "\n  require_publishable\n", "\nxcodebuild ",
                     "\nrequire_no_development_tools ", "\nrequire_app_resources ", "\n  strip -rSTx ", "\nrequire_no_home_folder ",
                     "\"$app\"/Contents/Frameworks/*", "--entitlements \"$entitlements\"", "\nrequire_release_code ",
                     "notarytool submit", "stapler staple",
                     "\nrequire_disk_image ", "\ngh release create ", "\nrequire_published_digest "]
        let positions = steps.map { script.range(of: $0)?.lowerBound }
        #expect(!positions.contains(nil), "étape absente : \(zip(steps, positions).filter { $0.1 == nil }.map(\.0))")
        #expect(positions.compactMap { $0 } == positions.compactMap { $0 }.sorted())
    }

    /// La vérification de chaque pull request fait les mêmes contrôles : aucun défaut ne se découvre le jour de la release.
    @Test func everyPullRequestRunsTheSameChecks() throws {
        let script = try String(contentsOf: Self.root.appendingPathComponent("scripts/check.sh"), encoding: .utf8)
        for step in ["source scripts/release-checks.sh", "require_no_development_tools ", "require_app_resources "] {
            #expect(script.contains(step), "contrôle absent : \(step)")
        }
        // Une seule liste des outils de développement, lue dans les sources.
        for name in ["check.sh", "release.sh", "release-checks.sh"] {
            let text = try String(contentsOf: Self.root.appendingPathComponent("scripts/\(name)"), encoding: .utf8)
            #expect(!text.contains("DevTools"), "\(name) recopie la liste")
        }
    }

    /// Un plantage du compilateur se lit dans le journal des tests, sans les listes numérotées de leurs textes.
    @Test func aCompilerCrashIsNotMistakenForAList() throws {
        let bench = try Bench()
        let log = bench.directory.appendingPathComponent("journal")
        try Data("1. Du pain\n2. Du lait\n".utf8).write(to: log)
        #expect(try bench.run("compiler_crash \(log.path)").output == "suite\n")
        try Data("Stack dump:\n1.\tApple Swift version 6.3\n3.\tWhile type-checking 'essai'\n1. Du pain\n".utf8).write(to: log)
        #expect(try bench.run("compiler_crash \(log.path)").output
            == "Stack dump:\n1.\tApple Swift version 6.3\n3.\tWhile type-checking 'essai'\nsuite\n")
    }

    /// Le script lance le binaire du disque : `--version` passe avant tout, sinon c'est l'app entière qui s'ouvrirait.
    @Test func theVersionArgumentOpensNothing() throws {
        let main = try String(contentsOf: Self.root.appendingPathComponent("Sources/Wispad/App/AppMain.swift"), encoding: .utf8)
        let first = try #require(main.range(of: "contains(\"--version\")")?.lowerBound)
        for other in ["UpdateTrial.run", "DevTools.handle", "CrashWatch.start", "NSApplication.shared"] {
            #expect(try #require(main.range(of: other)?.lowerBound) > first, "\(other)")
        }
    }
}
