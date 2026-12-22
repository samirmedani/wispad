import Foundation

/// Frappe vue par l'écoute du clavier, horodatée au moment où elle a eu lieu (ms depuis le démarrage).
public struct KeyEvent: Equatable, Sendable {
    public var phase: KeyPhase
    public var keyCode: Int
    public var flags: UInt64
    public var autorepeat: Bool
    public var time: Int

    public init(phase: KeyPhase, keyCode: Int, flags: UInt64, autorepeat: Bool = false, time: Int) {
        self.phase = phase
        self.keyCode = keyCode
        self.flags = flags
        self.autorepeat = autorepeat
        self.time = time
    }
}

/// Réglages lus par l'écoute du clavier, recopiés depuis le fil principal.
public struct HotkeyConfig: Equatable, Sendable {
    public var keyCode: Int
    public var modifierFlags: UInt64
    /// Un raccourci se choisit dans Réglages (dictée ou « Coller la dernière dictée ») : aucun ne se déclenche.
    public var recording: Bool
    /// Une dictée écoute (préparation ou écoute) : Échap l'annule sans partir dans l'app.
    public var capturing: Bool
    /// Une dictée se termine ou un message d'erreur est affiché : Échap l'annule aussi, mais reste à l'app,
    /// où l'utilisateur a pu reprendre la main.
    public var pending: Bool
    /// « Coller la dernière dictée » ; nil quand il est désactivé.
    public var paste: PasteShortcut?

    public init(keyCode: Int = ChordMatcher.functionKeyCode, modifierFlags: UInt64 = ModifierMask.function, recording: Bool = false, capturing: Bool = false, pending: Bool = false, paste: PasteShortcut? = nil) {
        self.keyCode = keyCode
        self.modifierFlags = modifierFlags
        self.recording = recording
        self.capturing = capturing
        self.pending = pending
        self.paste = paste
    }
}

/// Ce que l'écoute du clavier doit faire d'une frappe ou d'un réveil.
public struct HotkeyOutput: Equatable, Sendable {
    public enum Wake: Equatable, Sendable {
        /// Ne pas toucher au réveil prévu.
        case keep
        /// Annuler le réveil prévu et, si une heure est donnée, en prévoir un nouveau (ms depuis le démarrage).
        case reschedule(Int?)
    }

    /// Avaler la frappe : elle n'atteint pas l'app au premier plan.
    public var swallow = false
    public var effects: [GestureEffect] = []
    public var wake: Wake = .keep
    /// fn tapée seule pendant « Modifier » : l'écoute l'avale, la fenêtre de Wispad ne peut pas la voir elle-même.
    public var typedFunction = false
    /// Échap pendant l'écoute : annuler la dictée.
    public var cancel = false
    /// Instant de l'appui sur le raccourci, pour mesurer la latence.
    public var pressedAt: Int?
    /// « Coller la dernière dictée » demandé.
    public var pasteLast = false
    /// Maj tenue à l'arrêt de la dictée : le texte collé sera envoyé (Entrée).
    public var sendAfterPaste = false

    public init() {}

    /// Rien à transmettre au fil principal.
    public var isQuiet: Bool {
        effects.isEmpty && !typedFunction && !cancel && pressedAt == nil && !pasteLast
    }
}

/// Logique complète du raccourci, sans aucune dépendance au système : raccourci (ChordMatcher), geste
/// (GestureEngine), Échap et resynchronisation après une coupure de l'écoute par macOS. Elle tourne sur le fil
/// de l'écoute du clavier, jamais sur le fil principal, pour que le clavier du Mac n'attende jamais Wispad.
public struct HotkeyLogic: Equatable, Sendable {
    public static let escapeKeyCode = 53
    /// Touche de volume, de luminosité ou de lecture : macOS n'en fait pas une frappe et ne lui donne aucun code.
    public static let mediaKeyCode = -1
    public private(set) var engine: GestureEngine
    public private(set) var chordDown = false
    /// Raccourci avec lequel l'accord a été enfoncé.
    private var chordShortcut: Shortcut?
    /// Échap avalé à l'enfoncement : sa répétition et son relâchement sont avalés aussi.
    private var escapeSwallowed = false
    /// Touche de « Coller la dernière dictée » avalée à l'enfoncement : répétition et relâchement aussi.
    private var pasteKeyDown: Int?
    /// Touche du raccourci avalée à l'enfoncement : ses répétitions et son relâchement le sont aussi, même quand un
    /// modificateur relâché avant elle a déjà fini l'accord. Sinon ⌥ Espace écrirait des espaces dans l'app.
    private var heldKey: Int?
    private var capture = ShortcutCapture()
    /// ⇧ déjà tenue à l'appui : un arrêt qui attend son relâchement enverra le texte, même si ⇧ est levée avant.
    private var pressedWithShift = false

