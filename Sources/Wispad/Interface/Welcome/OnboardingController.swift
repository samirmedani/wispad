import AppKit
import AVFoundation
import Foundation
import SwiftUI
import WispadCore

/// Frontières système de l'accueil : autorisations, Réglages Système, micro, relance. Les tests les remplacent.
@MainActor
struct OnboardingSystem {
    /// Lecture sur place, sans rien demander : juste après une action, dont l'écran montre l'effet aussitôt.
    var permissions: @MainActor () -> PermissionReading = { PermissionReading.read() }
    /// Lecture du sondage (deux fois par seconde pendant tout l'affichage), sur la file des autorisations : faite sur le fil
    /// principal, elle ferait sauter des images aux animations. Nil : `permissions`, sur place (macOS simulé dont les tests
    /// attendent l'effet dès le retour de `tick`).
    var pollPermissions: (@Sendable () async -> PermissionReading)? = {
        await PermissionReads.offMain { PermissionReading.read() }
    }
    var requestMicrophone: @MainActor () async -> Bool = { await PermissionCenter.requestMicrophone() }
    var requestControl: @MainActor () -> Void = { PermissionCenter.requestControl() }
    var openSettings: @MainActor (PermissionKind) -> Void = { PermissionCenter.openSettings(for: $0) }
    /// Les gestes à faire, par-dessus Réglages Système.
    var showGuide: @MainActor ([LocalizedStringKey]) -> Void = { GuidePanel.shared.show($0) { PermissionCenter.controlAccess() == .everywhere } }
    var openKeyboardSettings: @MainActor () -> Void = { PermissionCenter.openKeyboardSettings() }
    var relaunch: @MainActor () -> Void = { PermissionCenter.relaunch() }
    var reinstallKeyboard: @MainActor (AppModel) -> Void = { $0.hotkeys?.installTap() }
    /// L'écoute du clavier a reçu elle-même une frappe : le raccourci portera dans les autres apps.
    var keyboardHears: @MainActor (AppModel) -> Bool = { $0.hotkeys?.diagnosticState.hears == true }
    var inputDevices: @MainActor () -> [AudioInputDevice] = { AudioInputDevices.all() }
    var systemInput: @MainActor () -> AudioInputDevice? = { AudioInputDevices.systemDefault() }
    var makeMeter: @MainActor () -> any MicrophoneMetering = { MicrophoneMeter() }
    var fnUsage: @MainActor () -> Int? = { PermissionCenter.fnUsage() }
    var now: @MainActor () -> Date = { Date() }
}

/// État vivant de l'accueil. Chaque étape lit macOS ou l'app, et sa réussite est décidée par les fonctions pures de
/// `OnboardingFlow` (WispadCore). Rien de ce qui est dit, tapé ou collé n'est journalisé.
@MainActor
@Observable
final class OnboardingController {
    unowned let model: AppModel
    @ObservationIgnored var system: OnboardingSystem
    /// Rejoué depuis Réglages : on peut le quitter, et l'étape n'est pas mémorisée pour une relance.
    let replay: Bool
    /// Fenêtre fermée ou accueil quitté : le sondage s'arrête. La fenêtre fermée reste en mémoire avec sa vue, dont la
    /// tâche de sondage n'est pas forcément annulée par SwiftUI.
    private(set) var isSuspended = false
    /// Avance à chaque reprise : la vue relance son sondage à la réouverture, même sans avoir vu la suspension.
    private(set) var activation = 0

    private(set) var step: OnboardingStep
    /// Horloge du sondage (attentes du micro et de l'essai).
    private(set) var now: Date

    // Autorisations
    private(set) var microphoneAccess = PermissionState.notRequested
    private(set) var keyboard = KeyboardPermissions()
    @ObservationIgnored private var requested: Set<PermissionKind> = []
    private(set) var controlRequested = false
    /// L'écoute du clavier a reçu le raccourci à l'étape Partout.
    private(set) var shortcutArrived = false
    /// Lecture du sondage en route, hors du fil principal : pas d'autre tant qu'elle n'a pas répondu, même lente.
    @ObservationIgnored private(set) var pollingPermissions = false
    /// Numéro (`AppModel.startPermissionRead`) de la dernière lecture appliquée : une réponse partie avant ne l'efface pas.
    @ObservationIgnored private var appliedPermissionRead = 0

