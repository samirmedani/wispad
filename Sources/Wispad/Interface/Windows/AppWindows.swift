import AppKit
import SwiftUI

/// Les fenêtres de Wispad : une de chaque, créées à la première demande et gardées ensuite.
@MainActor
final class AppWindows: NSObject, NSWindowDelegate {
    enum Kind: CaseIterable {
        case main, settings, welcome, update
    }

    private let model: AppModel
    private var windows: [Kind: NSWindow] = [:]

    init(model: AppModel) {
        self.model = model
    }

    func show(_ destination: Destination) { present(kind(of: destination)) }

    func close(_ destination: Destination) { windows[kind(of: destination)]?.close() }

    private func kind(of destination: Destination) -> Kind {
        switch destination {
        // Tant que Wispad n'est pas prêt à dicter, sa fenêtre est celle qui le prépare.
        case .main: return model.onboarding.map { $0.replay ? .main : .welcome } ?? .main
        case .settings: return .settings
        case .welcome: return .welcome
        case .update: return .update
        }
    }

    var isAnyVisible: Bool { windows.values.contains { $0.isVisible || $0.isMiniaturized } }

    /// Icône dans le Dock : toujours, ou seulement quand une fenêtre est ouverte.
    func updateDockIcon() {
        let policy: NSApplication.ActivationPolicy = model.settings.showInDock || isAnyVisible ? .regular : .accessory
        if NSApp.activationPolicy() != policy { NSApp.setActivationPolicy(policy) }
    }

    // MARK: - Recherche

    /// La recherche vit dans la barre d'outils : ⌘F y met le curseur.
    var canSearch: Bool { searchField != nil }

    func focusSearch() {
        searchField.map { _ = $0.window?.makeFirstResponder($0) }
    }

    private var searchField: NSSearchField? {
        guard let window = windows[.main], window.isKeyWindow else { return nil }
        func find(in view: NSView) -> NSSearchField? {
            if let field = view as? NSSearchField { return field }
            for child in view.subviews {
                if let field = find(in: child) { return field }
            }
            return nil
        }
        return window.contentView?.superview.flatMap(find)
    }

    // MARK: - Fenêtres

    private func present(_ kind: Kind) {
        // L'accueil est fini : sa fenêtre laisse la place.
        if kind != .welcome, model.onboarding == nil { windows[.welcome]?.close() }
        let window = windows[kind] ?? make(kind)
        let reopening = windows[kind] != nil && !window.isVisible
        windows[kind] = window
        NSApp.setActivationPolicy(.regular)
        WindowStage.bringToFront(window)
        if kind == .welcome, reopening { model.onboarding?.resume() }
    }

    private func make(_ kind: Kind) -> NSWindow {
        let window: NSWindow
        switch kind {
        case .main:
            window = WindowStage.window(MainScreen().environment(model), size: NSSize(width: 960, height: 700),
                                        minimum: NSSize(width: 560, height: 420), name: "principale")
            window.title = "Wispad"
        case .settings:
            window = WindowStage.window(SettingsScreen().environment(model), size: NSSize(width: 860, height: 640),
                                        minimum: NSSize(width: 720, height: 460), name: "reglages")
            window.title = String(localized: "Réglages")
        case .welcome:
            window = WindowStage.window(WelcomeScreen().environment(model), size: NSSize(width: 860, height: 620),
                                        minimum: NSSize(width: 820, height: 600), name: nil)
            window.title = String(localized: "Bienvenue dans Wispad")
            // La voix monte jusqu'en haut, sous les trois boutons ; la fenêtre se déplace par son fond.
            window.titlebarAppearsTransparent = true
            window.isMovableByWindowBackground = true
        case .update:
            window = WindowStage.window(UpdateScreen().environment(model), size: NSSize(width: 600, height: 620),
                                        minimum: NSSize(width: 500, height: 420), name: nil)
            window.title = String(localized: "Mise à jour")
        }
        window.delegate = self
        return window
    }

    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, let kind = windows.first(where: { $0.value === window })?.key else { return }
        switch kind {
        case .main: model.historyPlayer.close()
        case .settings: model.stopRecordingShortcuts()
        // Micro du test et écoute de la touche rendus : fn dicte de nouveau normalement.
        case .welcome: model.onboarding?.suspend()
        case .update: model.updateWindowClosed()
        }
        // La fenêtre compte encore comme visible pendant cet appel.
        DispatchQueue.main.async { [weak self] in self?.updateDockIcon() }
    }
}

/// Fabrication et mise au premier plan des fenêtres.
@MainActor
enum WindowStage {
    /// Pendant l'ouverture seulement : la fenêtre vient sur le bureau où l'on se trouve, même par-dessus une app
    /// en plein écran ; sinon elle apparaît sur un autre bureau et le menu semble ne rien faire.
    static let openingBehavior: NSWindow.CollectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
    /// Une fois affichée : sans `.moveToActiveSpace`, qui la détache de son bureau et la déplace à chaque
    /// activation de Wispad.
    static let settledBehavior: NSWindow.CollectionBehavior = [.fullScreenAuxiliary]

    /// La fenêtre doit-elle être amenée sur le bureau actif ? Seulement si elle n'y est pas déjà visible.
    static func needsMoveToActiveSpace(isVisible: Bool, isOnActiveSpace: Bool) -> Bool {
        !isVisible || !isOnActiveSpace
    }

    /// Montre la fenêtre sur le bureau actif, puis lui rend le comportement d'une fenêtre ordinaire.
    static func bringToFront(_ window: NSWindow) {
        let moves = needsMoveToActiveSpace(isVisible: window.isVisible, isOnActiveSpace: window.isOnActiveSpace)
        if moves { window.collectionBehavior = openingBehavior }
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        // Une app de barre des menus n'est pas toujours activée à temps : la fenêtre passe devant quand même.
        window.orderFrontRegardless()
        if moves { window.collectionBehavior = settledBehavior }
    }

    /// Une fenêtre dont le contenu passe sous la barre d'outils, dessinée par SwiftUI. Avec un `name`, sa place et sa
    /// taille sont retrouvées au lancement suivant.
    static func window(_ content: some View, size: NSSize, minimum: NSSize, name: String?) -> NSWindow {
        let host = NSHostingController(rootView: content)
        host.sceneBridgingOptions = [.toolbars]
        host.sizingOptions = []
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.contentViewController = host
        window.setContentSize(size)
        window.contentMinSize = minimum
        window.collectionBehavior = settledBehavior
        window.titleVisibility = .hidden
        window.toolbarStyle = .unified
        window.backgroundColor = NSColor(Palette.paper)
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        window.center()
        if let name { window.setFrameAutosaveName(name) }
        return window
    }
}