    public init(engine: GestureEngine = GestureEngine()) {
        self.engine = engine
    }

    public mutating func handle(_ event: KeyEvent, config: HotkeyConfig) -> HotkeyOutput {
        let typed = capture.handle(event)
        if event.keyCode == Self.escapeKeyCode, let output = escape(event, config: config) {
            return output
        }
        if var output = pasteShortcut(event, config: config) {
            // ⌥V alors que ⌥ droite seule est le raccourci de dictée : une combinaison, pas le début d'un maintien.
            if output.pasteLast, chordDown { combine(at: event.time, into: &output) }
            return output
        }
        var output = HotkeyOutput()
        // Raccourci remplacé dans Réglages pendant qu'il était tenu : son relâchement ne serait plus reconnu.
        if chordDown, chordShortcut != Shortcut(config) {
            releaseChord(at: event.time, into: &output)
        }
        let transition = ChordMatcher.step(
            phase: event.phase,
            keyCode: event.keyCode,
            flags: Self.shortcutFlags(event, config: config),
            configuredKey: config.keyCode,
            configuredFlags: config.modifierFlags,
            autorepeat: event.autorepeat,
            chordIsDown: chordDown,
            recording: config.recording
        )
        chordDown = transition.chordIsDown
        if !chordDown {
            chordShortcut = nil
        } else if transition.edge == .down {
            chordShortcut = Shortcut(config)
        }
        output.swallow = transition.swallow
        followHeldKey(event, pressed: transition.edge == .down, into: &output)
        output.typedFunction = config.recording && typed?.keyCode == ChordMatcher.functionKeyCode
        switch transition.edge {
        case .down:
            output.pressedAt = event.time
            pressedWithShift = event.flags & ModifierMask.shift != 0
            output.merge(engine.keyDown(at: event.time, stopsOnRelease: Self.stopsOnRelease(config)))
        case .up:
            output.merge(engine.keyUp(at: event.time))
        case .combined:
            // Maj pendant un maintien l'arrête et envoie : elle ne l'abandonne jamais.
            let sends = event.phase == .flags && event.flags & ModifierMask.shift != 0 && engine.isPushing
            output.merge(sends ? engine.keyUp(at: event.time) : engine.combined(at: event.time))
        case nil:
            break
        }
        // Maj pour envoyer : Maj enfoncée pendant un maintien (qui l'arrête), raccourci relâché avec Maj, ou ⇧ + raccourci
        // en mains libres. Un raccourci qui contient déjà Maj n'envoie jamais : chaque dictée partirait.
        let shift = event.flags & ModifierMask.shift != 0
        if Self.required(config) & ModifierMask.shift == 0,
           output.effects.contains(where: { ($0 == .stopPushToTalk && shift) || ($0 == .stopToggle && (shift || pressedWithShift)) }) {
            output.sendAfterPaste = true
        }
        return output
    }

    /// Le raccourci comme s'il était enfoncé ou relâché, quand une autre combinaison le remplace.
    public mutating func standIn(pressed: Bool, at time: Int, config: HotkeyConfig) -> HotkeyOutput {
        let lone = LoneModifier(keyCode: config.keyCode) != nil
        return handle(KeyEvent(phase: lone ? .flags : pressed ? .down : .up, keyCode: config.keyCode,
                               flags: pressed ? Self.required(config) : 0, time: time), config: config)
    }

    /// Modificateurs du raccourci. Un modificateur seul a toujours au moins le sien, même enregistré sans lui.
    private static func required(_ config: HotkeyConfig) -> UInt64 {
        let flags = config.modifierFlags & ModifierMask.relevant
        return flags == 0 ? LoneModifier(keyCode: config.keyCode)?.mask ?? 0 : flags
    }

