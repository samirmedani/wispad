import Foundation
import Testing

struct ContinuousIntegrationTests {
    private static let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    /// Une étiquette (`v7`, `latest`) peut désigner demain un autre code, lancé sur le dépôt.
    @Test func toolsArePinnedByDigest() throws {
        let folder = Self.root.appendingPathComponent(".github/workflows")
        let workflows = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { ["yml", "yaml"].contains($0.pathExtension) }
        #expect(workflows.count >= 2)
        let pinnedAction = try Regex("uses: [A-Za-z0-9._/-]+@[0-9a-f]{40} # v[0-9.]+$")
        let pinnedImage = try Regex("ghcr\\.io/[a-z/-]+:v[0-9.]+@sha256:[0-9a-f]{64} ")
        for workflow in workflows {
            for line in try String(contentsOf: workflow, encoding: .utf8).split(separator: "\n") {
                if line.contains("uses:") { #expect(line.firstMatch(of: pinnedAction) != nil, "\(line)") }
                if line.contains("docker run") { #expect(line.firstMatch(of: pinnedImage) != nil, "\(line)") }
                #expect(!line.contains("brew install"), "\(line)")
                if line.contains("releases/download") { #expect(line.contains("curl")) }
            }
        }
        let main = try String(contentsOf: folder.appendingPathComponent("ci.yml"), encoding: .utf8)
        #expect(main.contains("shasum -a 256 -c -"))
    }

    /// Le dossier d'un compte cité par mégarde s'apprend chez soi, avant d'envoyer la pull request.
    @Test func homeFoldersAreSoughtBeforeGitHubDoes() throws {
        let searches = try [".github/workflows/ci.yml", "scripts/check.sh"].map { path in
            try String(contentsOf: Self.root.appendingPathComponent(path), encoding: .utf8)
                .firstMatch(of: /-nE ('[^']+' -- \. \S+); then/).map { String($0.1) }
        }
        #expect(searches[0] != nil && searches[0] == searches[1])
    }
}
