import AppKit
import CoreGraphics
import Foundation
import Testing
@testable import WispadApp
@testable import WispadCore

// Autorisations retirées dans Réglages Système pendant que Wispad tourne, au repos ou en pleine dictée, puis
// rendues : rien ne plante ni ne reste bloqué, la bulle dit pourquoi, et aucune relecture ne s'emballe. Tout est
// simulé : aucune vraie écoute du clavier, aucun micro, aucun collage, aucune autorisation demandée.

// MARK: - Écoute du clavier

/// macOS simulé pour l'écoute du clavier : autorisations, création des écoutes (de vrais ports Mach, sans
/// événement), coupures et réarmements.
private final class FakeTapSystem: @unchecked Sendable {
    @Guarded var permissions = KeyboardPermissions.all
    /// Lectures complètes, surveillance des entrées comprise : une question au démon des autorisations de macOS.
    @Guarded var fullReads = 0
    /// macOS accepte de créer une écoute.
    @Guarded var creatable = true
    @Guarded var creations = 0
    @Guarded var enables = 0
    @Guarded var ports: [CFMachPort] = []
    @Guarded private var disabled: Set<ObjectIdentifier> = []
    @Guarded var secure = false

    var system: KeyboardTapSystem {
        var system = KeyboardTapSystem()
        system.permissions = { [self] in
            fullReads += 1
            return permissions
        }
        system.trusted = { [self] in permissions.access != .none }
        system.create = { [self] _ in
            creations += 1
            guard creatable else { return nil }
            var context = CFMachPortContext(version: 0, info: nil, retain: nil, release: nil, copyDescription: nil)
            guard let port = CFMachPortCreate(kCFAllocatorDefault, { _, _, _, _ in }, &context, nil) else { return nil }
            ports.append(port)
            return port
        }
        system.isEnabled = { [self] port in !disabled.contains(ObjectIdentifier(port)) }
        system.enable = { [self] port in
            enables += 1
            disabled.remove(ObjectIdentifier(port))
        }
        system.keyIsDown = { _ in false }
        system.secureInput = { [self] in secure }
        system.secureInputHolder = { nil }
        system.shortcutChanged = { _ in }
        return system
    }

    /// macOS coupe l'écoute (lenteur, saisie sécurisée, autorisation retirée).
    func cut(_ port: CFMachPort) {
        disabled.insert(ObjectIdentifier(port))
    }
}

/// Ce que l'écoute transmet à l'app.
private final class TapOutputs: @unchecked Sendable {
    @Guarded var delivered: [HotkeyOutput] = []
    @Guarded var reaches: [KeyboardReach] = []
    var presses: Int { delivered.filter { $0.pressedAt != nil }.count }
}

private func makeTap(_ fake: FakeTapSystem, _ outputs: TapOutputs) -> KeyboardTap {
    KeyboardTap(deliver: { outputs.delivered.append($0) }, reachChanged: { outputs.reaches.append($0) }, system: fake.system)
}

/// fn enfoncée ou relâchée, telle que l'écoute la reçoit.
private func fnEvent(down: Bool) throws -> CGEvent {
    let event = try #require(CGEvent(source: nil))
    event.type = .flagsChanged
    event.flags = down ? .maskSecondaryFn : []
    event.setIntegerValueField(.keyboardEventKeycode, value: Int64(ChordMatcher.functionKeyCode))
    return event
}

private func letter(down: Bool = true) throws -> CGEvent {
    let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: down))
    event.flags = []
    return event
}

/// L'écoute est menée sans son fil : installée, vérifiée (surveillance de 3 s) et appelée tout de suite.
struct KeyboardTapPermissionTests {
    private let deaf = KeyboardPermissions(access: .everywhere, listenRefused: true)
    private let none = KeyboardPermissions()