    // Micro
    private(set) var devices: [AudioInputDevice] = []
    private(set) var systemInput: AudioInputDevice?
    private(set) var detector = VoiceDetector()
    /// Dernier son entendu : il agite le trait.
    @ObservationIgnored private(set) var sound = SoundLevel.silence
    private(set) var meterFailed = false
    /// L'ouverture du micro du test a rendu la main.
    private(set) var meterOpened = false
    /// Ouverture du test en cours, à l'horloge : sans voix au bout de `MicrophoneCheck.silenceTimeout`, même sans aucun son
    /// reçu, l'écran dit quoi vérifier. Nil quand le test ne tourne pas.
    @ObservationIgnored private var meterStartedAt: Date?
    @ObservationIgnored private var meter: (any MicrophoneMetering)?
    @ObservationIgnored private var meterGeneration = 0

    // Essai
    private(set) var fnUsage: Int?
    /// Texte de l'essai : reste en mémoire le temps de l'écran, jamais enregistré ni journalisé.
    var trialText = ""
    @ObservationIgnored private var trialBaseline = ""
    /// Dictées terminées avant le début de l'essai : elles ne comptent pas.
    private var trialMark = 0
    private var trialOutcomeAt: Date?
    /// Une dictée est arrivée ; l'essai reste réussi jusqu'au prochain.
    private(set) var trialSucceeded = false
    /// Geste de dictée reçu pendant l'essai, pas encore suivi d'une écoute ni d'une issue.
    private var trialPressedAt: Date?
    /// Depuis quand la dictée ouvre le micro ou se termine, sans avancer (phase observée par le sondage).
    @ObservationIgnored private var stalledPhase: DictationPhase?
    @ObservationIgnored private var stalledSince: Date?

    init(model: AppModel, step: OnboardingStep = .welcome, replay: Bool = false, system: OnboardingSystem = OnboardingSystem()) {
        self.model = model
        self.step = step
        self.replay = replay
        self.system = system
        now = Date()
    }

    // MARK: - Progression

    func status(_ step: OnboardingStep) -> OnboardingStatus {
        switch step {
        case .welcome, .finish:
            return .todo
        case .microphone:
            return MicrophoneCheck.status(permission: microphoneAccess, hasInputDevice: !devices.isEmpty || systemInput != nil,
                                          meterFailed: meterFailed, detector: detector,
                                          listening: meterStartedAt.map { max(0, now.timeIntervalSince($0)) } ?? 0,
                                          meterStarted: meterOpened)
        case .key:
            return ProviderCheck.status(voice: voiceKeyCheck)
        case .trial:
            if trialSucceeded, !dictating { return .succeeded }
            return liveTrialStatus
        case .everywhere:
            switch reach {
            case .done: return .succeeded
            case .ask: return .todo
            case .waiting, .someApps, .pressKey, .deaf: return .inProgress
            }
        }
    }

    var currentStatus: OnboardingStatus { status(step) }
    var canContinue: Bool { !step.isChecked || currentStatus.isSucceeded }

    /// La voix est transcrite en ligne : il faut une clé.
    var needsKey: Bool { model.settings.voiceSource == .online }
    var nextStep: OnboardingStep? { OnboardingFlow.next(after: step, needsKey: needsKey) }
    var previousStep: OnboardingStep? {
        step == .finish ? nil : OnboardingFlow.previous(before: step, needsKey: needsKey)
    }

    func advance() {
        guard canContinue, let nextStep else { return }
        go(to: nextStep)
    }

    /// « Commencer » : une copie ouverte depuis son disque ou les Téléchargements se range d'abord dans Applications, puis
    /// reprend au micro. Une autorisation donnée à une copie provisoire se perdrait. Rangement impossible : l'écran dit
    /// pourquoi, et un second clic continue quand même.
    func begin() {
        guard !replay, model.mover.destination != nil, model.mover.failure == nil else { return advance() }
        model.settings.onboardingResume = OnboardingStep.microphone.rawValue
        model.saveSettings()
        Task { [model] in await model.mover.move() }
    }

    /// Partout refusé : Wispad dicte quand même, avec une combinaison ordinaire et le presse-papiers.
    func later() {
        guard step.allowsLater, let nextStep else { return }
        if step == .everywhere, keyboard.access != .everywhere {
            model.settings.limitedMode = true
            model.saveSettings()
        }
        go(to: nextStep)
    }

    func back() { previousStep.map(go) }

    func go(to next: OnboardingStep) {
        guard next != step else { return }
        leave(step)
        step = next
        if !replay {
            // Fin atteinte : la configuration est faite, même si Wispad est quitté avant « Terminer ».
            model.settings.onboardingCompleted = next == .finish
            model.settings.onboardingResume = next == .finish ? "" : next.rawValue
            model.saveSettings()
        }
        enter(next)
    }

