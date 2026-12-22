import SwiftUI
import WispadCore

/// Fenêtre Réglages (⌘,) : les volets à gauche, un seul sujet à la fois à droite.
struct SettingsScreen: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let pane = model.settings.settingsPane
        NavigationSplitView(columnVisibility: .constant(.all)) {
            List(selection: Binding(get: { pane }, set: { model.setDisplayChoice(\.settingsPane, $0) })) {
                ForEach(SettingsPane.groups, id: \.self) { group in
                    Section {
                        ForEach(group) { SettingsSidebarRow(pane: $0).tag($0) }
                    }
                }
            }
            .listStyle(.sidebar)
            .toolbar(removing: .sidebarToggle)
            // En dernier : placée avant `toolbar(removing:)`, la largeur est perdue et les noms des volets sont coupés.
            .navigationSplitViewColumnWidth(196)
        } detail: {
            // Un volet s'ouvre toujours en haut de sa page.
            SettingsPaneView(pane: pane).id(pane)
        }
        .tint(Palette.voice)
        .overlay(alignment: .bottom) { Toast() }
        .onAppear { model.refreshPermissionsInBackground() }
        .onChange(of: pane) { model.stopRecordingShortcuts() }
        .configurationImport()
    }
}

/// Le contenu d'un volet, sans la fenêtre : sert aussi aux images de contrôle.
struct SettingsPaneView: View {
    var pane: SettingsPane

    var body: some View {
        switch pane {
        case .general: GeneralPane()
        case .dictation: DictationPane()
        case .writing: WritingPane()
        case .bubble: BubblePane()
        case .engines: EnginesPane()
        case .sync: SyncPane()
        case .privacy: PrivacyPane()
        case .permissions: PermissionsPane()
        case .about: AboutPane()
        }
    }
}

private struct SettingsSidebarRow: View {
    @Environment(AppModel.self) private var model
    var pane: SettingsPane

    var body: some View {
        HStack(spacing: 0) {
            Label(pane.title, systemImage: pane.symbol)
            Spacer(minLength: 6)
            if let alert {
                Circle().fill(Palette.caution).frame(width: 7, height: 7)
                    .help(alert)
                    .accessibilityLabel(alert)
            }
        }
    }

    /// Un point quand le volet attend quelque chose.
    private var alert: String? {
        switch pane {
        case .permissions, .engines:
            guard let obstacle = model.dictationObstacle, obstacle.pane == pane else { return nil }
            return obstacle.title
        case .about:
            guard case .available(let release) = BuildStatus.shared.display else { return nil }
            return String(localized: "Wispad \(release.version.name) est disponible")
        default: return nil
        }
    }
}

extension View {
    /// Une configuration ouverte est montrée avant tout changement, dans la fenêtre du moment (accueil ou réglages).
    func configurationImport() -> some View { modifier(ConfigurationImportPrompt()) }
}

private struct ConfigurationImportPrompt: ViewModifier {
    @Environment(AppModel.self) private var model

    func body(content: Content) -> some View {
        content.sheet(item: Binding(get: { model.pendingConfigurationImport }, set: { model.pendingConfigurationImport = $0 })) { pending in
            ConfigurationImportSheet(pending: pending).environment(model)
        }
    }
}
