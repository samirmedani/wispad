import AppKit
import os
import SwiftUI
import WispadCore

/// Bulle flottante en bas au centre de l'écran, sans jamais prendre le focus.
/// Le panneau garde une taille fixe ; seule la pilule, à l'intérieur, s'anime.
@MainActor
final class OverlayController {
    private static let log = Logger.wispad("bulle")
    let state = OverlayState()
    private(set) var panel: NSPanel?
    /// Contenu SwiftUI de la bulle, conservé quand le panneau est remplacé.
    private var content: NSView?
    private weak var model: AppModel?
    private var wanted = false
    /// Invalide les retraits en attente quand la bulle revient avant la fin de sa disparition.
    private var presentation = 0
    private var monitors: [Any] = []
    /// Pointeur à l'apparition du message affiché, tant qu'il n'a pas bougé : pas de survol avant un mouvement.
    private var restingPointer: CGPoint?
    private var visibilityTask: Task<Void, Never>?
    private var visibilityRecoveries = 0
    nonisolated(unsafe) private var spaceObserver: NSObjectProtocol?
    nonisolated(unsafe) private var activationObserver: NSObjectProtocol?
    nonisolated(unsafe) private var occlusionObserver: NSObjectProtocol?
    nonisolated(unsafe) private var dockObserver: NSObjectProtocol?
    private var dockCache: (frame: CGRect, shown: Bool, generation: Int, at: Date)?
    /// Avance à chaque changement d'espace (bureau, app en plein écran).
    private(set) var spaceGeneration = 0
    /// Remplacements de suite sans que la bulle ait été revue dans l'espace actif, et moment du prochain essai : pas de
    /// boucle si un espace refuse aussi le panneau neuf, mais jamais d'abandon. macOS n'annonce pas tous les changements
    /// d'espace (app qui quitte puis reprend le plein écran) : les compter ne suffit pas.
    private var refusedReplacements = 0
    private var nextReplacement = Date.distantPast
    /// Horloge des essais, remplaçable dans les tests.
    var now: @MainActor () -> Date = { Date() }
    private var spaceReplacements = 0
    /// Faux dans les tests : la bulle suit les phases sans mettre de fenêtre à l'écran.
    var displaysPanel = true
    /// Lecture de `isOnActiveSpace`, remplaçable dans les tests faute d'espace plein écran.
    var isOnActiveSpace: @MainActor (NSWindow) -> Bool = { $0.isOnActiveSpace }
    /// Écrans, pointeur et écran principal lus de macOS ; remplaçables dans les tests pour brancher, débrancher ou
    /// régler autrement des écrans simulés.
    var screens: @MainActor () -> [OverlayScreen] = { NSScreen.screens.compactMap { OverlayScreen($0) } }
    var pointer: @MainActor () -> CGPoint = { NSEvent.mouseLocation }
    var mainScreen: @MainActor () -> UInt32? = { NSScreen.main?.displayID }
    /// Écrans lus au dernier changement : seul un écran branché, débranché, déplacé ou redimensionné déplace la bulle.
    private(set) var knownScreens: [OverlayScreen] = []
    /// Numéro de l'écran où la bulle a été placée : elle y reste tant qu'elle est affichée, même quand les coordonnées
    /// de tous les écrans changent (autre écran principal, autre résolution d'un voisin).
    private var placedScreen: UInt32?
    nonisolated(unsafe) private var screenObserver: NSObjectProtocol?

    var isMonitoringMouse: Bool { !monitors.isEmpty }

    /// Métadonnées de présence seulement, sans le texte d'un message ni la position à l'écran.
    var diagnosticState: OverlayDiagnosticState {
        OverlayDiagnosticState(installed: panel != nil, wanted: wanted,
                               visible: panel?.isVisible == true,
                               onActiveSpace: panel.map(isOnActiveSpace) == true,
                               recoveries: visibilityRecoveries,
                               spaceReplacements: spaceReplacements)
    }

    deinit {
        visibilityTask?.cancel()
        if let spaceObserver { NSWorkspace.shared.notificationCenter.removeObserver(spaceObserver) }
        if let activationObserver { NSWorkspace.shared.notificationCenter.removeObserver(activationObserver) }
        if let occlusionObserver { NotificationCenter.default.removeObserver(occlusionObserver) }
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
        if let dockObserver { DistributedNotificationCenter.default().removeObserver(dockObserver) }
    }