    func finish(openSettings pane: SettingsPane? = nil) {
        model.completeOnboarding(opening: pane)
    }

    /// Fenêtre fermée ou accueil terminé : micro rendu, sondage arrêté.
    func suspend() {
        isSuspended = true
        leave(step)
    }

    /// Fenêtre (ré)affichée : l'étape courante reprend ses contrôles, et la vue son sondage. Une étape déjà réussie le
    /// reste.
    func resume() {
        isSuspended = false
        activation += 1
        enter(step, resuming: true)
    }

    /// Sondage de la vue : `tick` toutes les 0,5 s tant que la fenêtre est affichée.
    func poll(every interval: Duration = .milliseconds(500)) async {
        while !Task.isCancelled, !isSuspended {
            tick()
            try? await Task.sleep(for: interval)
        }
    }

    func tick() {
        now = system.now()
        pollPermissions()
        noteStall()
        noteTrialProgress()
        // Clé enregistrée restée sans résultat (vérification écartée, clé relue) : vérifiée, jamais « Vérification… »
        // affichée sans vérification en cours.
        if step == .key { checkStoredKeys(retryingInconclusive: false) }
        if step == .trial { fnUsage = system.fnUsage() }
    }

    private func enter(_ step: OnboardingStep, resuming: Bool = false) {
        now = system.now()
        refreshPermissions()
        switch step {
        // L'accès lu à l'instant a pu déjà lancer le test : le micro ne s'ouvre pas deux fois.
        case .microphone: if meter == nil { startMicrophoneTest(keepingVoice: resuming) }
        case .key: checkStoredKeys()
        case .trial:
            fnUsage = system.fnUsage()
            // Une dictée arrivée pendant que la fenêtre était fermée compte aussi.
            if resuming { noteTrialProgress() }
            if !resuming || !trialSucceeded { beginTrial() }
        case .everywhere: system.reinstallKeyboard(model)
        case .welcome, .finish: break
        }
    }

    private func leave(_ step: OnboardingStep) {
        if step == .microphone { stopMicrophoneTest() }
        model.stopRecordingShortcuts()
    }

    // MARK: - Autorisations

    var reach: ReachState {
        ReachState.of(keyboard, reaches: model.keyboardReach == .everywhere, pressed: shortcutArrived, requested: controlRequested)
    }

    /// Relecture sur place, juste après une action (Autoriser, étape suivante, fenêtre rouverte).
    func refreshPermissions() {
        let serial = model.startPermissionRead()
        apply(system.permissions(), read: serial)
    }

    /// Lecture du sondage, faite hors du fil principal et jamais deux à la fois. Sa réponse s'applique à son arrivée, sauf
    /// si une lecture partie après elle a déjà été appliquée ou si la fenêtre s'est fermée entre-temps.
    private func pollPermissions() {
        guard let read = system.pollPermissions else { return refreshPermissions() }
        guard !pollingPermissions else { return }
        pollingPermissions = true
        let serial = model.startPermissionRead()
        Task { [weak self] in
            let reading = await read()
            guard let self else { return }
            self.pollingPermissions = false
            if !self.isSuspended { self.apply(reading, read: serial) }
        }
    }

    private func apply(_ reading: PermissionReading, read serial: Int) {
        guard serial > appliedPermissionRead else { return }
        appliedPermissionRead = serial
        let microphone = microphoneAccess
        let fresh = PermissionState.microphone(granted: reading.microphone == .authorized,
                                               denied: reading.microphone == .denied || reading.microphone == .restricted,
                                               requested: requested.contains(.microphone))
        if microphone != fresh {
            microphoneAccess = fresh
            followMicrophone(from: microphone)
        }
        let access = keyboard.access
        if keyboard != reading.keyboard { keyboard = reading.keyboard }
        model.applyTrust(reading.keyboard, read: serial)
        guard access != reading.keyboard.access else { return }
        if reading.keyboard.access == .everywhere {
            // L'écoute s'installe sans attendre sa vérification, et l'accueil repasse devant Réglages Système.
            system.reinstallKeyboard(model)
            if controlRequested, step == .everywhere, !isSuspended { model.open(.welcome) }
        } else {
            shortcutArrived = false
        }
    }

