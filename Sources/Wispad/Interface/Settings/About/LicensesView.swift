import SwiftUI

/// Les licences de ce que l'app contient ou télécharge : le fichier livré avec elle, mis en page.
struct LicensesView: View {
    @Environment(\.dismiss) private var dismiss
    private let blocks = NoticeBlock.bundled()

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    ForEach(blocks.indices, id: \.self) { view(blocks[$0]) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(32)
                .textSelection(.enabled)
            }
            Hairline()
            HStack {
                Spacer()
                Button("Fermer") { dismiss() }
                    .buttonStyle(.quiet)
                    .keyboardShortcut(.cancelAction)
            }
            .padding(14)
        }
        .frame(width: 640, height: 560)
        .background(Palette.paper)
    }

    @ViewBuilder private func view(_ block: NoticeBlock) -> some View {
        switch block {
        case .heading(let level, let text):
            Text(text)
                .font(.display(level == 1 ? 22 : level == 2 ? 15 : 13, .semibold))
                .padding(.top, level == 1 ? 0 : 10)
                .accessibilityAddTraits(.isHeader)
        case .paragraph(let text):
            Text(text).font(.system(size: 13)).fixedSize(horizontal: false, vertical: true)
        case .item(let name, let facts):
            VStack(alignment: .leading, spacing: 1) {
                Text(name).font(.system(size: 13, weight: .medium))
                Text(facts).font(.system(size: 12)).foregroundStyle(.secondary)
            }
        case .license(let text):
            Text(verbatim: text)
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Un morceau du fichier : ce qu'il faut de Markdown pour le lire, rien de plus.
enum NoticeBlock: Equatable {
    case heading(Int, String)
    case paragraph(AttributedString)
    /// Ligne d'un tableau : ce dont il s'agit, puis sa version, son usage et sa licence.
    case item(AttributedString, AttributedString)
    case license(String)

    static func bundled(in bundle: Bundle = .main) -> [NoticeBlock] {
        guard let file = bundle.url(forResource: "THIRD-PARTY-NOTICES", withExtension: "md"),
              let text = try? String(contentsOf: file, encoding: .utf8) else { return [] }
        return parse(text)
    }

    static func parse(_ text: String) -> [NoticeBlock] {
        var blocks: [NoticeBlock] = [], paragraph: [Substring] = [], license: [Substring]?, isTableHead = true
        func endParagraph() {
            if !paragraph.isEmpty { blocks.append(.paragraph(inline(paragraph.joined(separator: " ")))) }
            paragraph = []
        }
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.hasPrefix("```") {
                endParagraph()
                if let lines = license { blocks.append(.license(lines.joined(separator: "\n"))) }
                license = license == nil ? [] : nil
            } else if license != nil {
                license?.append(line)
            } else if line.hasPrefix("|") {
                endParagraph()
                let cells = line.split(separator: "|").map { $0.trimmingCharacters(in: .whitespaces) }
                // L'en-tête et le trait qui le suit ne servent qu'à la mise en page de GitHub.
                if cells.allSatisfy({ $0.allSatisfy { "-: ".contains($0) } }) { isTableHead = false } else if !isTableHead, let name = cells.first {
                    blocks.append(.item(inline(name), inline(cells.dropFirst().joined(separator: " · "))))
                }
            } else {
                isTableHead = true
                let level = line.prefix { $0 == "#" }.count
                if level > 0 {
                    endParagraph()
                    blocks.append(.heading(level, line.dropFirst(level).trimmingCharacters(in: .whitespaces)))
                } else if line.allSatisfy(\.isWhitespace) {
                    endParagraph()
                } else {
                    paragraph.append(line)
                }
            }
        }
        endParagraph()
        return blocks
    }

    private static func inline(_ markdown: String) -> AttributedString {
        (try? AttributedString(markdown: markdown)) ?? AttributedString(markdown)
    }
}