    /// Clic pendant que le raccourci est tenu : ⌘ droite + clic ouvre un onglet, ce n'est pas une dictée. Une dictée
    /// installée continue, et fn n'est jamais concernée : on clique pour choisir où le texte ira.
    public mutating func click(at time: Int, config: HotkeyConfig) -> HotkeyOutput {
        var output = HotkeyOutput()
        guard chordDown, Self.stopsOnRelease(config), engine.isRecentPress(at: time) else { return output }
        combine(at: time, into: &output)
        return output
    }

    /// Un modificateur de droite sert aussi aux combinaisons : lui seul attend son relâchement pour arrêter les mains
    /// libres. fn les arrête dès l'enfoncement.
    private static func stopsOnRelease(_ config: HotkeyConfig) -> Bool {
        guard let modifier = LoneModifier(keyCode: config.keyCode) else { return false }
        return modifier != .function
    }

    /// Accord fini par une combinaison que l'accord lui-même n'a pas vue.
    private mutating func combine(at time: Int, into output: inout HotkeyOutput) {
        chordDown = false
        chordShortcut = nil
        output.merge(engine.combined(at: time))
    }

    /// Pendant une dictée seulement, ⇧ avec le raccourci compte comme le raccourci seul : en mains libres, ⇧ + fn arrête
    /// la dictée. Au repos, ⇧ + fn reste à l'app (sélection ⇧ fn ←) et ne démarre jamais rien.
    static func shortcutFlags(_ event: KeyEvent, config: HotkeyConfig) -> UInt64 {
        let required = required(config)
        guard config.capturing, !config.recording, required & ModifierMask.shift == 0, event.keyCode == config.keyCode,
              event.flags & ModifierMask.relevant == required | ModifierMask.shift else { return event.flags }
        return event.flags & ~ModifierMask.shift
    }

    /// Réveil prévu par le geste (seuil de maintien, fin de l'intervalle du double appui).
    public mutating func tick(at time: Int, keyStillDown: Bool) -> HotkeyOutput {
        var output = HotkeyOutput()
        output.merge(engine.tick(at: time, keyStillDown: keyStillDown))
        // Relâchement jamais reçu, abandonné par le geste : la touche est levée, l'appui suivant compte.
        if chordDown, !keyStillDown, engine.isIdle {
            chordDown = false
            chordShortcut = nil
        }
        return output
    }

    /// La dictée de ce geste est terminée autrement que par le geste lui-même.
    public mutating func endSession() {
        engine.endSession()
    }

    public mutating func externalToggleStarted() {
        engine.noteExternalToggleStart()
    }

    /// Après une coupure de l'écoute par macOS, des frappes ont pu se perdre : on recale l'état sur la touche réelle.
    /// Un relâchement perdu est rejoué, pour qu'une dictée en maintien ne reste pas ouverte.
    public mutating func resync(keyPhysicallyDown: Bool, at time: Int) -> HotkeyOutput {
        var output = HotkeyOutput()
        escapeSwallowed = false
        pasteKeyDown = nil
        if !keyPhysicallyDown { heldKey = nil }
        if chordDown, !keyPhysicallyDown {
            releaseChord(at: time, into: &output)
        }
        return output
    }

    /// Surveillance de l'écoute restée active : elle a pu ne rien recevoir sans que macOS la coupe (saisie
    /// sécurisée, écran verrouillé, autre session, veille). Un accord que la touche réelle ne tient plus est rendu
    /// comme un relâchement perdu. Un appui en attente est laissé à son réveil, qui lit déjà la touche ; Échap et
    /// « Coller la dernière dictée » gardent leurs règles.
    public mutating func reconcile(keyPhysicallyDown: Bool, at time: Int) -> HotkeyOutput {
        var output = HotkeyOutput()
        if chordDown, !keyPhysicallyDown, !engine.isPressPending {
            releaseChord(at: time, into: &output)
        }
        return output
    }

    /// L'écoute du clavier a été retirée (autorisation retirée dans Réglages Système) : plus aucune frappe ne sera
    /// vue. Le geste en cours, Échap et « Coller la dernière dictée » avalés sont oubliés sans effet ; l'app arrête
    /// elle-même la dictée qu'ils tenaient, en disant pourquoi. Écoute rendue, le premier appui compte.
    public mutating func listeningLost() {
        engine.forceIdle()
        chordDown = false
        chordShortcut = nil
        escapeSwallowed = false
        pasteKeyDown = nil
        heldKey = nil
    }