    /// Accès au micro donné ou retiré pendant l'étape : le test repart, ou rend le micro (il n'entendrait que du silence).
    private func followMicrophone(from previous: PermissionState) {
        guard step == .microphone, !isSuspended else { return }
        if microphoneAccess == .granted {
            startMicrophoneTest()
        } else if previous == .granted {
            stopMicrophoneTest()
        }
    }

    func requestMicrophone() {
        if microphoneAccess == .denied { return openSettings(.microphone) }
        requested.insert(.microphone)
        Task { [weak self] in
            guard let self else { return }
            _ = await system.requestMicrophone()
            refreshPermissions()
        }
        refreshPermissions()
    }

    /// Jusqu'à macOS 27.2, la demande ouvre une fenêtre du système. Ensuite elle n'affiche rien, mais fait apparaître Wispad
    /// sous le bouton + de Réglages Système.
    func requestControl() {
        let first = !controlRequested
        controlRequested = true
        system.requestControl()
        if !first || ControlGuide.current == .overrides { system.openSettings(.control) }
        system.showGuide(ControlGuide.current.steps(.current))
        refreshPermissions()
    }

    func openSettings(_ kind: PermissionKind) {
        system.openSettings(kind)
    }

    /// Relance (surveillance de l'entrée rétablie) : l'accueil reprendra au même endroit.
    func relaunch() {
        model.settings.onboardingResume = step.rawValue
        model.saveSettings()
        system.relaunch()
    }

    // MARK: - Raccourci

    var shortcutIsFn: Bool { model.settings.keyCode == ChordMatcher.functionKeyCode }

    /// Le réglage macOS « Touche fn/🌐 » mérite d'être signalé.
    var fnSettingMatters: Bool { FunctionKey.settingMatters(shortcutIsFn: shortcutIsFn, usage: fnUsage) }

    func openKeyboardSettings() {
        system.openKeyboardSettings()
    }

    /// Effets du raccourci, avant la dictée. Vrai : aucune dictée ne démarre. Seuls l'essai et la fin dictent ; à l'étape
    /// Partout, l'appui prouve que la touche arrive.
    func takesShortcut(_ output: HotkeyOutput) -> Bool {
        guard !isSuspended else { return false }
        switch step {
        case .welcome, .microphone, .key:
            return true
        case .everywhere:
            if output.pressedAt != nil, keyboard.access == .everywhere, system.keyboardHears(model) { shortcutArrived = true }
            return true
        case .trial:
            guard model.voiceObstacle == nil else { return true }
            if output.effects.contains(where: { $0 == .startPushToTalk || $0 == .startToggle }) { noteTrialPress() }
            return false
        case .finish:
            return false
        }
    }

    // MARK: - Micro

    var effectiveMicrophoneUID: String? {
        let saved = model.settings.microphoneUID
        return InputDeviceChoice.effectiveUID(saved: saved.isEmpty ? nil : saved, available: devices.map(\.uid))
    }

    /// Ouvre le micro choisi pour le trait. Seul le niveau en sort : rien n'est enregistré ni envoyé.
    /// `keepingVoice` : fenêtre rouverte, une voix déjà entendue reste acquise tant que l'accès au micro est accordé.
    func startMicrophoneTest(keepingVoice: Bool = false) {
        stopMicrophoneTest()
        devices = system.inputDevices()
        systemInput = system.systemInput()
        if !keepingVoice || !detector.detected || microphoneAccess != .granted { detector = VoiceDetector() }
        meterFailed = false
        meterOpened = false
        guard microphoneAccess == .granted, !devices.isEmpty || systemInput != nil else { return }
        let meter = system.makeMeter()
        self.meter = meter
        meterGeneration += 1
        let generation = meterGeneration
        meterStartedAt = system.now()
        let uid = effectiveMicrophoneUID
        Task { [weak self] in
            do {
                try await meter.start(deviceUID: uid) { [weak self] sound in
                    guard let self, self.meterGeneration == generation else { return }
                    self.sound = sound
                    // Une fois la voix entendue, plus rien à compter.
                    if !self.detector.detected { self.detector.add(level: sound.decibels, seconds: sound.seconds) }
                }
                guard let self, self.meterGeneration == generation else {
                    meter.stop()
                    return
                }
                self.meterOpened = true
            } catch {
                guard let self, self.meterGeneration == generation else { return }
                self.meterFailed = true
            }
        }
    }

    func stopMicrophoneTest() {
        meterGeneration += 1
        meter?.stop()
        meter = nil
        meterStartedAt = nil
        sound = .silence
    }

