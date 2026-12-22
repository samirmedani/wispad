import AppKit
import Foundation
import WispadCore
import os

/// Journal système du raccourci : seulement l'état de l'écoute du clavier, jamais les touches.
let hotkeyLog = Logger.wispad("raccourci")

/// Ce que la dictée et l'interface disent à l'écoute du clavier (`AppModel.hotkeys`) : `HotkeyMonitor` dans l'app,
/// un clavier simulé dans les tests, qui suit ainsi le geste en cours sans écoute réelle.
@MainActor
protocol HotkeyControl: AnyObject {
    var diagnosticState: KeyboardDiagnosticState { get }
    func refreshConfig()
    func setDictationState(capturing: Bool, pending: Bool)
    func installTap()
    func sessionEnded()
    func externalToggleStarted()
}

/// Côté fil principal du raccourci : recopie les réglages vers l'écoute du clavier (KeyboardTap, sur son
/// propre fil) et transmet ses effets à la dictée. Quand macOS ne laisse pas l'écoute recevoir les frappes des autres
/// apps, le raccourci répond encore dans les fenêtres de Wispad, et une combinaison ordinaire partout ailleurs.
@MainActor
final class HotkeyMonitor: HotkeyControl {
    private weak var model: AppModel?
    private var tap: KeyboardTap?
    private var clickMonitor: Any?
    private var keyMonitor: Any?
    private lazy var plain = PlainShortcuts { [weak self] action, down in self?.plainPressed(action, down: down) }
    private var capturing = false
    /// Instant du dernier appui sur le raccourci (horloge des frappes), pour mesurer la latence.
    private(set) var lastPressAt: Int?

    var diagnosticState: KeyboardDiagnosticState {
        tap?.diagnosticState ?? KeyboardDiagnosticState()
    }

