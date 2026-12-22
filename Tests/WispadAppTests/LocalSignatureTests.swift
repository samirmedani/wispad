import Foundation
import Testing

/// `scripts/local-signature.sh` exécuté pour de vrai, avec de faux `security` et `codesign` : ni trousseau, ni app
/// installée.
struct LocalSignatureTests {
    private static let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    private static let development = "Apple Development: essai (AAAAAAAAAA)"
    private static let first = "Developer ID Application: Un (BBBBBBBBBB)"
    private static let second = "Developer ID Application: Deux (CCCCCCCCCC)"

    /// Signe « copie.app » pour remplacer « installée.app », signée par `signer` (sans compte si vide).
    private func sign(signer: String, keychain: [String], keepsPermissions: Bool = true,
                      environment: [String: String] = [:]) throws -> (status: Int32, output: String, signatures: [String]) {
        let files = FileManager.default
        let directory = files.temporaryDirectory.appendingPathComponent("wispad-signature-" + UUID().uuidString)
        defer { try? files.removeItem(at: directory) }
        try files.createDirectory(at: directory.appendingPathComponent("copie.app/Contents/Frameworks/Moteur.framework"),
                                  withIntermediateDirectories: true)
        let identities = keychain.enumerated().map { "  \($0 + 1)) EMPREINTE\($0 + 1) \"\($1)\"" }.joined(separator: "\n")
        let tools = ["security": "printf '%s\\n' '\(identities)' '     \(keychain.count) valid identities found'", "codesign": """
            for dernier; do :; done
            case "$*" in
              *--force*) echo "$*" >> "$JOURNAL";;
              -dvv*install*) [ -z "$SIGNATAIRE" ] || printf '%s\\n' "Authority=$SIGNATAIRE" "Authority=Autorité d'Apple" >&2;;
              -dvv*) [ -s "$JOURNAL" ] || echo "Signature=adhoc" >&2;;
              "-d -r- "*) if [ -n "$SIGNATAIRE" ]; then echo "designated => exigence"; else echo '# designated => cdhash H"0"'; fi;;
              "--verify -R=exigence "*) exit "$EXIGENCE";;
            esac
            """]
        for (name, body) in tools {
            let file = directory.appendingPathComponent(name)
            try Data("#!/bin/sh\n\(body)\n".utf8).write(to: file)
            try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
        }
        let journal = directory.appendingPathComponent("journal")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = ["-f", "-c", "set -euo pipefail; source scripts/local-signature.sh; sign_like_installed \"$1\" \"$2\"; print remplacée",
                             "essai", directory.appendingPathComponent("copie.app").path, directory.appendingPathComponent("installée.app").path]
        process.currentDirectoryURL = Self.root
        process.environment = environment.merging([
            "PATH": directory.path + ":/usr/bin:/bin", "JOURNAL": journal.path, "SIGNATAIRE": signer,
            "EXIGENCE": keepsPermissions ? "0" : "3",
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

    /// Une app installée avec un certificat, remplacée par une copie signée sans lui, perdait l'accès aux autres apps.
    @Test func theInstalledAppKeepsItsCertificate() throws {
        let keychain = [Self.development, Self.first, Self.second]
        for (signer, expected) in [(Self.second, "EMPREINTE3"), (Self.development, "EMPREINTE1"), ("", "EMPREINTE2")] {
            let run = try sign(signer: signer, keychain: keychain)
            #expect(run.status == 0 && run.output.contains("remplacée"), "\(run.output)")
            // Le moteur de voix d'abord, puis l'app et ses autorisations, sous le même certificat.
            #expect(run.signatures.count == 2, "\(run.signatures)")
            #expect(run.signatures.allSatisfy { $0.contains("--sign \(expected) --options runtime ") }, "\(run.signatures)")
            #expect(run.signatures.first?.hasSuffix("Moteur.framework") == true)
            #expect(run.signatures.last?.contains("--entitlements") == true)
        }
        let chosen = try sign(signer: Self.second, keychain: keychain, environment: ["WISPAD_DEV_SIGN": "Mon certificat"])
        #expect(chosen.signatures.allSatisfy { $0.contains("--sign Mon certificat ") })
    }

    @Test func anAppThatWouldLoseItsPermissionsIsNotReplaced() throws {
        for keychain in [[], [Self.first]] {
            let run = try sign(signer: Self.second, keychain: keychain, keepsPermissions: false)
            #expect(run.status == 1 && !run.output.contains("remplacée"), "\(run.output)")
            #expect(run.output.contains("Rien n'a changé"))
        }
    }

    /// Un contributeur sans compte Apple installe sa copie, et sait ce que macOS lui redemandera.
    @Test func installingNeedsNoAppleAccount() throws {
        let run = try sign(signer: "", keychain: [])
        #expect(run.status == 0 && run.signatures.isEmpty, "\(run.output)")
        #expect(run.output.contains("sans compte Apple"))
        // Le runtime renforcé empêcherait cette copie de charger son moteur de voix.
        let local = try sign(signer: "", keychain: [Self.first], environment: ["WISPAD_DEV_SIGN": "-"])
        #expect(local.signatures.count == 2 && !local.signatures.contains { $0.contains("runtime") }, "\(local.signatures)")
    }

    /// La copie est signée et vérifiée avant que l'app installée soit fermée ou supprimée.
    @Test func theInstalledAppIsUntouchedUntilTheCopyIsReady() throws {
        for (name, removal) in [("install.sh", "rm -rf \"$DEST\"\n"), ("dev.sh", "  rm -rf \"$DEST\"\n")] {
            let script = try String(contentsOf: Self.root.appendingPathComponent("scripts/\(name)"), encoding: .utf8)
            let steps = ["ditto \"$BUILT\"", "sign_like_installed ", "osascript ", "pkill ", removal]
            let positions = steps.map { script.range(of: $0)?.lowerBound }
            #expect(!positions.contains(nil), "\(name) : étape absente")
            #expect(positions.compactMap { $0 } == positions.compactMap { $0 }.sorted(), "\(name) : ordre")
        }
    }
}
