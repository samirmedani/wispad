import Foundation
import Testing

/// `scripts/release.sh` joué du début à la fin dans un dossier temporaire, avec de faux outils de compilation, de
/// signature, de notarisation et de publication : rien n'est compilé, signé ni publié.
struct ReleaseRehearsalTests {
    private static let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    private static let account = [
        "WISPAD_SIGNING_IDENTITY": "Certificat d'essai", "WISPAD_TEAM_ID": "ABCDE12345",
        "WISPAD_NOTARY_KEY": "project.yml", "WISPAD_NOTARY_KEY_ID": "essai", "WISPAD_NOTARY_ISSUER": "essai",
    ]

    private final class Workshop {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("wispad-repetition-" + UUID().uuidString)

        init() throws {
            let files = FileManager.default
            for folder in ["scripts", "Sources/Wispad", "outils"] {
                try files.createDirectory(at: directory.appendingPathComponent(folder), withIntermediateDirectories: true)
            }
            for file in ["scripts/release.sh", "scripts/release-checks.sh", "project.yml", "Sources/Wispad/Wispad.entitlements"] {
                try files.copyItem(at: ReleaseRehearsalTests.root.appendingPathComponent(file), to: directory.appendingPathComponent(file))
            }
            try Data("#if DEBUG\nenum OutilDEssai {}\n#endif\n".utf8)
                .write(to: directory.appendingPathComponent("Sources/Wispad/OutilDEssai.swift"))

            // Une branche en cours : HEAD n'est pas sur main.
            try tool("git", "case \"$1\" in rev-parse) echo 0123456789abcdef0123456789abcdef01234567;; merge-base) exit 1;; esac")
            try tool("gh", "exit 0")
            try tool("xcodegen", "exit 0")
            try tool("xcodebuild", """
                while [ "$1" != -derivedDataPath ]; do shift; done
                app="$2/Build/Products/Release/Wispad.app"
                moteur="$app/Contents/Frameworks/Moteur.framework/Versions/A"
                mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources/fr.lproj" "$app/Contents/Resources/en.lproj" "$moteur" "$app.dSYM"
                version=$(sed -nE 's/^ *MARKETING_VERSION: "?([0-9.]+)"?$/\\1/p' project.yml)
                printf '#!/bin/sh\\necho %s\\n' "$version" > "$app/Contents/MacOS/Wispad"
                chmod 755 "$app/Contents/MacOS/Wispad"
                echo moteur > "$moteur/Moteur"
                for fichier in AppIcon.icns fr.lproj/Localizable.strings en.lproj/Localizable.strings THIRD-PARTY-NOTICES.md; do
                  echo contenu > "$app/Contents/Resources/$fichier"
                done
                plutil -create xml1 "$app/Contents/Info.plist"
                plutil -insert CFBundleShortVersionString -string "$version" "$app/Contents/Info.plist"
                plutil -insert LSMinimumSystemVersion -string 14.0 "$app/Contents/Info.plist"
                plutil -insert CFBundleDevelopmentRegion -string en "$app/Contents/Info.plist"
                """)
            try tool("nm", "echo '_$s6Wispad8AppModelCMa'")
            try tool("lipo", "case \"$2\" in */Moteur|*/Wispad) echo \"x86_64 arm64\";; *) exit 1;; esac")
            try tool("strip", "exit 0")
            try tool("spctl", "exit 0")
            try tool("codesign", """
                [ "$1" = -dvv ] || exit 0
                printf '%s\\n' "CodeDirectory flags=0x10000(runtime)" "Authority=Developer ID Application: Essai" \\
                  "Timestamp=1 janv. 2027 à 10:00:00" "TeamIdentifier=ABCDE12345" >&2
                """)
            try tool("xcrun", """
                case "$1" in
                  assetutil) echo '"AssetType" : "Icon Image", "AssetType" : "IconImageStack"';;
                  notarytool) echo '{"id":"essai","status":"Accepted"}';;
                esac
                """)
            try tool("hdiutil", """
                for dernier; do :; done
                case "$1" in
                  create) while [ "$1" != -srcfolder ]; do shift; done; cp -R "$2" disque; echo disque > "$dernier";;
                  attach) while [ "$1" != -mountpoint ]; do shift; done; cp -R disque/. "$2";;
                  detach) find "$dernier" -mindepth 1 -delete;;
                esac
                """)
        }