    func start(model: AppModel) {
        self.model = model
        let tap = KeyboardTap(
            deliver: { [weak self] output in Self.onMain { self?.receive(output) } },
            reachChanged: { [weak self] reach in Self.onMain { self?.reachChanged(reach) } },
            secureInputChanged: { [weak self] state in Self.onMain { self?.model?.secureInputChanged(state) } }
        )
        self.tap = tap
        refreshConfig()
        tap.start()
        // Un clic peut déplacer le curseur ou envoyer le message : le raccord avec le dernier collage n'est
        // plus sûr. Un compteur avance, et la position du clic gauche est gardée pour trouver le champ visé
        // (`ClickTracker`) : rien n'est lu de ce qui est cliqué.
        clickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { event in
            KeyboardTap.noteInput()
            tap.click(at: Int(event.timestamp * 1_000))
            if event.type == .leftMouseDown {
                MainActor.assumeIsolated { ClickTracker.note(NSEvent.mouseLocation) }
            }
        }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp, .flagsChanged]) { event in
            guard let key = event.cgEvent, tap.windowReceived(key) else { return event }
            return nil
        }
    }

    /// Depuis le fil de l'écoute ; sur place quand on est déjà sur le fil principal.
    private nonisolated static func onMain(_ work: @escaping @MainActor @Sendable () -> Void) {
        if Thread.isMainThread {
            MainActor.assumeIsolated(work)
        } else {
            DispatchQueue.main.async(qos: .userInteractive) { MainActor.assumeIsolated(work) }
        }
    }

    /// Raccourci choisi et enregistrement en cours, lus par l'écoute du clavier.
    func refreshConfig() {
        guard let model else { return }
        let keyCode = model.settings.keyCode
        let flags = model.settings.modifierFlags
        let recording = model.isRecordingShortcut || model.isRecordingPasteShortcut
        let shortcut = model.settings.pasteLastShortcut
        // Même combinaison que la dictée (choisie après coup comme raccourci de dictée) : la dictée passe avant.
        let clashes = keyCode == shortcut.keyCode && flags & PasteShortcut.modifierMask == shortcut.modifiers
        let paste = shortcut.enabled && !clashes ? shortcut : nil
        tap?.update { config in
            config.keyCode = keyCode
            config.modifierFlags = flags
            config.recording = recording
            config.paste = paste
        }
        refreshPlain(paste: paste, recording: recording)
    }

    /// Sans l'écoute, les combinaisons ordinaires. Aucune pendant l'enregistrement d'un raccourci.
    private func refreshPlain(paste: PasteShortcut?, recording: Bool) {
        guard let model else { return }
        guard case .ownWindows = model.keyboardReach, !recording else {
            plain.clear()
            if !recording, model.plainShortcut != nil { model.plainShortcut = nil }
            return
        }
        let wanted = PlainShortcut.choice(keyCode: model.settings.keyCode, flags: model.settings.modifierFlags,
                                          voiceOver: plain.system.voiceOver(), system: plain.system.enabledInSystem())
        let answering = plain.set(wanted, for: .dictate)
        if model.plainShortcut != answering { model.plainShortcut = answering }
        plain.set(paste, for: .pasteLast)
        // Échap n'est pris aux autres apps que le temps de l'écoute.
        plain.set(capturing ? PasteShortcut(keyCode: HotkeyLogic.escapeKeyCode, modifiers: 0) : nil, for: .cancel)
    }

    private func plainPressed(_ action: PlainShortcuts.Action, down: Bool) {
        switch action {
        case .dictate:
            tap?.standIn(pressed: down)
        case .pasteLast:
            guard down, let coordinator = model?.coordinator else { return }
            coordinator.enqueue { Task { await coordinator.pasteLastDictation() } }
        case .cancel:
            if down { model?.coordinator.cancel() }
        }
    }

    /// Une dictée écoute : Échap l'annule sans atteindre l'app. Elle se termine ou un message est affiché :
    /// Échap l'annule et reste à l'app. Le reste du temps, Échap appartient à l'app.
    func setDictationState(capturing: Bool, pending: Bool) {
        self.capturing = capturing
        tap?.update {
            $0.capturing = capturing
            $0.pending = pending
        }
        if model?.plainShortcut != nil { refreshConfig() }
    }

    func installTap() {
        tap?.reinstall()
    }

    func sessionEnded() {
        tap?.endSession()
    }

    func externalToggleStarted() {
        tap?.externalToggleStarted()
    }

    /// Accès donné ou retiré, ou écoute sourde. Retiré en pleine dictée, elle ne verrait plus ni son raccourci ni Échap :
    /// elle s'arrête et la bulle dit pourquoi. L'écoute revient seule avec l'autorisation (surveillance de 3 s).
    private func reachChanged(_ reach: KeyboardReach) {
        guard let model else { return }
        let before = model.keyboardReach
        model.keyboardReach = reach
        model.refreshPermissions()
        if case .ownWindows(let permissions) = reach, before == .everywhere { model.coordinator.keyboardLost(permissions) }
        refreshConfig()
    }

    private func receive(_ output: HotkeyOutput) {
        guard let model else { return }
        if let pressed = output.pressedAt { lastPressAt = pressed }
        if output.typedFunction {
            model.shortcutTyped(.init(keyCode: ChordMatcher.functionKeyCode, flags: ModifierMask.function))
        }
        // Accueil : avant l'essai, l'appui n'est que constaté.
        if model.shortcutReceived(output) { return }
        let coordinator = model.coordinator
        if output.cancel { coordinator.cancel() }
        let pressed = lastPressAt
        for effect in output.effects {
            switch effect {
            case .startPushToTalk:
                coordinator.enqueue { await coordinator.begin(.pushToTalk, pressedAt: pressed) }
            case .startToggle:
                coordinator.enqueue { await coordinator.begin(.toggle, pressedAt: pressed) }
            case .stopPushToTalk, .stopToggle:
                let send = output.sendAfterPaste
                coordinator.enqueue { coordinator.endCapture(sendAfterPaste: send) }
            case .abandon:
                coordinator.enqueue { coordinator.abandonCapture() }
            }
        }
        // Après l'écoute que la même frappe vient d'abandonner (⌥V avec ⌥ droite), sans retenir les gestes suivants.
        if output.pasteLast {
            coordinator.enqueue { Task { await coordinator.pasteLastDictation() } }
        }
    }
}