    func install(model: AppModel) {
        self.model = model
        let hosting = FirstMouseHostingView(rootView: OverlayBar().environment(model))
        hosting.sizingOptions = []
        let panel = Self.makePanel()
        panel.contentView = hosting
        content = hosting
        self.panel = panel
        observeOcclusion(of: panel)
        state.onPillFrameChange = { [weak self] in self?.updateMouse() }
        observe()
        if let spaceObserver { NSWorkspace.shared.notificationCenter.removeObserver(spaceObserver) }
        spaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.spaceGeneration += 1
                self.allowReplacement()
                self.dockCache = nil
                // Changement d'espace pendant une dictée : la bulle suit sans attendre la surveillance.
                self.restoreVisibilityIfNeeded()
            }
        }
        if let activationObserver { NSWorkspace.shared.notificationCenter.removeObserver(activationObserver) }
        activationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.dockCache = nil
                self.restoreVisibilityIfNeeded()
            }
        }
        if let dockObserver { DistributedNotificationCenter.default().removeObserver(dockObserver) }
        dockObserver = DistributedNotificationCenter.default().addObserver(
            forName: NSNotification.Name("com.apple.dock.prefchanged"), object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.dockCache = nil }
        }
        knownScreens = screens()
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.screensDidChange() }
        }
        // La toute première lecture de la liste des fenêtres coûte des dizaines de ms : faite d'avance,
        // hors du fil principal, pour ne pas retarder la première bulle.
        DispatchQueue.global(qos: .utility).async {
            _ = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID)
        }
    }

    private func observeOcclusion(of panel: NSPanel) {
        if let occlusionObserver { NotificationCenter.default.removeObserver(occlusionObserver) }
        occlusionObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didChangeOcclusionStateNotification, object: panel, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.restoreVisibilityIfNeeded() }
        }
    }

    private static func makePanel() -> NSPanel {
        let panel = NSPanel(
            contentRect: NSRect(origin: .zero, size: OverlayLayout.panelSize),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isFloatingPanel = true
        panel.level = .statusBar
        // La bulle accompagne aussi les fenêtres d'autres apps (Stage Manager et plein écran).
        panel.collectionBehavior = [.canJoinAllSpaces, .canJoinAllApplications, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.backgroundColor = .clear
        panel.isOpaque = false
        // De l'encre, quelle que soit l'apparence du Mac : lisible sur tous les fonds.
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.canHide = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.isMovable = false
        // Pas de zoom du serveur de fenêtres à l'affichage : seule la pilule s'anime.
        panel.animationBehavior = .none
        panel.ignoresMouseEvents = true
        return panel
    }

    func show() {
        guard panel != nil else { return }
        let appearing = !wanted || !state.presented
        applyPhase(appearing: appearing)
        // Bulle masquée dans les Réglages : la barre des menus montre l'écoute, seuls les messages s'affichent.
        if !state.mode.isMessage, model?.settings.showsBubble == false { return hide() }
        wanted = true
        presentation += 1
        if displaysPanel {
            replacePanelIfOffActiveSpace()
        }
        if let panel, !panel.isVisible, displaysPanel {
            if let next = target(for: state.mode) {
                panel.setFrame(next.frame, display: false)
                placedScreen = next.screen
            }
            panel.orderFrontRegardless()
        } else {
            moveToTarget()
        }
        if appearing {
            withAnimation(reduceMotion ? Motion.fade : BubbleMotion.appear) {
                state.presented = true
            }
        }
        updateInteractivity()
        monitorVisibility()
    }

    func hide() {
        guard panel != nil, wanted else { return }
        wanted = false
        visibilityTask?.cancel()
        visibilityTask = nil
        presentation += 1
        let token = presentation
        updateInteractivity()
        withAnimation(reduceMotion ? Motion.fade : BubbleMotion.disappear, completionCriteria: .removed) {
            state.presented = false
        } completion: { [weak self] in
            self?.orderOut(ifStill: token)
        }
        // Filet si l'animation ne rend pas la main (écran éteint, fenêtre masquée).
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 900_000_000)
            self?.orderOut(ifStill: token)
        }
    }

    private func orderOut(ifStill token: Int) {
        guard !wanted, presentation == token else { return }
        panel?.orderOut(nil)
    }

    /// Réveillée immédiatement par les événements (écran, espace, app active, occlusion), avec un repli lent
    /// à 500 ms tant que la bulle reste affichée si macOS retire ou débranche sans notifier.
    private func monitorVisibility() {
        guard displaysPanel, visibilityTask == nil else { return }
        visibilityTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(nanoseconds: 500_000_000) } catch { return }
                guard !Task.isCancelled else { return }
                self?.restoreVisibilityIfNeeded()
            }
        }
    }

    private func restoreVisibilityIfNeeded() {
        guard wanted, displaysPanel, var panel else { return }
        // La bulle elle-même, pas le panneau transparent qui l'entoure : il peut encore toucher un écran voisin quand la
        // bulle était sur un écran débranché. Sans aucun écran, rien à restaurer.
        let onScreen = !OverlayGeometry.isLost(bubbleFrame(in: panel), among: screens())
        let onActiveSpace = isOnActiveSpace(panel)
        if onActiveSpace { allowReplacement() }
        guard !panel.isVisible || !onActiveSpace || !onScreen || panel.alphaValue == 0 else { return }
        visibilityRecoveries += 1
        Self.log.notice("Restauration de la bulle : visible=\(panel.isVisible) espaceActif=\(onActiveSpace) surEcran=\(onScreen)")
        if replacePanelIfOffActiveSpace(), let replacement = self.panel {
            panel = replacement
        }
        if !onScreen, let next = target(for: state.mode) {
            panel.setFrame(next.frame, display: false)
            placedScreen = next.screen
        }
        panel.alphaValue = 1
        panel.orderFrontRegardless()
    }

    /// Cadre de la bulle (taille la plus grande de ce mode) dans ce panneau, en coordonnées écran.
    private func bubbleFrame(in panel: NSPanel) -> CGRect {
        let size = OverlayLayout.contentSize(for: state.mode, hasReadyText: model?.coordinator.failureText != nil,
                                             size: model?.settings.bubbleSize ?? 1)
        return OverlayGeometry.bubble(bottomCenter: OverlayLayout.bottomCenter(of: panel.frame), contentSize: size)
    }

    /// Écran branché ou débranché, autre résolution, autre échelle, autre écran principal : macOS ne déplace pas un
    /// panneau sans barre de titre. La bulle affichée reprend aussitôt sa place sur son écran s'il est toujours là,
    /// sinon sur celui du pointeur ; la zone de saisie, lue dans les coordonnées d'avant, est oubliée. Un Dock ou une
    /// barre des menus qui changent ne déplacent rien : la bulle reste entière sur son écran.
    func screensDidChange() {
        dockCache = nil
        let current = screens()
        let changed = !OverlayScreen.sameDisplays(current, knownScreens)
        knownScreens = current
        guard changed else {
            restoreVisibilityIfNeeded()
            return
        }
        InputZoneTracker.reset()
        guard wanted, displaysPanel, let panel, panel.isVisible, let next = target(for: state.mode) else {
            restoreVisibilityIfNeeded()
            return
        }
        placedScreen = next.screen
        if panel.frame != next.frame {
            panel.setFrame(next.frame, display: false)
        }
    }

    /// macOS ne rattache une fenêtre de tous les bureaux à un espace plein écran qu'à sa toute première
    /// apparition. Une app passée en plein écran ensuite n'affiche donc jamais la bulle, même visible
    /// (journal du 4 octobre 2026 : espaceActif=false pendant toute la dictée). Ni orderFront, ni un
    /// retrait suivi d'un nouvel affichage, ni un changement de collectionBehavior ne l'y ajoutent ;
    /// un panneau neuf rejoint l'espace actif dès son premier affichage. Le contenu SwiftUI le suit.
    /// Premier essai immédiat, puis après 1, 2, 4 et 8 s tant que la bulle reste hors de l'espace actif.
    @discardableResult
    func replacePanelIfOffActiveSpace() -> Bool {
        guard let old = panel, let content else { return false }
        guard !isOnActiveSpace(old) else {
            allowReplacement()
            return false
        }
        guard now() >= nextReplacement else { return false }
        nextReplacement = now().addingTimeInterval(pow(2, Double(min(refusedReplacements, 3))))
        refusedReplacements += 1
        spaceReplacements += 1
        let replacement = Self.makePanel()
        replacement.setFrame(old.frame, display: false)
        replacement.ignoresMouseEvents = old.ignoresMouseEvents
        let wasVisible = old.isVisible
        old.orderOut(nil)
        old.contentView = NSView()
        replacement.contentView = content
        panel = replacement
        observeOcclusion(of: replacement)
        Self.log.notice("Bulle recréée pour l'espace actif")
        if wasVisible {
            replacement.orderFrontRegardless()
        }
        return true
    }

    /// Bulle revue dans l'espace actif, ou nouvel espace : le prochain remplacement est immédiat.
    private func allowReplacement() {
        refusedReplacements = 0
        nextReplacement = .distantPast
    }

    private var reduceMotion: Bool {
        state.forcesReduceMotion || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    /// Cadre du panneau pour ce mode : position choisie dans Réglages (sinon au-dessus du Dock, au centre), puis,
    /// pour les messages, décalage hors de la zone de saisie lue au dernier collage dans l'app au premier plan.
    func targetFrame(for mode: OverlayMode) -> NSRect? {
        target(for: mode)?.frame
    }

    /// Cadre du panneau pour ce mode et numéro de l'écran qui l'accueille : celui de la saisie, sinon celui où la bulle
    /// est déjà (pas de saut d'écran en cours de dictée), sinon celui de la souris (`OverlayGeometry.screen`). nil sans
    /// écran : la bulle reste où elle est.
    private func target(for mode: OverlayMode) -> (frame: NSRect, screen: UInt32)? {
        guard let model else { return nil }
        let placement = model.settings.overlayPlacement
        let positionRole = placement.positionRole(for: mode.role)
        let referenceSize = mode.isMessage && positionRole == .dictation
            ? OverlayLayout.contentSize(for: .finishing, hasReadyText: false, size: model.settings.bubbleSize) : nil
        let size = OverlayLayout.contentSize(for: mode, hasReadyText: model.coordinator.failureText != nil,
                                             size: model.settings.bubbleSize)
        let zone = mode.isMessage && placement.shouldAvoidInput
            ? InputZoneTracker.zone(frontmost: NSWorkspace.shared.frontmostApplication?.processIdentifier) : nil
        let shown = panel.flatMap { $0.isVisible ? $0 : nil }
        guard let screen = OverlayGeometry.screen(
            among: screens(), zone: zone, shownOn: shown == nil ? nil : placedScreen,
            shownAt: shown.map { OverlayLayout.bottomCenter(of: $0.frame) }, pointer: pointer(), main: mainScreen()
        ) else { return nil }
        let bottomCenter = OverlayGeometry.bottomCenter(on: screen, anchor: placement.anchor(for: positionRole), contentSize: size,
                                                        dockShown: screen.visible.minY > screen.frame.minY + 0.5 && cachedDockShown(onFrame: screen.frame),
                                                        zone: zone,
                                                        referenceSize: referenceSize)
        return (OverlayLayout.panelFrame(bottomCenter: bottomCenter), screen.id)
    }

    private func cachedDockShown(onFrame frame: CGRect) -> Bool {
        let now = Date()
        if let dockCache, dockCache.frame == frame, dockCache.generation == spaceGeneration,
           now.timeIntervalSince(dockCache.at) < 1.0 {
            return dockCache.shown
        }
        let shown = Self.dockShown(onFrame: frame)
        dockCache = (frame, shown, spaceGeneration, now)
        return shown
    }

    /// Bulle déjà affichée dont le mode change de place (fin de dictée → alerte) : elle glisse vers sa nouvelle place.
    func moveToTarget() {
        guard displaysPanel, wanted, let panel, panel.isVisible, let next = target(for: state.mode) else { return }
        placedScreen = next.screen
        let frame = next.frame
        guard abs(frame.minX - panel.frame.minX) > 1 || abs(frame.minY - panel.frame.minY) > 1 else { return }
        if reduceMotion {
            panel.setFrame(frame, display: true)
        } else {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.22
                context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                panel.animator().setFrame(frame, display: true)
            }
        }
    }

    /// Transaction qui pose un nouveau mode. Bulle qui naît : déjà dans le bon état dès la première
    /// image, sans morphose depuis la dictée précédente. Bulle déjà là : le changement s'anime.
    static func modeTransaction(appearing: Bool, reduceMotion: Bool) -> Transaction {
        guard !appearing else {
            var transaction = Transaction()
            transaction.disablesAnimations = true
            return transaction
        }
        return Transaction(animation: reduceMotion ? Motion.fade : BubbleMotion.morph)
    }

    private func applyPhase(appearing: Bool) {
        guard let model,
              let mode = OverlayMode.resolve(phase: model.coordinator.phase, notice: model.coordinator.notice,
                                             confirmsLearning: model.coordinator.noticeConfirmsLearning,
                                             offersUpdate: model.coordinator.noticeOffersUpdate),
              mode != state.mode else { return }
        withTransaction(Self.modeTransaction(appearing: appearing, reduceMotion: reduceMotion)) {
            state.mode = mode
        }
        restingPointer = mode.isMessage ? pointer() : nil
    }

    /// Lit les fenêtres à l'écran pour savoir si le Dock est affiché sur cet écran (1 à 3 ms une fois
    /// la liste préchauffée par install(), 25 à 30 ms sinon).
    static func dockShown(on screen: NSScreen) -> Bool {
        dockShown(onFrame: screen.frame)
    }

    /// Même lecture, pour l'écran de ce cadre.
    static func dockShown(onFrame frame: CGRect) -> Bool {
        let dockPIDs = Set(NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").map(\.processIdentifier))
        guard !dockPIDs.isEmpty else { return false }
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
        let primaryHeight = NSScreen.screens.first?.frame.maxY ?? frame.maxY
        return OverlayLayout.dockShown(on: frame, primaryHeight: primaryHeight, windows: windows, dockPIDs: dockPIDs)
    }

    /// Maintien et finalisation : tout le panneau laisse passer la souris.
    /// Mains libres et messages : seule la pilule la capte, suivie par des moniteurs de mouvement.
    private func updateInteractivity() {
        guard let panel else { return }
        if wanted && state.mode.isInteractive {
            installMonitors()
            updateMouse()
        } else {
            removeMonitors()
            state.isHovered = false
            panel.ignoresMouseEvents = true
            model?.coordinator.holdMessages(false)
        }
    }

    private func updateMouse() {
        guard let panel, isMonitoringMouse else { return }
        let location = pointer()
        if let resting = restingPointer, OverlayLayout.pointerMoved(from: resting, to: location) { restingPointer = nil }
        // Message paru sous un pointeur immobile : ni ✕, ni pause, et les clics passent à l'app en dessous.
        let inside = restingPointer == nil && OverlayLayout.pill(state.pillFrame, in: panel.frame, contains: location)
        if state.isHovered != inside { state.isHovered = inside }
        // Le décompte d'un message attend tant que le pointeur est dessus ; la bulle d'enregistrement n'en a pas.
        model?.coordinator.holdMessages(inside && state.mode.isMessage)
        if panel.ignoresMouseEvents == inside {
            panel.ignoresMouseEvents = !inside
        }
    }

    private func installMonitors() {
        guard monitors.isEmpty else { return }
        // Global : le curseur au-dessus des autres apps. Local : au-dessus de la bulle, quand elle capte la souris.
        if let global = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged], handler: { [weak self] _ in
            MainActor.assumeIsolated { self?.updateMouse() }
        }) {
            monitors.append(global)
        }
        if let local = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged], handler: { [weak self] event in
            MainActor.assumeIsolated { self?.updateMouse() }
            return event
        }) {
            monitors.append(local)
        }
    }

    private func removeMonitors() {
        for monitor in monitors {
            NSEvent.removeMonitor(monitor)
        }
        monitors.removeAll()
    }

    private func refresh() {
        applyPhase(appearing: !wanted || !state.presented)
        moveToTarget()
        updateInteractivity()
    }

    private func observe() {
        guard let model else { return }
        withObservationTracking {
            _ = model.coordinator.phase
            _ = model.coordinator.notice
            _ = model.coordinator.noticeConfirmsLearning
            _ = model.coordinator.noticeOffersUpdate
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.refresh()
                self.observe()
            }
        }
    }
}

final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
    /// Zone toujours active : une app accessoire, jamais au premier plan, reçoit ainsi les mouvements
    /// au-dessus de sa bulle, et le moniteur local les voit passer.
    private let mouseTracker = NSResponder()
    private var trackingArea: NSTrackingArea?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        guard trackingArea == nil else { return }
        let area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeAlways, .inVisibleRect], owner: mouseTracker, userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
    }
}

extension NSScreen {
    /// Numéro de l'écran pour macOS (`CGDirectDisplayID`) : le même quand l'écran change de place, de résolution ou
    /// devient l'écran principal.
    var displayID: UInt32? {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }
}

extension OverlayScreen {
    /// Écran de macOS tel que la bulle le voit ; nil si son numéro ou son cadre sont illisibles.
    @MainActor init?(_ screen: NSScreen) {
        guard let id = screen.displayID else { return nil }
        self.init(id: id, frame: screen.frame, visible: screen.visibleFrame)
    }
}