        deinit { try? FileManager.default.removeItem(at: directory) }

        /// Chaque appel laisse une ligne dans le journal.
        private func tool(_ name: String, _ body: String) throws {
            let file = directory.appendingPathComponent("outils/\(name)")
            try Data("#!/bin/sh\necho \"\(name) $*\" >> \"$JOURNAL\"\n\(body)\n".utf8).write(to: file)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
        }

        func run(_ environment: [String: String]) throws -> (status: Int32, output: String, calls: [String]) {
            let journal = directory.appendingPathComponent("journal")
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/zsh")
            process.arguments = ["-f", directory.appendingPathComponent("scripts/release.sh").path]
            process.currentDirectoryURL = directory
            process.environment = environment.merging([
                "PATH": directory.appendingPathComponent("outils").path + ":/usr/bin:/bin:/usr/sbin:/sbin",
                "HOME": directory.appendingPathComponent("personnel").path, "TMPDIR": directory.path, "JOURNAL": journal.path,
            ]) { _, mine in mine }
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = pipe
            try process.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            let calls = (try? String(contentsOf: journal, encoding: .utf8)) ?? ""
            return (process.terminationStatus, String(decoding: data, as: UTF8.self), calls.split(separator: "\n").map(String.init))
        }
    }

    /// Répétée depuis une branche, avec le vrai certificat : signée, notarisée, relue, et GitHub n'en sait rien.
    @Test func aRehearsalDoesEverythingButPublish() throws {
        let workshop = try Workshop()
        let run = try workshop.run(Self.account.merging(["WISPAD_RELEASE_REHEARSAL": "1"]) { mine, _ in mine })
        #expect(run.status == 0, "\(run.output)")
        #expect(run.output.contains("rien n'a été publié"))
        #expect(!run.calls.contains { $0.hasPrefix("gh ") || $0.hasPrefix("git fetch") || $0.hasPrefix("git push") }, "\(run.calls)")
        for step in ["codesign --force --timestamp --sign Certificat d'essai --options runtime", "xcrun notarytool submit",
                     "xcrun stapler staple", "xcrun stapler validate", "spctl --assess --type execute"] {
            #expect(run.calls.contains { $0.hasPrefix(step) }, "étape absente : \(step)")
        }
        // De quoi lire un plantage de cette version, hors du dossier que la release suivante efface.
        let symbols = try FileManager.default.contentsOfDirectory(atPath: workshop.directory.appendingPathComponent("build/symboles").path)
        #expect(symbols.count == 1 && symbols.first?.hasSuffix("-0123456") == true, "\(symbols)")
    }

    /// Sans compte Apple, un contributeur essaie quand même toute la fabrication.
    @Test func aRehearsalNeedsNoAppleAccount() throws {
        let run = try Workshop().run(["WISPAD_RELEASE_REHEARSAL": "1", "WISPAD_SIGNING_IDENTITY": "-"])
        #expect(run.status == 0, "\(run.output)")
        #expect(run.calls.contains { $0.hasPrefix("codesign --force --sign - ") })
        #expect(!run.calls.contains { $0.contains("notarytool") || $0.contains("stapler") || $0.contains("--options runtime") || $0.hasPrefix("gh ") })
    }

    /// La même branche, sans répétition : refusée avant même de compiler.
    @Test func aBranchIsNeverPublished() throws {
        let run = try Workshop().run(Self.account)
        #expect(run.status == 1)
        #expect(run.output.contains("n'est pas sur origin/main"), "\(run.output)")
        #expect(!run.calls.contains { $0.hasPrefix("xcodebuild") || $0.hasPrefix("gh release create") })
        // La signature locale est réservée à la répétition.
        let local = try Workshop().run(["WISPAD_SIGNING_IDENTITY": "-"])
        #expect(local.status == 1 && local.output.contains("WISPAD_TEAM_ID"), "\(local.output)")
    }
}
