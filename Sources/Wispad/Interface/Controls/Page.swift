import SwiftUI

/// Page de l'app : une colonne de lecture centrée sur le papier, sans cadre ni carte.
struct Page<Content: View>: View {
    var width: CGFloat = 720
    @ViewBuilder var content: Content
    @State private var available: CGFloat = 900

    var body: some View {
        ScrollView {
            content
                .frame(maxWidth: width)
                .padding(.horizontal, available < 640 ? 22 : 40)
                .padding(.top, 26)
                .padding(.bottom, 56)
                .frame(maxWidth: .infinity)
        }
        .scrollContentBackground(.hidden)
        .background(Palette.paper)
        .environment(\.isCompactPage, available < 640)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { available = $0 }
    }
}

extension EnvironmentValues {
    /// Fenêtre étroite : les colonnes passent l'une sous l'autre.
    @Entry var isCompactPage = false
}

/// Grand titre d'un écran, avec sa phrase.
struct PageTitle: View {
    var title: String
    var subtitle: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.display(28))
                .tracking(-0.4)
                .foregroundStyle(Palette.title)
                .accessibilityAddTraits(.isHeader)
            if let subtitle {
                Text(subtitle)
                    .font(.system(size: 13.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Titre de section dans une page.
struct SectionTitle: View {
    var title: String
    var detail: String?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(title)
                .font(.display(15, .semibold))
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 8)
            if let detail {
                Text(detail).font(.system(size: 12)).monospacedDigit().foregroundStyle(Palette.faint)
            }
        }
    }
}

struct Hairline: View {
    var body: some View {
        Rectangle().fill(Palette.hairline).frame(height: 1)
    }
}

/// Une chose à régler, en haut d'une page : ce qui se passe, et le bouton qui répare.
struct NoticeRow: View {
    var symbol = "exclamationmark.triangle.fill"
    var title: String
    var message: String?
    var action: String?
    var perform: () -> Void = {}

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Palette.caution)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 13, weight: .semibold))
                if let message {
                    Text(message).font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 12)
            if let action {
                Button(action, action: perform).buttonStyle(.quiet)
            }
        }
        .padding(.leading, 16)
        .padding(.trailing, 12)
        .padding(.vertical, 12)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Palette.caution.opacity(0.11)))
    }
}
