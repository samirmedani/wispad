import SwiftUI
import WispadCore

/// Les trois écrans de la fenêtre principale. Les réglages ont leur propre fenêtre (⌘,).
enum MainTab: String, CaseIterable, Codable, Identifiable {
    case dictations, dictionary, statistics

    var id: String { rawValue }

    var title: String {
        switch self {
        case .dictations: return String(localized: "Dictées")
        case .dictionary: return String(localized: "Dictionnaire")
        case .statistics: return String(localized: "Statistiques")
        }
    }
}

/// Fenêtre principale : une page pleine largeur, sous une barre d'outils de macOS.
struct MainScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var feed = DictationsFeed()
    @State private var wordQuery = ""

    private var tab: MainTab { model.settings.mainTab }

    var body: some View {
        ZStack {
            switch tab {
            case .dictations: DictationsPage(feed: feed)
            case .dictionary: DictionaryPage(query: wordQuery.trimmingCharacters(in: .whitespacesAndNewlines))
            case .statistics: StatisticsPage()
            }
        }
        .transition(.opacity)
        .animation(reduceMotion ? nil : Motion.fade, value: tab)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Palette.paper.ignoresSafeArea())
        .overlay(alignment: .bottom) { Toast() }
        .tint(Palette.voice)
        .toolbar { MainToolbar(feed: feed, wordQuery: $wordQuery) }
        .onAppear { model.refreshPermissionsInBackground() }
    }
}

/// Barre d'outils : les trois écrans au centre, la recherche et les réglages à droite.
private struct MainToolbar: ToolbarContent {
    @Environment(AppModel.self) private var model
    @Bindable var feed: DictationsFeed
    @Binding var wordQuery: String

    var body: some ToolbarContent {
        ToolbarItem(placement: .principal) {
            Picker("Écran", selection: Binding(get: { model.settings.mainTab }, set: { model.show($0) })) {
                ForEach(MainTab.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
        }
        ToolbarItemGroup(placement: .primaryAction) {
            switch model.settings.mainTab {
            case .dictations: ToolbarSearch(text: $feed.query, prompt: String(localized: "Rechercher"))
            case .dictionary: ToolbarSearch(text: $wordQuery, prompt: String(localized: "Rechercher"))
            case .statistics: EmptyView()
            }
            Menu {
                Toggle("Flouter les textes", isOn: Binding(get: { model.settings.blurRecentDictations }, set: { model.setDisplayChoice(\.blurRecentDictations, $0) }))
            } label: {
                Label("Affichage", systemImage: "eye")
            }
            Button("Réglages", systemImage: "gearshape") { model.openSettings(.general) }
        }
    }
}

/// Recherche de la barre d'outils (⌘F).
private struct ToolbarSearch: NSViewRepresentable {
    @Binding var text: String
    var prompt: String

    func makeNSView(context: Context) -> NSSearchField {
        let field = NSSearchField()
        field.delegate = context.coordinator
        field.placeholderString = prompt
        field.sendsSearchStringImmediately = true
        field.widthAnchor.constraint(equalToConstant: 170).isActive = true
        return field
    }

    func updateNSView(_ field: NSSearchField, context: Context) {
        context.coordinator.text = $text
        if field.stringValue != text { field.stringValue = text }
    }

    func makeCoordinator() -> Coordinator { Coordinator(text: $text) }

    @MainActor final class Coordinator: NSObject, NSSearchFieldDelegate {
        var text: Binding<String>
        init(text: Binding<String>) { self.text = text }
        func controlTextDidChange(_ note: Notification) {
            guard let field = note.object as? NSSearchField else { return }
            text.wrappedValue = field.stringValue
        }
    }
}
