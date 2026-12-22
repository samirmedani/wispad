import AppKit
import WispadCore

/// Actions du menu principal, prises en charge par le délégué de l'app au bout de la chaîne des répondeurs.
@MainActor @objc protocol MainMenuActions {
    func openAbout()
    func searchUpdates()
    func openSettings()
    func openTab(_ sender: NSMenuItem)
    func focusSearch()
    func toggleBlur(_ sender: NSMenuItem)
    func openWebsite()
    func reportProblem()
    func proposeIdea()
}

/// Menu principal. Sans menu Édition, ⌘C, ⌘V et ⌘Z ne marcheraient dans aucun champ de l'app.
@MainActor
enum MainMenu {
    static func install() {
        let main = NSMenu()
        for menu in [app(), edit(), view(), window(), help()] {
            let item = NSMenuItem()
            item.submenu = menu
            main.addItem(item)
        }
        NSApp.mainMenu = main
        NSApp.windowsMenu = main.items[3].submenu
        // macOS y ajoute sa recherche dans les menus.
        NSApp.helpMenu = main.items[4].submenu
    }

    private static func app() -> NSMenu {
        let menu = NSMenu()
        menu.addItem(withTitle: String(localized: "À propos de Wispad"), action: #selector(MainMenuActions.openAbout), keyEquivalent: "")
        menu.addItem(withTitle: String(localized: "Rechercher une mise à jour…"), action: #selector(MainMenuActions.searchUpdates), keyEquivalent: "")
        menu.addItem(.separator())
        menu.addItem(withTitle: String(localized: "Réglages…"), action: #selector(MainMenuActions.openSettings), keyEquivalent: ",")
        menu.addItem(.separator())
        menu.addItem(withTitle: String(localized: "Masquer Wispad"), action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        let others = menu.addItem(withTitle: String(localized: "Masquer les autres"), action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
        others.keyEquivalentModifierMask = [.command, .option]
        menu.addItem(withTitle: String(localized: "Tout afficher"), action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
        menu.addItem(.separator())
        menu.addItem(withTitle: String(localized: "Quitter Wispad"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        return menu
    }

    private static func edit() -> NSMenu {
        let menu = NSMenu(title: String(localized: "Édition"))
        menu.addItem(withTitle: String(localized: "Annuler"), action: Selector(("undo:")), keyEquivalent: "z")
        let redo = menu.addItem(withTitle: String(localized: "Rétablir"), action: Selector(("redo:")), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        menu.addItem(.separator())
        menu.addItem(withTitle: String(localized: "Couper"), action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        menu.addItem(withTitle: String(localized: "Copier"), action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        menu.addItem(withTitle: String(localized: "Coller"), action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        menu.addItem(withTitle: String(localized: "Tout sélectionner"), action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        menu.addItem(.separator())
        menu.addItem(withTitle: String(localized: "Rechercher"), action: #selector(MainMenuActions.focusSearch), keyEquivalent: "f")
        return menu
    }

    private static func view() -> NSMenu {
        let menu = NSMenu(title: String(localized: "Présentation"))
        for (index, tab) in MainTab.allCases.enumerated() {
            menu.addItem(withTitle: tab.title, action: #selector(MainMenuActions.openTab(_:)), keyEquivalent: "\(index + 1)").tag = index
        }
        menu.addItem(.separator())
        menu.addItem(withTitle: String(localized: "Flouter les textes"), action: #selector(MainMenuActions.toggleBlur(_:)), keyEquivalent: "")
        return menu
    }

    private static func window() -> NSMenu {
        let menu = NSMenu(title: String(localized: "Fenêtre"))
        menu.addItem(withTitle: String(localized: "Fermer"), action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        menu.addItem(withTitle: String(localized: "Réduire"), action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        menu.addItem(withTitle: String(localized: "Réduire/agrandir"), action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        return menu
    }

    static func help() -> NSMenu {
        let menu = NSMenu(title: String(localized: "Aide"))
        menu.addItem(withTitle: String(localized: "Site de Wispad"), action: #selector(MainMenuActions.openWebsite), keyEquivalent: "")
        menu.addItem(.separator())
        menu.addItem(withTitle: HelpPage.reportProblem.title, action: #selector(MainMenuActions.reportProblem), keyEquivalent: "")
        menu.addItem(withTitle: HelpPage.proposeIdea.title, action: #selector(MainMenuActions.proposeIdea), keyEquivalent: "")
        return menu
    }
}
