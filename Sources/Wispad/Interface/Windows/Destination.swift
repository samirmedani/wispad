import Foundation

/// Ce que l'app peut montrer. Le modèle le demande, `AppWindows` ouvre la fenêtre : aucun écran ne connaît AppKit.
enum Destination: Equatable {
    /// nil : le dernier écran ouvert.
    case main(MainTab?)
    /// nil : le dernier volet ouvert.
    case settings(SettingsPane?)
    case welcome
    case update

    /// `--section` au lancement, avec les noms des versions précédentes. Après une mise à jour (`--updated`), rien ne
    /// s'ouvre, même si l'ancienne version, qui avait sa fenêtre ouverte, l'a demandé.
    init?(arguments: [String]) {
        guard !arguments.contains("--updated"), let index = arguments.firstIndex(of: "--section"),
              arguments.indices.contains(index + 1) else { return nil }
        switch arguments[index + 1] {
        case "home", "history", "dictations": self = .main(.dictations)
        case "dictionary": self = .main(.dictionary)
        case "profile", "usage", "stats", "statistics": self = .main(.statistics)
        case "providers": self = .settings(.engines)
        case "settings": self = .settings(nil)
        case let name:
            guard let pane = SettingsPane(rawValue: name) else { return nil }
            self = .settings(pane)
        }
    }
}

extension AppModel {
    func open(_ destination: Destination) {
        // Un raccourci en cours d'enregistrement ne survit pas à un autre écran.
        stopRecordingShortcuts()
        switch destination {
        case .main(let tab?): show(tab)
        case .settings(let pane?): setDisplayChoice(\.settingsPane, pane)
        case .main, .settings, .welcome, .update: break
        }
        onOpen?(destination)
    }

    /// Change d'écran dans la fenêtre principale, sans l'ouvrir.
    func show(_ tab: MainTab) {
        if tab != .dictations { historyPlayer.close() }
        setDisplayChoice(\.mainTab, tab)
    }

    func openSettings(_ pane: SettingsPane) { open(.settings(pane)) }
}