    @Test func aTapCutAfterItsAccessIsWithdrawnIsNeverRearmedAndComesBackWithIt() throws {
        let fake = FakeTapSystem()
        let outputs = TapOutputs()
        let tap = makeTap(fake, outputs)
        tap.reinstall()
        let first = try #require(fake.ports.first)
        #expect(tap.diagnosticState.listening == .enabled)
        #expect(outputs.reaches == [.everywhere])
        let armed = fake.enables
        // Accès retiré : macOS coupe l'écoute et le signale.
        fake.permissions = none
        fake.cut(first)
        _ = tap.heard(.tapDisabledByUserInput, try #require(CGEvent(source: nil)))
        // Jamais réarmée (elle retiendrait les frappes de tout le Mac) : retirée, l'app est prévenue une fois.
        #expect(fake.enables == armed)
        #expect(!CFMachPortIsValid(first))
        #expect(tap.diagnosticState.listening == .unavailable)
        #expect(outputs.reaches == [.everywhere, .ownWindows(none)])
        // Une heure de surveillance toutes les 3 s, accès toujours retiré : rien n'est réarmé ni retenté.
        for _ in 0..<1_200 { tap.checkTap() }
        #expect(fake.enables == armed && fake.creations == 1)
        #expect(outputs.reaches.count == 2)
        // Accès rendu : l'écoute est réinstallée à la vérification suivante, sans relancer Wispad.
        fake.permissions = .all
        tap.checkTap()
        tap.checkTap()
        #expect(fake.creations == 2)
        #expect(tap.diagnosticState.listening == .enabled)
        #expect(outputs.reaches.last == .everywhere)
    }

    /// Le retrait se voit à la vérification suivante, sans attendre que macOS coupe l'écoute.
    @Test func aStillActiveTapIsRemovedAsSoonAsTheAccessIsGone() throws {
        let fake = FakeTapSystem()
        let outputs = TapOutputs()
        let tap = makeTap(fake, outputs)
        tap.reinstall()
        let first = try #require(fake.ports.first)
        fake.permissions = none
        tap.checkTap()
        #expect(!CFMachPortIsValid(first))
        #expect(outputs.reaches.last == .ownWindows(none))
        #expect(fake.creations == 1)
        // « Autoriser » dans Réglages avant que l'accès ne revienne : rien n'est créé.
        tap.reinstall()
        #expect(fake.creations == 1)
    }

    @Test func aRefusedListeningIsSeenOnceMacOSCutsOrInvalidatesTheTap() throws {
        let fake = FakeTapSystem()
        let outputs = TapOutputs()
        let tap = makeTap(fake, outputs)
        tap.reinstall()
        let first = try #require(fake.ports.first)
        // Surveillance de l'entrée refusée, écoute laissée active par macOS : pendant qu'elle retient les frappes, la
        // question lente n'est pas posée, l'écoute continue.
        fake.permissions = deaf
        tap.checkTap()
        #expect(CFMachPortIsValid(first))
        fake.cut(first)
        tap.checkTap()
        #expect(!CFMachPortIsValid(first))
        #expect(outputs.reaches.last == .ownWindows(deaf))
        #expect(fake.creations == 1)
        // Rendue, puis refusée encore pendant que macOS invalide l'écoute : elle n'est pas recréée sans elle.
        fake.permissions = .all
        tap.checkTap()
        #expect(fake.creations == 2)
        fake.permissions = deaf
        let second = try #require(fake.ports.last)
        CFMachPortInvalidate(second)
        tap.checkTap()
        #expect(fake.creations == 2)
        #expect(outputs.reaches == [.everywhere, .ownWindows(deaf), .everywhere, .ownWindows(deaf)])
    }

    @Test func anActiveTapIsCheckedWithoutAskingMacOSTheSlowQuestion() throws {
        let fake = FakeTapSystem()
        let tap = makeTap(fake, TapOutputs())
        tap.reinstall()
        let port = try #require(fake.ports.first)
        let reads = fake.fullReads
        // Une heure de surveillance toutes les 3 s, écoute active : chaque frappe du Mac attend ce fil, aucune
        // question au démon des autorisations (une dizaine de millisecondes chacune).
        for _ in 0..<1_200 { tap.checkTap() }
        #expect(fake.fullReads == reads && fake.creations == 1)
        // Coupée par macOS, elle ne retient plus rien : la lecture complète reprend, puis elle est réarmée.
        fake.cut(port)
        tap.checkTap()
        #expect(fake.fullReads == reads + 1)
        #expect(CFMachPortIsValid(port) && tap.diagnosticState.listening == .enabled)
    }

    @Test func cutsByMacOSAreStillRearmedWhileThePermissionsStay() throws {
        let fake = FakeTapSystem()
        let outputs = TapOutputs()
        let tap = makeTap(fake, outputs)
        tap.reinstall()
        let port = try #require(fake.ports.first)
        // Lenteur ou saisie sécurisée : réarmée aussitôt.
        fake.cut(port)
        _ = tap.heard(.tapDisabledByTimeout, try #require(CGEvent(source: nil)))
        #expect(fake.enables == 2)
        #expect(tap.diagnosticState.recoveries == 1)
        // Coupée sans le dire (veille) : la surveillance la réarme.
        fake.cut(port)
        tap.checkTap()
        #expect(fake.enables == 3)
        #expect(tap.diagnosticState.recoveries == 2)
        #expect(CFMachPortIsValid(port) && fake.creations == 1)
        #expect(outputs.reaches == [.everywhere])
    }

    /// macOS accepterait une écoute sans accès, ou avec quelques apps seulement, mais elle ne recevrait rien : aucune n'est
    /// créée. Un refus enregistré à cette occasion la rendrait sourde même une fois l'accès donné.
    @Test func noTapIsEverCreatedWithoutTheWholeAccess() {
        let fake = FakeTapSystem()
        let outputs = TapOutputs()
        let tap = makeTap(fake, outputs)
        for access in [ControlAccess.none, .someApps] {
            fake.permissions = KeyboardPermissions(access: access)
            tap.reinstall()
            for _ in 0..<10 { tap.checkTap() }
            #expect(outputs.reaches.last == .ownWindows(KeyboardPermissions(access: access)))
        }
        #expect(fake.creations == 0)
        #expect(outputs.reaches.count == 2)
        #expect(tap.diagnosticState.listening == .unavailable)
    }

    @Test func aGestureHeldWhenTheListeningIsWithdrawnNeverDeadensTheNextPress() throws {
        let fake = FakeTapSystem()
        let outputs = TapOutputs()
        let tap = makeTap(fake, outputs)
        tap.reinstall()
        let first = try #require(fake.ports.first)
        _ = tap.heard(.flagsChanged, try fnEvent(down: true))
        #expect(outputs.presses == 1)
        // Accès retiré, puis fn relâchée sans que rien ne soit vu, puis accès rendu.
        fake.permissions = none
        fake.cut(first)
        tap.checkTap()
        fake.permissions = .all
        tap.checkTap()
        // L'appui suivant compte : le geste en cours a été oublié avec l'écoute retirée.
        _ = tap.heard(.flagsChanged, try fnEvent(down: true))
        #expect(outputs.presses == 2)
    }

    // MARK: Fenêtres de Wispad

    /// Sans aucune autorisation, le raccourci répond dans les fenêtres de Wispad : c'est là qu'on dicte la première fois.
    @Test func theShortcutWorksInWispadsOwnWindowsWithoutAnyPermission() throws {
        let fake = FakeTapSystem()
        fake.permissions = none
        let outputs = TapOutputs()
        let tap = makeTap(fake, outputs)
        tap.reinstall()
        #expect(tap.windowReceived(try fnEvent(down: true)))
        #expect(outputs.presses == 1)
        #expect(tap.windowReceived(try fnEvent(down: false)))
        // Une lettre reste à la fenêtre.
        #expect(!tap.windowReceived(try letter()))
        #expect(outputs.reaches == [.ownWindows(none)])
    }

    /// L'écoute passe avant les fenêtres : une frappe qu'elle a entendue n'est pas comptée deux fois.
    @Test func aKeyTheTapHeardIsNotTakenTwice() throws {
        let fake = FakeTapSystem()
        let outputs = TapOutputs()
        let tap = makeTap(fake, outputs)
        tap.reinstall()
        let press = try fnEvent(down: true)
        #expect(tap.heard(.flagsChanged, press) == nil)
        #expect(tap.diagnosticState.hears)
        #expect(!tap.windowReceived(press))
        #expect(outputs.presses == 1)
    }

    /// Écoute en place mais muette (ancien refus de la surveillance de l'entrée, que macOS ne dit pas) : deux frappes vues
    /// par une fenêtre et pas par elle, et Wispad le sait. Un champ sécurisé, lui, est normal.
    @Test func aDeafTapIsFoundOutByComparingWithTheWindow() throws {
        let fake = FakeTapSystem()
        let outputs = TapOutputs()
        let tap = makeTap(fake, outputs)
        tap.reinstall()
        fake.secure = true
        for _ in 0..<5 { _ = tap.windowReceived(try letter()) }
        #expect(outputs.reaches == [.everywhere])
        fake.secure = false
        _ = tap.windowReceived(try letter())
        #expect(outputs.reaches == [.everywhere])
        _ = tap.windowReceived(try letter(down: false))
        #expect(outputs.reaches == [.everywhere, .ownWindows(deaf)])
        // Elle entend enfin : tout est rentré dans l'ordre.
        _ = tap.heard(.keyDown, try letter())
        #expect(outputs.reaches.last == .everywhere)
    }
}

// MARK: - Dictée en cours

/// Lectures d'autorisation bloquantes : sur leur file GCD, jamais sur un fil de Swift concurrency, que les minuteries
/// de la dictée partagent (le 14 octobre, une lecture réelle par dictée de test y figeait une dictée sur la CI).
struct PermissionReadsTests {
    @Test func blockingPermissionReadsRunOnTheirOwnQueue() async {
        let label = await PermissionReads.offMain { String(cString: __dispatch_queue_get_label(nil)) }
        #expect(label == "wispad.autorisations")
    }
}

private final class FakeAudio: GatedAudioRecording, @unchecked Sendable {
    @Guarded var onPCM: (@Sendable (Data) -> Void)?
    @Guarded var bands = Array(repeating: Float(0), count: SpectrumAnalyzer.bandCount)
    @Guarded var isRunning = false
    @Guarded var url: URL?
    /// Démarrage retenu jusqu'à sa résolution (micro lent à s'ouvrir).
    @Guarded var startGate: AsyncResult<Void>?
    @Guarded var onStarting: (@Sendable () -> Void)?

    func start(directory: URL) async throws -> URL {
        onStarting?()
        if let startGate { try await startGate.value() }
        isRunning = true
        let url = directory.appendingPathComponent(UUID().uuidString + ".wav")
        try Data(repeating: 0, count: 128).write(to: url)
        self.url = url
        onPCM?(Data(repeating: 0, count: 1_024))
        return url
    }

    func stop() -> (url: URL?, duration: Double) {
        isRunning = false
        return (url, 2)
    }
}

private final class FakeStream: SpeechStreaming, @unchecked Sendable {
    @Guarded var onPartial: (@Sendable (String) -> Void)?
    func start() async throws {}
    func send(_ data: Data) {}
    func finish() async throws -> StreamFinish { StreamFinish(text: "Phrase de test.", endingFinalized: true) }
    func cancel() {}
}

/// Accès au micro tel que macOS le dirait, et nombre de relectures.
private final class MicrophoneAccess: @unchecked Sendable {
    @Guarded var granted = true
    @Guarded var reads = 0
}

@MainActor
private func waitFor(_ condition: () -> Bool, seconds: Double = 15) async -> Bool {
    let deadline = Date().addingTimeInterval(seconds)
    while !condition() {
        if Date() > deadline { return false }
        try? await Task.sleep(nanoseconds: 10_000_000)
    }
    return true
}

@MainActor
private final class DictationFixture {
    let directory: URL
    let audio = FakeAudio()
    let access = MicrophoneAccess()
    var inserted: [String] = []
    var copied: [String] = []
    var cues: [DictationCue] = []
    /// Ce que dit l'insertion.
    var status: InsertionStatus = .inserted
    /// Le curseur est dans un champ de texte au premier plan ; `startsInField` : la dictée commence dans un champ.
    var focusText = false
    var startsInField = false
    /// L'app n'a jamais lu le collage.
    var pasteIgnored = false
    /// Clics dans une autre app (numéro du dernier) ; `clickFocuses` : le clic a placé le curseur dans un champ.
    var clicks = 0
    var clickFocuses = false
    var model: AppModel!

    init() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("wispad-permissions-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var deps = AppDependencies()
        deps.loadKey = { "fixture-" + $0 }
        deps.saveKey = { _, _ in true }
        deps.refreshKeys = { true }
        deps.requestMicrophone = { true }
        deps.microphoneAuthorized = { [access] in
            access.reads += 1
            return access.granted
        }
        deps.captureContext = { [weak self] in
            let context = DictationContext()
            context.pid = 4242
            context.startedInTextField = self?.startsInField ?? false
            return (context, Task { nil })
        }
        deps.focusTakesText = { [weak self] in self?.focusText ?? false }
        deps.clickSerial = { [weak self] in self?.clicks ?? 0 }
        deps.focusInputAtClick = { [weak self] in self?.clickFocuses ?? false }
        deps.frontmostApp = { let context = DictationContext(); context.pid = 5151; return context }
        deps.makeCapture = { [audio] in audio }
        deps.makeSession = { _ in FakeStream() }
        deps.transcribe = { _, _ in "Phrase de test." }
        deps.clean = { text, _, _, _ in CleanupOutcome(text: text) }
        deps.copyText = { [weak self] in self?.copied.append($0) }
        deps.playCue = { [weak self] cue, _ in self?.cues.append(cue) }
        deps.muteOutput = { _, _ in }
        deps.restoreOutput = {}
        deps.watchCorrections = { _, _, _, _ in }
        deps.systemShortcuts = { [] }
        deps.insert = { [weak self] text, context, shouldProceed, _ in
            guard let self, shouldProceed() else { return .cancelled }
            self.inserted.append(text)
            context.pasteIgnored = self.pasteIgnored
            return self.status
        }
        model = try AppModel(supportDirectory: directory, settings: AppSettings(), dependencies: deps)
        model.overlay.displaysPanel = false
        model.coordinator.microphoneAccessInterval = 0.02
    }

    func dispose() {
        model.coordinator.cancel()
        try? FileManager.default.removeItem(at: directory)
    }
}

@MainActor
@Suite(.serialized)
struct DictationPermissionTests {
    @Test func inputMonitoringWithdrawnDuringHandsFreeEndsTheDictationAndSaysWhy() async throws {
        let f = try DictationFixture()
        defer { f.dispose() }
        let coordinator = f.model.coordinator
        await coordinator.begin(.toggle)
        #expect(coordinator.phase == .listening(.toggle))
        // Ni le raccourci ni Échap n'atteindraient plus cette dictée : elle s'arrête, la bulle dit pourquoi.
        let withdrawn = KeyboardPermissions(access: .everywhere, listenRefused: true)
        coordinator.keyboardLost(withdrawn)
        let message = DictationCoordinator.keyboardLostMessage(withdrawn)
        #expect(message == "macOS ne transmet plus ta touche : dictée arrêtée")
        #expect(coordinator.phase == .failure(message))
        #expect(!coordinator.failureOffersHistory)
        #expect(!f.audio.isRunning)
        #expect(!coordinator.isMetering)
        // Ce qui a été dit avant est transcrit et collé, comme si on avait terminé.
        let pasted = await waitFor { f.inserted == ["Phrase de test."] }
        #expect(pasted)
        #expect(coordinator.phase == .failure(message))
        // Le raccourci (ou le menu) relance aussitôt une dictée ; un signal tardif au repos ne fait rien.
        coordinator.dismissFailure()
        coordinator.keyboardLost(withdrawn)
        #expect(coordinator.phase == .idle)
        await coordinator.begin(.toggle)
        #expect(coordinator.phase == .listening(.toggle))
    }

    @Test func accessibilityWithdrawnDuringAHoldEndsTheDictationAndSaysWhy() async throws {
        let f = try DictationFixture()
        defer { f.dispose() }
        let coordinator = f.model.coordinator
        await coordinator.begin(.pushToTalk)
        let withdrawn = KeyboardPermissions()
        coordinator.keyboardLost(withdrawn)
        #expect(coordinator.phase == .failure("Accès aux autres apps retiré : dictée arrêtée"))
        #expect(!f.audio.isRunning)
        let pasted = await waitFor { f.inserted.count == 1 }
        #expect(pasted)
    }

    @Test(.timeLimit(.minutes(1)))
    func keyboardWithdrawnWhileTheMicrophoneOpensAbandonsTheDictation() async throws {
        let f = try DictationFixture()
        defer { f.dispose() }
        let (entered, gate) = f.audio.holdStart(for: f.model.coordinator)
        let coordinator = f.model.coordinator
        let begin = Task { await coordinator.begin(.toggle) }
        try await entered.value()
        #expect(coordinator.phase == .starting)
        let withdrawn = KeyboardPermissions(access: .everywhere, listenRefused: true)
        coordinator.keyboardLost(withdrawn)
        #expect(coordinator.phase == .failure(DictationCoordinator.keyboardLostMessage(withdrawn)))
        // Le micro qui finit par s'ouvrir se referme : rien n'est enregistré, transcrit ni collé.
        gate.resolve(.success(()))
        await begin.value
        #expect(!f.audio.isRunning)
        #expect(f.inserted.isEmpty)
        let audio = try #require(f.audio.url)
        #expect(!FileManager.default.fileExists(atPath: audio.path))
    }

    @Test func microphoneAccessWithdrawnDuringTheDictationEndsItAndSaysWhy() async throws {
        let f = try DictationFixture()
        defer { f.dispose() }
        let coordinator = f.model.coordinator
        await coordinator.begin(.toggle)
        #expect(coordinator.phase == .listening(.toggle))
        // Surveillance armée : la première lecture (hors du fil principal) a vu l'accès accordé, la suivante est faite.
        let armed = await waitFor { f.access.reads >= 2 }
        #expect(armed)
        // macOS ne coupe pas le moteur : il ne livre plus que du silence. La relecture de l'accès arrête la dictée.
        f.access.granted = false
        let stopped = await waitFor { coordinator.phase == .failure(DictationCoordinator.microphoneRevokedMessage) }
        #expect(stopped)
        #expect(DictationCoordinator.microphoneRevokedMessage == "Accès au micro retiré : dictée arrêtée")
        #expect(!coordinator.failureOffersHistory)
        #expect(!f.audio.isRunning)
        #expect(!coordinator.isMetering)
        #expect(f.cues.contains(.stop))
        // Ce qui a été dit avant le retrait est transcrit et collé.
        let pasted = await waitFor { f.inserted == ["Phrase de test."] }
        #expect(pasted)
        // Plus aucune relecture une fois la dictée arrêtée.
        let reads = f.access.reads
        try await Task.sleep(nanoseconds: 150_000_000)
        #expect(f.access.reads == reads)
    }

    @Test func microphoneAccessIsReadOnlyWhileListeningAndNeverAsked() async throws {
        let f = try DictationFixture()
        defer { f.dispose() }
        let coordinator = f.model.coordinator
        #expect(f.access.reads == 0)
        await coordinator.begin(.toggle)
        let watched = await waitFor { f.access.reads >= 3 }
        #expect(watched)
        #expect(coordinator.phase == .listening(.toggle))
        await coordinator.end()
        #expect(f.inserted == ["Phrase de test."])
        // Une lecture partie juste avant l'arrêt (hors du fil principal) peut encore se terminer : ensuite, plus rien.
        try await Task.sleep(nanoseconds: 50_000_000)
        let reads = f.access.reads
        try await Task.sleep(nanoseconds: 150_000_000)
        #expect(f.access.reads == reads)
        // Accès jamais accordé au départ (lecture refusée par macOS) : une seule lecture, hors du fil principal, puis
        // rien n'est surveillé.
        f.access.granted = false
        let before = f.access.reads
        await coordinator.begin(.toggle)
        let checked = await waitFor { f.access.reads == before + 1 }
        #expect(checked)
        let unwatched = f.access.reads
        try await Task.sleep(nanoseconds: 150_000_000)
        #expect(f.access.reads == unwatched)
        #expect(coordinator.phase == .listening(.toggle))
    }

    @Test func aFieldChosenAfterADictationStartedWithoutOneGetsTheText() async throws {
        let f = try DictationFixture()
        defer { f.dispose() }
        DictationCoordinator.fieldWatchNanoseconds = 20_000_000
        defer { DictationCoordinator.fieldWatchNanoseconds = 250_000_000 }
        f.status = .noTarget
        let coordinator = f.model.coordinator
        await coordinator.begin(.toggle)
        await coordinator.end()
        // Dictée lancée sans champ, finie avant le clic : la carte attend qu'on choisisse où écrire.
        #expect(coordinator.failureDetail == "Clique dans un champ : le texte s'y écrira")
        #expect(f.inserted.count == 1)
        try await Task.sleep(nanoseconds: 100_000_000)
        #expect(f.inserted.count == 1)
        // Clic dans un champ : le texte s'y colle sans toucher à la carte.
        f.status = .inserted
        f.focusText = true
        let pasted = await waitFor { f.inserted.count == 2 && f.model.history.first?.insertionStatus == InsertionStatus.inserted.rawValue }
        #expect(pasted)
        #expect(f.inserted.last == "Phrase de test.")
        try await Task.sleep(nanoseconds: 100_000_000)
        #expect(f.inserted.count == 2)
    }

    @Test func aDictationStartedInAFieldFollowsTheCursorToAField() async throws {
        let f = try DictationFixture()
        defer { f.dispose() }
        DictationCoordinator.fieldWatchNanoseconds = 20_000_000
        defer { DictationCoordinator.fieldWatchNanoseconds = 250_000_000 }
        f.status = .noTarget
        f.startsInField = true
        let coordinator = f.model.coordinator
        await coordinator.begin(.toggle)
        await coordinator.end()
        // Curseur sorti du champ : la carte attend un clic dans un champ, puis le texte s'y écrit.
        #expect(coordinator.failureDetail == "Clique dans un champ : le texte s'y écrira")
        f.status = .inserted
        f.focusText = true
        let pasted = await waitFor { f.inserted.count == 2 }
        #expect(pasted)
    }

    /// Carte qui attend : un clic sur un champ qui n'annonce pas son focus suffit à y écrire. Sans nouveau clic, la
    /// recherche sous le clic n'est jamais relancée.
    @Test func aClickOnAFieldEndsTheWaitEvenWhenTheFocusStaysUnreadable() async throws {
        let f = try DictationFixture()
        defer { f.dispose() }
        DictationCoordinator.fieldWatchNanoseconds = 20_000_000
        defer { DictationCoordinator.fieldWatchNanoseconds = 250_000_000 }
        f.status = .noTarget
        f.clickFocuses = true
        let coordinator = f.model.coordinator
        await coordinator.begin(.toggle)
        await coordinator.end()
        #expect(coordinator.failureDetail == "Clique dans un champ : le texte s'y écrira")
        try await Task.sleep(nanoseconds: 100_000_000)
        #expect(f.inserted.count == 1)
        f.status = .inserted
        f.clicks += 1
        let pasted = await waitFor { f.inserted.count == 2 }
        #expect(pasted)
    }

    /// Collage jamais lu par l'app : la carte attend un clic dans un champ. L'élément actif, qui vient de l'ignorer, ne
    /// reçoit rien tant que l'utilisateur n'a pas cliqué, et un nouvel échec ne relance pas l'attente.
    @Test func anIgnoredPasteWaitsForANewClickInAField() async throws {
        let f = try DictationFixture()
        defer { f.dispose() }
        DictationCoordinator.fieldWatchNanoseconds = 20_000_000
        defer { DictationCoordinator.fieldWatchNanoseconds = 250_000_000 }
        f.status = .failed
        f.pasteIgnored = true
        f.focusText = true
        let coordinator = f.model.coordinator
        await coordinator.begin(.toggle)
        await coordinator.end()
        #expect(coordinator.failureDetail == "Clique dans un champ : le texte s'y écrira")
        #expect(f.copied.isEmpty)
        try await Task.sleep(nanoseconds: 100_000_000)
        #expect(f.inserted.count == 1)
        f.clicks += 1
        let retried = await waitFor { f.inserted.count == 2 && coordinator.failureText != nil }
        #expect(retried)
        #expect(coordinator.failureDetail == "Le texte n'est pas arrivé dans le champ")
        f.clicks += 1
        try await Task.sleep(nanoseconds: 100_000_000)
        #expect(f.inserted.count == 2)
    }

    /// Collage lu par l'app, ou champ qui a refusé aussi les écritures de secours : aucun collage automatique ensuite.
    @Test func anUncertainFailureNeverPastesAgainByItself() async throws {
        let f = try DictationFixture()
        defer { f.dispose() }
        DictationCoordinator.fieldWatchNanoseconds = 20_000_000
        defer { DictationCoordinator.fieldWatchNanoseconds = 250_000_000 }
        f.status = .failed
        f.focusText = true
        let coordinator = f.model.coordinator
        await coordinator.begin(.toggle)
        await coordinator.end()
        #expect(coordinator.failureDetail == "Le texte n'est pas arrivé dans le champ")
        f.clicks += 1
        try await Task.sleep(nanoseconds: 100_000_000)
        #expect(f.inserted.count == 1)
    }

    /// macOS ne laisse pas Wispad écrire dans cette app : le texte est copié, la bulle dit quoi faire, sans carte ni erreur.
    @Test func withoutTheAccessTheTextIsCopiedAndTheBubbleSaysHowToPaste() async throws {
        let f = try DictationFixture()
        defer { f.dispose() }
        f.status = .copied
        let coordinator = f.model.coordinator
        await coordinator.begin(.pushToTalk)
        await coordinator.end()
        #expect(coordinator.phase == .failure("Copié. ⌘V pour coller"))
        #expect(coordinator.failureCopied)
        #expect(coordinator.failureText == nil)
        #expect(f.model.statusBanner == nil)
        #expect(f.model.history.first?.insertionStatus == InsertionStatus.copied.rawValue)
        #expect(f.model.history.first?.finalText == "Phrase de test.")
        // « Coller la dernière dictée » : même chose.
        coordinator.dismissFailure()
        await coordinator.pasteLastDictation()
        #expect(f.inserted.count == 2)
        #expect(coordinator.failureCopied)
        // Accès donné : le texte se colle, et l'historique le sait.
        f.status = .inserted
        await coordinator.pasteLastDictation()
        #expect(f.model.history.first?.insertionStatus == InsertionStatus.inserted.rawValue)
    }
}
