import AppKit
import AVFoundation
import WispadCore

/// Wispad dans la barre des menus : le symbole dit où en est la voix, le menu propose ce qui sert maintenant.
@MainActor
final class StatusItem: NSObject, NSMenuDelegate, StatusMenuActions {
    private let model: AppModel
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    /// Lus hors du fil principal : CoreAudio peut se figer, le menu doit s'ouvrir quand même.
    private var microphones: [AudioInputDevice] = []

    init(model: AppModel) {
        self.model = model
        super.init()
        // Pas de retrait accidentel (⌘-glisser hors de la barre).
        item.behavior = []
        item.button?.imagePosition = .imageOnly
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.delegate = self
        item.menu = menu
        update()
        readMicrophones()
        watchObstacle()
    }

    /// Une autorisation rendue ou un modèle arrivé : le symbole suit, sans attendre la prochaine dictée.
    private func watchObstacle() {
        withObservationTracking {
            _ = model.dictationObstacle?.needsYou
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.update()
                self?.watchObstacle()
            }
        }
    }

    func update() {
        guard let button = item.button else { return }
        let now = Date()
        let glyph = StatusGlyph(phase: model.coordinator.phase, deliveredAt: model.coordinator.deliveredAt,
                                needsAttention: model.dictationObstacle?.needsYou == true, now: now)
        button.image = glyph.image
        button.setAccessibilityLabel(glyph.spoken)
        if glyph == .delivered, let delivered = model.coordinator.deliveredAt {
            let remaining = StatusGlyph.deliveredDuration - now.timeIntervalSince(delivered)
            DispatchQueue.main.asyncAfter(deadline: .now() + max(0.05, remaining)) { [weak self] in self?.update() }
        }
    }

    func menuWillOpen(_ menu: NSMenu) {
        menu.items = StatusMenu.items(model: model, microphones: microphones, target: self)
        readMicrophones()
    }

    private func readMicrophones() {
        Task { [weak self] in
            let found = await BlockingQueue.run(label: "wispad.micros-menu", qos: .utility) { AudioInputDevices.all() }
            self?.microphones = found
        }
    }

    #if DEBUG
    var diagnostic: String {
        let window = item.button?.window
        return "STATUS visible=\(item.isVisible) frame=\(window?.frame ?? .zero) occlusionVisible=\(window?.occlusionState.contains(.visible) ?? false) screen=\(window?.screen?.frame ?? .zero)"
    }
    #endif

    // MARK: - Actions

    func toggleDictation() { model.toggleHandsFreeDictation() }
    func cancelDictation() { model.coordinator.cancel() }
    func recoverDictation() { Task { await model.coordinator.recoverCancelledDictation() } }
    func retryServices() { Task { await model.checkDownServices() } }
    func openSync() { model.openSettings(.sync) }
    func fixObstacle() { model.dictationObstacle.map { model.openSettings($0.pane) } }

    func copyLastDictation() {
        guard let last = model.history.first(where: { !$0.finalText.isEmpty }) else { return }
        model.copy(last.finalText)
    }

    func removeLearned(_ sender: NSMenuItem) {
        (sender.representedObject as? String).map { model.removeTerm(named: $0) }
    }

    func chooseMicrophone(_ sender: NSMenuItem) {
        guard let uid = sender.representedObject as? String else { return }
        model.settings.microphoneUID = uid
        model.saveSettings()
    }

    func chooseLanguage(_ sender: NSMenuItem) {
        guard let language = (sender.representedObject as? String).flatMap(DictationLanguage.init) else { return }
        model.settings.language = language
        model.saveSettings()
    }

    func openWindow() { model.open(.main(nil)) }
    func openSettings() { model.open(.settings(nil)) }
    func showUpdate() { model.showAvailableUpdate() }
    func reportProblem() { HelpPage.reportProblem.open() }
    func proposeIdea() { HelpPage.proposeIdea.open() }
    func quit() { NSApp.terminate(nil) }
}

extension StatusGlyph {
    /// Durée du signe « texte écrit ».
    static let deliveredDuration: TimeInterval = 1.6

    init(phase: DictationPhase, deliveredAt: Date?, needsAttention: Bool, now: Date) {
        switch phase {
        case .starting, .finishing: self = .working
        case .listening: self = .listening
        case .failure: self = .attention
        case .idle:
            // Une horloge reculée ne laisse pas le signe affiché pour toujours.
            let elapsed = deliveredAt.map { now.timeIntervalSince($0) } ?? .infinity
            self = elapsed >= 0 && elapsed < Self.deliveredDuration ? .delivered : needsAttention ? .attention : .idle
        }
    }

    var spoken: String {
        switch self {
        case .idle: return String(localized: "Wispad")
        case .listening: return String(localized: "Wispad, à l'écoute")
        case .working: return String(localized: "Wispad, texte en cours")
        case .delivered: return String(localized: "Wispad, texte écrit")
        case .attention: return String(localized: "Wispad a besoin de toi")
        }
    }
}

/// Ce qui empêche de dicter, et le volet qui le répare.
enum DictationObstacle: Equatable {
    case microphone
    /// macOS ne laisse pas Wispad agir dans les autres apps, ou seulement dans quelques-unes.
    case control
    /// L'accès est donné, mais la touche n'arrive pas.
    case shortcut
    case voice(VoiceObstacle)

    var title: String {
        switch self {
        case .microphone: return String(localized: "Micro non autorisé")
        case .control: return String(localized: "Wispad ne peut pas écrire dans tes apps")
        case .shortcut: return String(localized: "macOS retient ta touche")
        case .voice(let obstacle): return obstacle.title
        }
    }

    var pane: SettingsPane {
        if case .voice = self { return .engines }
        return .permissions
    }

    /// Faux quand il suffit d'attendre.
    var needsYou: Bool {
        if case .voice(let obstacle) = self { return !obstacle.solvesItself }
        return true
    }

    /// Le premier, dans l'ordre où il faut les régler. Autorisations pas encore lues : on n'en accuse aucune.
    /// `limited` : l'accès a été refusé en connaissance de cause.
    static func first(permissionsKnown: Bool, microphone: AVAuthorizationStatus, keyboard: KeyboardPermissions, limited: Bool,
                      voice: VoiceObstacle?) -> DictationObstacle? {
        if permissionsKnown {
            if microphone != .authorized { return .microphone }
            if keyboard.access != .everywhere {
                if !limited { return .control }
            } else if keyboard.listenRefused {
                return .shortcut
            }
        }
        return voice.map { .voice($0) }
    }
}

extension AppModel {
    /// Pendant l'accueil, rien n'est signalé : il s'en occupe.
    var dictationObstacle: DictationObstacle? {
        guard onboarding == nil else { return nil }
        return .first(permissionsKnown: permissionsKnown, microphone: microphoneStatus, keyboard: keyboardPermissions,
                      limited: settings.limitedMode, voice: voiceObstacle)
    }
}
