import Foundation
import Testing
@testable import WispadApp

/// Les licences livrées avec l'app se lisent dans « À propos ».
struct LicensesTests {
    @Test func headingsTablesAndLicensesAreTold() {
        let blocks = NoticeBlock.parse("""
        # Titre

        Une phrase sur
        deux lignes.

        | Projet | Version | Licence |
        | --- | --- | --- |
        | [Moteur](https://example.com) | 1.2 | MIT |

        ## Textes

        ```text
        Copyright

        | pas un tableau |
        ```
        """)
        #expect(blocks.map(Self.text) == ["1 Titre", "Une phrase sur deux lignes.", "Moteur = 1.2 · MIT", "2 Textes", "Copyright\n\n| pas un tableau |"])
    }

    /// Chaque ligne du vrai fichier est montrée : aucun texte de licence ne se perd en route.
    @Test func theRealFileIsReadWhole() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let file = try String(contentsOf: root.appendingPathComponent("THIRD-PARTY-NOTICES.md"), encoding: .utf8)
        let blocks = NoticeBlock.parse(file)
        let licenses = blocks.filter { if case .license = $0 { true } else { false } }
        let items = blocks.filter { if case .item = $0 { true } else { false } }
        #expect(licenses.count == file.components(separatedBy: "```").count / 2)
        #expect(licenses.count >= 10 && items.count >= 13)
        let shown = blocks.map(Self.text).joined(separator: "\n")
        for name in ["transcribe.cpp", "ggml", "Cohere Transcribe 2.0", "Apache License", "THE SOFTWARE IS PROVIDED \"AS IS\""] {
            #expect(shown.contains(name), "\(name) manque")
        }
    }

    private static func text(_ block: NoticeBlock) -> String {
        switch block {
        case .heading(let level, let text): "\(level) \(text)"
        case .paragraph(let text): String(text.characters)
        case .item(let name, let facts): "\(String(name.characters)) = \(String(facts.characters))"
        case .license(let text): text
        }
    }
}
