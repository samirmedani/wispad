import Foundation
import Testing
@testable import WispadCore

/// Ce qu'on lit avant de contribuer : le guide, dans ses deux langues, et les formulaires de GitHub.
struct ContributorFilesTests {
    private static let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    private func text(_ path: String) throws -> String {
        try String(contentsOf: Self.root.appendingPathComponent(path), encoding: .utf8)
    }

    /// Les deux versions donnent les mêmes commandes, et ne citent que des fichiers qui existent.
    @Test func theGuideFollowsTheRepository() throws {
        let guides = try ["CONTRIBUTING.md", "CONTRIBUTING.fr.md"].map(text)
        let commands = guides.map { $0.components(separatedBy: "```").enumerated().filter { $0.offset % 2 == 1 }.map(\.element) }
        #expect(commands[0].count >= 4 && commands[0] == commands[1])
        for guide in guides {
            let links = guide.matches(of: /\]\(([^)#:]+)\)/).map { String($0.1) }
            let files = guide.matches(of: /(?:scripts|Sources)\/[A-Za-z0-9\/.-]*[A-Za-z0-9]/).map { String($0.0) }
            #expect(links.count >= 5 && files.count >= 8)
            for path in links + files {
                #expect(FileManager.default.fileExists(atPath: Self.root.appendingPathComponent(path).path), "\(path) n'existe pas")
            }
        }
        #expect(try text("project.yml").contains("WRAPPER_NAME: Wispad Dev.app\n"))
        #expect(guides.allSatisfy { $0.contains("/Debug/Wispad Dev.app\"") })
    }

    /// L'app ouvre le formulaire de bug avec sa version et celle de macOS déjà remplies : ces champs gardent leur nom.
    @Test func theBugFormTakesWhatTheAppFillsIn() throws {
        let form = try text(".github/ISSUE_TEMPLATE/\(FeedbackLinks.bugTemplate)")
        for field in ["version", "macos"] { #expect(form.contains("\n    id: \(field)\n")) }
    }

    /// Les tickets sont publics : chaque formulaire demande un exemple inventé, dans les deux langues.
    @Test(arguments: ["bug.yml", "idea.yml"])
    func noFormAsksForADictatedText(name: String) throws {
        let form = try text(".github/ISSUE_TEMPLATE/\(name)")
        #expect(form.contains("page is public") && form.contains("page est publique"))
        #expect(form.contains("invent"))
    }
}