    /// Autre micro : retenu pour les dictées, et le test recommence avec lui.
    func selectMicrophone(_ uid: String) {
        model.settings.microphoneUID = uid
        model.saveSettings()
        startMicrophoneTest()
    }

    // MARK: - Clé

    var voiceAccount: String { model.settings.provider.rawValue }

    var voiceKeyCheck: KeyCheck {
        if let check = model.keyChecks[voiceAccount] { return check }
        return model.hasKey(account: voiceAccount) ? .verifying : .missing
    }

    /// La clé déjà enregistrée est revérifiée chez son fournisseur, sans être réécrite : sans résultat et, sauf
    /// `retryingInconclusive` faux (sondage), quand la vérification n'a pas abouti (pas de réseau, réponse inattendue). Un
    /// résultat net (valide, refusée) est gardé.
    func checkStoredKeys(retryingInconclusive: Bool = true) {
        guard model.hasKey(account: voiceAccount) else { return }
        switch model.keyChecks[voiceAccount] {
        case nil: break
        case .offline?, .unverified?: guard retryingInconclusive else { return }
        case .missing?, .verifying?, .valid?, .rejected?, .notSaved?: return
        }
        retryVoiceKey()
    }

    func retryVoiceKey() {
        let account = voiceAccount
        Task { [model] in await model.recheckStoredKey(account) }
    }

    // MARK: - Essai

    var dictating: Bool {
        switch model.coordinator.phase {
        case .starting, .listening, .finishing: return true
        case .idle, .failure: return false
        }
    }

    /// Dernière dictée terminée depuis le début de l'essai.
    private var trialCompletion: AppModel.DictationCompletion? {
        guard let completion = model.lastCompletion, completion.serial > trialMark else { return nil }
        return completion
    }

    private var trialTextArrived: Bool {
        let text = trialText.trimmingCharacters(in: .whitespacesAndNewlines)
        return !text.isEmpty && text != trialBaseline.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var voiceRoute: VoiceRoute {
        needsKey ? model.dependencies.isOnline() ? .online : .disconnected : .mac
    }

    private var liveTrialStatus: OnboardingStatus {
        let current = now
        func since(_ date: Date?) -> Double? { date.map { max(0, current.timeIntervalSince($0)) } }
        return TrialCheck.status(dictating: dictating, outcome: trialCompletion?.outcome, route: voiceRoute, textArrived: trialTextArrived,
                                 waited: since(trialOutcomeAt) ?? 0, stalled: since(stalledSince) ?? 0, sincePress: since(trialPressedAt))
    }

    /// Le texte déjà écrit et les dictées déjà finies ne comptent plus.
    func beginTrial() {
        trialMark = model.lastCompletion?.serial ?? 0
        trialBaseline = trialText
        trialOutcomeAt = nil
        trialSucceeded = false
        trialPressedAt = nil
    }

    func dictationStarted() {
        if step == .trial { beginTrial() }
    }

    /// Le raccourci vient de demander une dictée pendant l'essai : l'attente commence, avec un délai maximal
    /// (`TrialCheck.startGrace`) si l'écoute ne s'ouvre pas.
    private func noteTrialPress() {
        guard !dictating else { return }
        beginTrial()
        trialPressedAt = system.now()
    }

    /// Ouverture du micro ou fin de dictée qui n'avance plus : mesurée pour le délai maximal de l'essai.
    private func noteStall() {
        let phase = model.coordinator.phase
        switch phase {
        case .starting, .finishing:
            if stalledPhase != phase {
                stalledPhase = phase
                stalledSince = system.now()
            }
        case .idle, .listening, .failure:
            stalledPhase = nil
            stalledSince = nil
        }
    }

    /// La dictée vise Wispad lui-même, pendant l'essai : son texte s'écrit directement sur la page, sans ⌘V ni lecture
    /// d'accessibilité de sa propre fenêtre.
    func acceptsDictation(targetPID: pid_t?) -> Bool {
        step == .trial && targetPID == ProcessInfo.processInfo.processIdentifier
    }

    /// Texte final de la dictée, à la suite du précédent.
    func receiveDictation(_ text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        if let last = trialText.last, !last.isWhitespace { trialText += " " }
        trialText += text
    }

    func noteTrialProgress() {
        guard step == .trial else { return }
        if trialCompletion != nil, trialOutcomeAt == nil { trialOutcomeAt = system.now() }
        if !trialSucceeded, liveTrialStatus.isSucceeded { trialSucceeded = true }
    }
}
