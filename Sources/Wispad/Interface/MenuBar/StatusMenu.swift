import AppKit
import WispadCore

@MainActor @objc protocol StatusMenuActions {
    func toggleDictation()
    func cancelDictation()
    func recoverDictation()
    func retryServices()
    func openSync()
    func fixObstacle()
    func copyLastDictation()
    func removeLearned(_ sender: NSMenuItem)
    func chooseMicrophone(_ sender: NSMenuItem)
    func chooseLanguage(_ sender: NSMenuItem)
    func openWindow()
    func openSettings()
    func showUpdate()
    func reportProblem()
    func proposeIdea()
    func quit()
}

/// Menu de la barre : dicter, retrouver ce qu'on vient de dire, changer de micro ou de langue. Le reste est dans la fenêtre.
@MainActor
enum StatusMenu {
    typealias Actions = any StatusMenuActions

    static func items(model: AppModel, microphones: [AudioInputDevice] = [], target: AnyObject?) -> [NSMenuItem] {
        var menu = Builder(target: target)
        let coordinator = model.coordinator

        if let obstacle = model.dictationObstacle {
            menu.add(obstacle.title, #selector(StatusMenuActions.fixObstacle), subtitle: String(localized: "Clique pour régler ça"))
                .image = NSImage(systemSymbolName: "exclamationmark.triangle", accessibilityDescription: nil)
            menu.separate()
        }
        if case .failure(let message) = coordinator.phase { menu.note(message) }
        let relays = model.relayLines()
        relays.forEach { menu.note($0) }
        if !relays.isEmpty { menu.add(String(localized: "Réessayer les services maintenant"), #selector(StatusMenuActions.retryServices)) }
        if let line = model.sync.pause?.shortLine(now: model.sync.environment.now()) {
            menu.add(line, #selector(StatusMenuActions.openSync)).image = NSImage(systemSymbolName: "pause.circle", accessibilityDescription: nil)
        }

        dictation(&menu, model: model)
        let last = model.history.first { !$0.finalText.isEmpty }
        menu.add(String(localized: "Copier la dernière dictée"), #selector(StatusMenuActions.copyLastDictation),
                 subtitle: model.settings.blurRecentDictations ? nil : last.map { DictationExcerpt.line($0.finalText) })
            .isEnabled = last != nil
        // Un mot appris à tort se retire sans ouvrir la fenêtre.
        for term in model.recentlyLearned where model.dictionary.contains(where: { $0.term == term }) {
            menu.add(String(localized: "Retirer « \(term) » du dictionnaire"), #selector(StatusMenuActions.removeLearned(_:))).representedObject = term
        }

        menu.separate()
        menu.submenu(String(localized: "Micro"), choices: microphoneChoices(model, microphones), #selector(StatusMenuActions.chooseMicrophone(_:)))
        menu.submenu(String(localized: "Langue"), choices: DictationLanguage.allCases.map {
            Choice(title: $0.label, value: $0.rawValue, isOn: $0 == model.settings.language)
        }, #selector(StatusMenuActions.chooseLanguage(_:)))

        menu.separate()
        menu.add(String(localized: "Ouvrir Wispad"), #selector(StatusMenuActions.openWindow))
        menu.add(String(localized: "Réglages…"), #selector(StatusMenuActions.openSettings), key: ",")
        if case .available(let release) = BuildStatus.shared.display {
            menu.add(String(localized: "Installer Wispad \(release.version.name)…"), #selector(StatusMenuActions.showUpdate))
        }

        menu.separate()
        let help = NSMenuItem(title: String(localized: "Aide"), action: nil, keyEquivalent: "")
        help.submenu = NSMenu()
        var helpItems = Builder(target: target)
        helpItems.add(HelpPage.reportProblem.title, #selector(StatusMenuActions.reportProblem))
        helpItems.add(HelpPage.proposeIdea.title, #selector(StatusMenuActions.proposeIdea))
        help.submenu?.items = helpItems.items
        menu.append(help)
        menu.add(String(localized: "Quitter Wispad"), #selector(StatusMenuActions.quit), key: "q")
        return menu.items
    }

    private static func dictation(_ menu: inout Builder, model: AppModel) {
        let toggle = #selector(StatusMenuActions.toggleDictation), cancel = #selector(StatusMenuActions.cancelDictation)
        switch model.coordinator.phase {
        case .listening:
            menu.add(String(localized: "Terminer la dictée"), toggle)
            menu.add(String(localized: "Annuler la dictée"), cancel, subtitle: String(localized: "Ou touche Échap"))
        case .starting:
            menu.add(String(localized: "Annuler la dictée"), cancel, subtitle: String(localized: "Ou touche Échap"))
        case .idle, .failure, .finishing:
            menu.add(String(localized: "Dicter"), toggle, subtitle: String(localized: "Ou maintiens \(model.dictationShortcut), n'importe où"))
            if model.coordinator.phase == .finishing {
                menu.add(String(localized: "Annuler le texte en cours"), cancel, subtitle: String(localized: "Ou touche Échap"))
            }
        }
        if model.coordinator.canRecoverCancelledDictation {
            menu.add(String(localized: "Reprendre la dictée annulée"), #selector(StatusMenuActions.recoverDictation))
        }
    }

    private static func microphoneChoices(_ model: AppModel, _ microphones: [AudioInputDevice]) -> [Choice] {
        let chosen = model.settings.microphoneUID
        var choices = [Choice(title: String(localized: "Celui du Mac"), value: "", isOn: chosen.isEmpty)]
        choices += microphones.map { Choice(title: $0.name, value: $0.uid, isOn: $0.uid == chosen) }
        // Débranché : il reste choisi, et reviendra avec l'appareil.
        if !chosen.isEmpty, !microphones.contains(where: { $0.uid == chosen }) {
            choices.append(Choice(title: String(localized: "Micro choisi, débranché"), value: chosen, isOn: true))
        }
        return choices
    }

    struct Choice {
        var title: String
        var value: String
        var isOn: Bool
    }

    private struct Builder {
        let target: AnyObject?
        private(set) var items: [NSMenuItem] = []

        init(target: AnyObject?) { self.target = target }

        @discardableResult
        mutating func add(_ title: String, _ action: Selector, key: String = "", subtitle: String? = nil) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            item.target = target
            if #available(macOS 14.4, *) { item.subtitle = subtitle }
            items.append(item)
            return item
        }

        mutating func append(_ item: NSMenuItem) { items.append(item) }

        mutating func note(_ title: String) {
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            item.isEnabled = false
            items.append(item)
        }

        mutating func separate() {
            guard let last = items.last, !last.isSeparatorItem else { return }
            items.append(.separator())
        }

        mutating func submenu(_ title: String, choices: [Choice], _ action: Selector) {
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            let menu = NSMenu()
            for choice in choices {
                let entry = NSMenuItem(title: choice.title, action: action, keyEquivalent: "")
                entry.target = target
                entry.representedObject = choice.value
                entry.state = choice.isOn ? .on : .off
                menu.addItem(entry)
            }
            item.submenu = menu
            items.append(item)
        }
    }
}