    /// Suite de la touche avalée par le raccourci : elle n'appartient à l'app qu'après son vrai relâchement.
    private mutating func followHeldKey(_ event: KeyEvent, pressed: Bool, into output: inout HotkeyOutput) {
        guard event.phase != .flags else { return }
        if event.keyCode == heldKey {
            if event.phase == .up {
                output.swallow = true
                heldKey = nil
            } else if event.autorepeat {
                output.swallow = true
            } else {
                // Relâchement perdu : un nouvel enfoncement repart de zéro.
                heldKey = nil
            }
        }
        if pressed { heldKey = event.keyCode }
    }

    /// Accord rendu sans son relâchement : un maintien s'arrête, un appui en attente est oublié sans rien démarrer.
    private mutating func releaseChord(at time: Int, into output: inout HotkeyOutput) {
        chordDown = false
        chordShortcut = nil
        output.merge(engine.releaseLost(at: time))
    }

    /// « Coller la dernière dictée » : touche et modificateurs exacts, une seule fois par enfoncement, jamais
    /// pendant l'enregistrement d'un raccourci. La combinaison exige ⌃, ⌥ ou ⌘ et jamais fn : fn enfoncé (dictée en
    /// maintien) l'empêche de se déclencher.
    private mutating func pasteShortcut(_ event: KeyEvent, config: HotkeyConfig) -> HotkeyOutput? {
        var output = HotkeyOutput()
        switch event.phase {
        case .down:
            if let held = pasteKeyDown, held == event.keyCode {
                if event.autorepeat {
                    output.swallow = true
                    return output
                }
                // Relâchement perdu : un nouvel enfoncement repart de zéro, la frappe n'est jamais avalée à tort.
                pasteKeyDown = nil
            }
            guard !config.recording, !event.autorepeat, let shortcut = config.paste,
                  shortcut.matches(keyCode: event.keyCode, flags: event.flags) else { return nil }
            pasteKeyDown = event.keyCode
            output.swallow = true
            output.pasteLast = true
            return output
        case .up:
            guard let held = pasteKeyDown, held == event.keyCode else { return nil }
            pasteKeyDown = nil
            output.swallow = true
            return output
        case .flags:
            return nil
        }
    }

    /// Échap annule la dictée qui écoute, sans atteindre l'app ; pendant la finalisation, il l'annule et reste à
    /// l'app. Jamais pendant l'enregistrement du raccourci, ni avec ⌘, ⌥, ⌃ ou ⇧ (⌘⌥Échap reste « Forcer à quitter »),
    /// sauf ceux du raccourci tenu : ⌥ droite enfoncée pour dicter ne doit pas empêcher d'annuler.
    private mutating func escape(_ event: KeyEvent, config: HotkeyConfig) -> HotkeyOutput? {
        var output = HotkeyOutput()
        switch event.phase {
        case .down:
            if escapeSwallowed {
                if event.autorepeat {
                    output.swallow = true
                    return output
                }
                // Relâchement perdu : un nouvel enfoncement repart de zéro, Échap n'est jamais avalé à tort.
                escapeSwallowed = false
            }
            let own = chordDown ? Self.required(config) : 0
            let modifiers = event.flags & PasteShortcut.modifierMask & ~own
            guard config.capturing || config.pending, !config.recording, !event.autorepeat, modifiers == 0 else { return nil }
            output.cancel = true
            if config.capturing {
                escapeSwallowed = true
                output.swallow = true
            }
            return output
        case .up:
            guard escapeSwallowed else { return nil }
            escapeSwallowed = false
            output.swallow = true
            return output
        case .flags:
            return nil
        }
    }

    /// Touche et modificateurs du raccourci de dictée, comparés comme ChordMatcher les lit.
    private struct Shortcut: Equatable, Sendable {
        var keyCode: Int
        var modifierFlags: UInt64

        init(_ config: HotkeyConfig) {
            keyCode = config.keyCode
            modifierFlags = config.modifierFlags & ModifierMask.relevant
        }
    }
}

private extension HotkeyOutput {
    mutating func merge(_ step: GestureStep) {
        effects += step.effects
        wake = .reschedule(step.nextWakeMilliseconds)
    }
}
