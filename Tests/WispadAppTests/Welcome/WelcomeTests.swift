import Foundation
import Testing
@testable import WispadApp
@testable import WispadCore

struct WelcomeSettingsTests {
    @Test func freshInstallStartsWithTheGuideAndPrivateDefaults() {
        let fresh = AppSettings()
        #expect(!fresh.onboardingCompleted)
        #expect(!fresh.useWindowContext)
        #expect(!fresh.limitedMode)
        #expect(fresh.onboardingResume.isEmpty)
        #expect(fresh.microphoneUID.isEmpty)
    }

    @Test func existingInstallSkipsTheGuideAndKeepsItsContext() throws {
        let saved = Data(#"{"provider":"xai","cleanupEnabled":true}"#.utf8)
        let settings = try JSONDecoder().decode(AppSettings.self, from: saved)
        #expect(settings.onboardingCompleted)
        #expect(settings.useWindowContext)
        #expect(!settings.limitedMode)
        #expect(settings.onboardingResume.isEmpty)
    }

    @Test func unreadableGuideValuesFallBackAlone() throws {
        let saved = Data(#"{"provider":"openai","onboardingCompleted":false,"onboardingResume":3,"microphoneUID":false,"limitedMode":"oui"}"#.utf8)
        let settings = try JSONDecoder().decode(AppSettings.self, from: saved)
        #expect(settings.provider == .openAI)
        #expect(!settings.onboardingCompleted)
        #expect(settings.onboardingResume.isEmpty)
        #expect(settings.microphoneUID.isEmpty)
        #expect(!settings.limitedMode)
    }

    /// Ce que ce Mac accorde à Wispad ne part pas vers un autre appareil.
    @Test func whatThisMacAllowsIsNeverExported() {
        #expect(AppSettings.deviceOnlyKeys.isSuperset(of: ["limitedMode", "onboardingCompleted", "onboardingResume", "microphoneUID"]))
    }
}

@MainActor
final class WelcomeFixture {
    let directory: URL
    let mac = FakeMac()
    var model: AppModel!
    /// Réseau : sans lui, la vérification d'une clé échoue comme une vraie requête.
    var online = true
    var keys: [String: String] = [:]
    var status = 200
    /// Vérifications de clé demandées au fournisseur.
    var keyRequests = 0
    /// Vérification lente : la réponse du fournisseur attend ce signal.
    var keyGate: AsyncResult<Void>?

    init(settings: AppSettings = AppSettings(), voice: @escaping @MainActor (URL) -> VoiceEngine = { FakeVoice.engine(in: $0) }) throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("wispad-welcome-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var dependencies = AppDependencies()
        dependencies.copyText = { _ in }
        // Une tâche du modèle peut finir après le test : elle ne trouve alors plus rien.
        dependencies.loadKey = { [weak self] account in self?.keys[account] }
        dependencies.saveKey = { [weak self] account, key in
            self?.keys[account] = key
            return true
        }
        dependencies.refreshKeys = { true }
        dependencies.requestMicrophone = { false }
        dependencies.makeVoice = { url in MainActor.assumeIsolated { voice(url) } }
        dependencies.validateKey = { [weak self] _ in
            guard let self else { throw CancellationError() }
            keyRequests += 1
            if let gate = keyGate { try await gate.value() }
            if !online { throw URLError(.notConnectedToInternet) }
            return status
        }
        dependencies.isOnline = { [weak self] in self?.online ?? false }
        model = try AppModel(supportDirectory: directory, settings: settings, dependencies: dependencies)
        model.overlay.displaysPanel = false
    }

    /// Parcours affiché à cette étape. `polling` : le sondage lit cette source hors du fil principal, comme sur un vrai Mac.
    func guide(at step: OnboardingStep, replay: Bool = false, polling source: PollSource? = nil) -> OnboardingController {
        var system = mac.system
        if let source { system.pollPermissions = source.read }
        let guide = OnboardingController(model: model, step: step, replay: replay, system: system)
        model.onboarding = guide
        guide.resume()
        return guide
    }

    /// Wispad quitté puis relancé : les réglages passent par leur vrai enregistrement et leur vraie relecture ; clés et
    /// autorisations restent celles de ce Mac.
    func relaunched() throws -> WelcomeFixture {
        let suite = "wispad-welcome-relaunch-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        model.settings.save(to: defaults)
        let next = try WelcomeFixture(settings: AppSettings.load(from: defaults))
        next.keys = keys
        next.mac.reading = mac.reading
        return next
    }

    func dispose() {
        model.onboarding?.suspend()
        try? FileManager.default.removeItem(at: directory)
    }
}

extension AppSettings {
    /// Voix en ligne : le parcours demande une clé.
    static var online: AppSettings {
        var settings = AppSettings()
        settings.voiceSource = .online
        return settings
    }

    static var local: AppSettings {
        var settings = AppSettings()
        settings.voiceSource = .mac
        return settings
    }

    static var configured: AppSettings {
        var settings = AppSettings()
        settings.onboardingCompleted = true
        return settings
    }
}

// MARK: - Parcours

@MainActor
@Suite(.serialized)
struct WelcomePathTests {
    @Test func aFirstLaunchResumesWhereARelaunchLeftIt() throws {
        var settings = AppSettings()
        settings.onboardingResume = OnboardingStep.everywhere.rawValue
        let resumed = try WelcomeFixture(settings: settings)
        defer { resumed.dispose() }
        #expect(resumed.model.onboarding?.step == .everywhere)
        let configured = try WelcomeFixture(settings: .configured)
        defer { configured.dispose() }
        #expect(configured.model.onboarding == nil)
    }

    /// Sur ce Mac, du premier écran à la fin : deux autorisations, aucune clé, une dictée avant la grande demande.
    @Test func theShortestPathAsksForNoKey() async throws {
        let f = try WelcomeFixture(settings: .local)
        defer { f.dispose() }
        let guide = f.guide(at: .welcome)
        guide.begin()
        #expect(guide.step == .microphone)
        #expect(guide.currentStatus == .todo && !guide.canContinue)
        f.mac.reading.microphone = .authorized
        guide.requestMicrophone()
        let opened = await settles { guide.meterOpened }
        #expect(opened)
        f.mac.meter.speak()
        #expect(guide.currentStatus == .succeeded)
        guide.advance()
        #expect(guide.step == .trial)
        #expect(f.model.settings.onboardingResume == "trial")
        guide.later()
        #expect(guide.step == .everywhere)
        f.mac.grantAll()
        guide.requestControl()
        #expect(guide.reach == .pressKey)
        #expect(f.model.shortcutReceived(gesture()))
        #expect(guide.reach == .done)
        guide.advance()
        #expect(guide.step == .finish)
        #expect(f.keyRequests == 0)
        guide.finish()
        #expect(f.model.onboarding == nil && f.model.settings.onboardingCompleted)
    }

    @Test func replayCanBeLeftAndChangesNothing() throws {
        let f = try WelcomeFixture(settings: .configured)
        defer { f.dispose() }
        f.model.replayOnboarding()
        #expect(f.model.onboarding?.replay == true)
        #expect(f.model.onboarding?.step == .welcome)
        f.model.onboarding?.begin()
        #expect(f.model.settings.onboardingCompleted && f.model.settings.onboardingResume.isEmpty)
        f.model.completeOnboarding(opening: .engines)
        #expect(f.model.onboarding == nil)
        #expect(f.model.settings.settingsPane == .engines)
    }

    /// Arrivé à la fin puis quitté sans cliquer : tout est fait, rien ne revient au lancement suivant.
    @Test func reachingTheEndIsDoneEvenWithoutClickingFinish() throws {
        let f = try WelcomeFixture()
        defer { f.dispose() }
        f.mac.grantAll()
        let guide = f.guide(at: .everywhere)
        guide.later()
        #expect(guide.step == .finish)
        let next = try f.relaunched()
        defer { next.dispose() }
        #expect(next.model.onboarding == nil)
        #expect(next.model.settings.onboardingResume.isEmpty)
        // Dans cette session, l'écran de fin reste jusqu'au clic.
        #expect(f.model.onboarding === guide)
        guide.finish()
        #expect(f.model.onboarding == nil)
    }

    /// Wispad quitté au milieu puis relancé : reprise à l'étape quittée, avec le micro, le fournisseur et la clé choisis.
    @Test func quittingMidwayKeepsEveryChoice() async throws {
        let f = try WelcomeFixture(settings: .online)
        defer { f.dispose() }
        f.mac.grantAll()
        f.mac.devices.append(AudioInputDevice(uid: "fixture-usb", name: "Fixture USB"))
        let guide = f.guide(at: .microphone)
        guide.selectMicrophone("fixture-usb")
        guide.later()
        #expect(guide.step == .key)
        f.model.settings.provider = .openAI
        f.model.saveSettings()
        f.keys["openai"] = "fixture-openai"
        let next = try f.relaunched()
        defer { next.dispose() }
        #expect(next.model.onboarding?.step == .key)
        #expect(next.model.settings.microphoneUID == "fixture-usb")
        let resumed = next.guide(at: .key)
        #expect(resumed.voiceAccount == "openai")
        let checked = await settles { resumed.currentStatus == .succeeded }
        #expect(checked)
        #expect(next.keys["openai"] == "fixture-openai")
        resumed.advance()
        #expect(resumed.step == .trial)
    }

    /// Avant l'essai, la touche ne démarre aucune dictée ; elle est rendue ensuite.
    @Test func theShortcutBelongsToTheGuideUntilTheTrial() throws {
        let f = try WelcomeFixture()
        defer { f.dispose() }
        f.keys["xai"] = "fixture"
        for step in [OnboardingStep.welcome, .microphone, .key, .everywhere] {
            _ = f.guide(at: step)
            #expect(f.model.shortcutReceived(gesture([.startPushToTalk])), "\(step)")
        }
        _ = f.guide(at: .trial)
        #expect(!f.model.shortcutReceived(gesture([.startPushToTalk])))
        let end = f.guide(at: .finish)
        #expect(!f.model.shortcutReceived(gesture([.startPushToTalk])))
        end.finish()
        #expect(!f.model.shortcutReceived(gesture([.startPushToTalk])))
    }

    /// La voix n'est pas encore là : l'essai attend, aucune dictée n'échoue pour rien.
    @Test func theTrialWaitsForTheVoice() throws {
        let f = try WelcomeFixture(settings: .local)
        defer { f.dispose() }
        #expect(f.model.voiceObstacle != nil)
        let guide = f.guide(at: .trial)
        #expect(f.model.shortcutReceived(gesture([.startPushToTalk])))
        #expect(guide.currentStatus == .todo)
    }
}

// MARK: - Micro

@MainActor
@Suite(.serialized)
struct WelcomeMicrophoneTests {
    @Test func theVoiceIsHeardThenTheMicrophoneIsReleased() async throws {
        let f = try WelcomeFixture(settings: .local)
        defer { f.dispose() }
        f.mac.grantAll()
        let guide = f.guide(at: .microphone)
        let opened = await settles { guide.meterOpened }
        #expect(opened)
        let vowel = SoundLevel(decibels: -30, seconds: 0.05, brightness: 0.2)
        f.mac.meter.onSound?(vowel)
        // Le trait suit le son lui-même.
        #expect(guide.sound == vowel)
        f.mac.meter.speak()
        #expect(guide.currentStatus == .succeeded)
        let stops = f.mac.meter.stops
        guide.advance()
        #expect(f.mac.meter.stops == stops + 1)
        // Le son d'un test arrêté n'est plus pris en compte.
        f.mac.meter.speak()
        #expect(guide.sound == .silence)
    }

    @Test func aRefusedMicrophoneOpensItsSettingsPane() throws {
        let f = try WelcomeFixture()
        defer { f.dispose() }
        f.mac.reading.microphone = .denied
        let guide = f.guide(at: .microphone)
        #expect(guide.currentStatus == .failed(.microphoneDenied))
        guide.requestMicrophone()
        #expect(f.mac.microphoneRequests == 0)
        #expect(f.mac.opened == [.microphone])
    }

    @Test func theTestStartsByItselfWhenItsAccessComesBack() async throws {
        let f = try WelcomeFixture()
        defer { f.dispose() }
        f.mac.reading.microphone = .denied
        let guide = f.guide(at: .microphone)
        #expect(f.mac.meter.starts == 0)
        f.mac.reading.microphone = .authorized
        guide.tick()
        let opened = await settles { guide.meterOpened }
        #expect(opened)
        f.mac.meter.speak()
        #expect(guide.currentStatus == .succeeded)
        #expect(f.mac.meter.starts == 1 && f.mac.microphoneRequests == 0)
    }

    @Test func theMicrophoneIsReleasedWhenItsAccessIsWithdrawn() async throws {
        let f = try WelcomeFixture()
        defer { f.dispose() }
        f.mac.grantAll()
        let guide = f.guide(at: .microphone)
        let opened = await settles { guide.meterOpened }
        #expect(opened)
        let stops = f.mac.meter.stops
        // Accès retiré pendant le test : macOS ne livrerait plus que du silence, le micro est rendu.
        f.mac.reading.microphone = .denied
        for _ in 0..<10 { guide.tick() }
        #expect(f.mac.meter.stops == stops + 1)
        #expect(guide.currentStatus == .failed(.microphoneDenied))
        f.mac.meter.speak()
        #expect(!guide.detector.detected)
        #expect(f.mac.meter.starts == 1)
    }

    @Test func aMacWithoutMicrophoneCanStillMoveOn() throws {
        let f = try WelcomeFixture(settings: .local)
        defer { f.dispose() }
        f.mac.grantAll()
        f.mac.devices = []
        f.mac.systemDevice = nil
        let guide = f.guide(at: .microphone)
        #expect(guide.currentStatus == .failed(.noInputDevice))
        #expect(f.mac.meter.starts == 0)
        f.mac.devices = [AudioInputDevice(uid: "fixture-usb", name: "Fixture USB")]
        guide.startMicrophoneTest()
        #expect(guide.currentStatus == .todo)
        guide.later()
        #expect(guide.step == .trial)
    }

    /// Un micro ouvert qui ne livre aucun son finit en problème expliqué ; réessayer rouvre le micro.
    @Test func aSilentMicrophoneIsExplainedAndCanBeRetried() async throws {
        let f = try WelcomeFixture()
        defer { f.dispose() }
        f.mac.grantAll()
        let guide = f.guide(at: .microphone)
        let opened = await settles { guide.meterOpened }
        #expect(opened)
        f.mac.clock.addTimeInterval(MicrophoneCheck.silenceTimeout)
        guide.tick()
        #expect(guide.currentStatus == .failed(.silence))
        guide.startMicrophoneTest()
        #expect(guide.currentStatus == .todo)
        let reopened = await settles { guide.meterOpened }
        #expect(reopened)
        f.mac.meter.speak()
        #expect(guide.currentStatus == .succeeded)
    }

    /// Une ouverture qui ne rend jamais la main ne retient pas l'accueil.
    @Test func aStuckMicrophoneNeverHoldsTheGuide() async throws {
        let f = try WelcomeFixture()
        let stuck = StuckMeter()
        defer {
            stuck.release()
            f.dispose()
        }
        f.mac.grantAll()
        f.mac.meterInUse = stuck
        let guide = f.guide(at: .microphone)
        let starting = await settles { stuck.starts == 1 }
        #expect(starting)
        f.mac.clock.addTimeInterval(MicrophoneCheck.silenceTimeout)
        guide.tick()
        #expect(guide.currentStatus == .failed(.microphoneUnavailable))
        guide.later()
        #expect(guide.step != .microphone)
        #expect(stuck.stops == 1)
    }

    /// Fenêtre rouverte : une voix entendue reste acquise, sauf si l'accès au micro a été retiré entre-temps. Un autre
    /// micro choisi se teste de nouveau.
    @Test func reopeningTheWindowKeepsTheVoiceUnlessTheAccessIsGone() async throws {
        let f = try WelcomeFixture()
        defer { f.dispose() }
        f.mac.grantAll()
        let guide = f.guide(at: .microphone)
        let opened = await settles { guide.meterOpened }
        #expect(opened)
        f.mac.meter.speak()
        guide.suspend()
        guide.resume()
        #expect(guide.currentStatus == .succeeded)
        guide.selectMicrophone("fixture-builtin")
        #expect(guide.currentStatus == .todo)
        let reopened = await settles { guide.meterOpened }
        #expect(reopened)
        f.mac.meter.speak()
        guide.suspend()
        f.mac.reading.microphone = .denied
        guide.resume()
        #expect(guide.currentStatus == .failed(.microphoneDenied))
    }
}

// MARK: - Partout

@MainActor
@Suite(.serialized)
struct WelcomeEverywhereTests {
    /// L'accès donné ne suffit pas : l'étape finit quand l'écoute elle-même reçoit la touche.
    @Test func theKeyMustReallyArrive() throws {
        let f = try WelcomeFixture()
        defer { f.dispose() }
        let guide = f.guide(at: .everywhere)
        #expect(guide.reach == .ask)
        guide.requestControl()
        #expect(f.mac.controlRequests == 1)
        // Réglages Système va recouvrir Wispad : les gestes à faire restent visibles.
        #expect(f.mac.guides.count == 1 && f.mac.guides[0] > 0)
        #expect(guide.reach == .waiting)
        // Reçue par la seule fenêtre de Wispad : ce n'est pas une preuve.
        #expect(f.model.shortcutReceived(gesture()))
        #expect(!guide.shortcutArrived)
        let reinstalls = f.mac.reinstalls
        f.mac.grantAll()
        f.mac.hears = false
        guide.tick()
        #expect(f.mac.reinstalls == reinstalls + 1)
        #expect(guide.reach == .pressKey && !guide.canContinue)
        #expect(f.model.shortcutReceived(gesture()))
        #expect(guide.reach == .pressKey)
        f.mac.hears = true
        #expect(f.model.shortcutReceived(gesture()))
        #expect(guide.reach == .done && guide.canContinue)
        #expect(f.model.controlAccess == .everywhere)
    }

    /// Un second clic mène toujours à Réglages Système, quel que soit macOS.
    @Test func askingAgainOpensTheSettings() throws {
        let f = try WelcomeFixture()
        defer { f.dispose() }
        let guide = f.guide(at: .everywhere)
        guide.requestControl()
        let first = f.mac.opened.count
        guide.requestControl()
        #expect(f.mac.opened.count == first + 1)
        #expect(f.mac.opened.last == .control)
        #expect(f.mac.controlRequests == 2)
    }

    /// « Choisir des apps », le bouton bleu de macOS 27.3 : Wispad sait que sa touche n'arrivera pas.
    @Test func aFewChosenAppsAreNotEnough() throws {
        let f = try WelcomeFixture()
        defer { f.dispose() }
        f.mac.reading.keyboard = KeyboardPermissions(access: .someApps)
        let guide = f.guide(at: .everywhere)
        #expect(guide.reach == .someApps)
        #expect(!guide.canContinue)
        f.mac.grantAll()
        guide.tick()
        #expect(guide.reach == .pressKey)
    }

    @Test func aRefusalGivenToAnOlderVersionIsExplained() throws {
        let f = try WelcomeFixture()
        defer { f.dispose() }
        f.mac.reading.keyboard = KeyboardPermissions(access: .everywhere, listenRefused: true)
        let guide = f.guide(at: .everywhere)
        #expect(guide.reach == .deaf)
        guide.openSettings(.inputMonitoring)
        #expect(f.mac.opened == [.inputMonitoring])
        // La relance reprend ici, avec l'écoute rétablie.
        guide.relaunch()
        #expect(f.mac.relaunches == 1)
        f.mac.grantAll()
        let next = try f.relaunched()
        defer { next.dispose() }
        #expect(next.model.onboarding?.step == .everywhere)
        #expect(next.guide(at: .everywhere).reach == .pressKey)
    }

    /// « Continuer sans » : Wispad copie le texte et n'en reparle plus, jusqu'au jour où l'accès est donné.
    @Test func goingWithoutIsRememberedUntilTheAccessComes() throws {
        let f = try WelcomeFixture()
        defer { f.dispose() }
        f.mac.reading.microphone = .authorized
        let guide = f.guide(at: .everywhere)
        guide.later()
        #expect(guide.step == .finish)
        #expect(f.model.settings.limitedMode)
        f.mac.grantAll()
        guide.go(to: .everywhere)
        #expect(!f.model.settings.limitedMode)
        #expect(guide.reach == .pressKey)
        // Tout accordé puis « Continuer sans » appuyer : rien n'est limité.
        guide.later()
        #expect(!f.model.settings.limitedMode)
    }

    /// Retirées puis rendues plusieurs fois : l'état suit, l'écoute est réinstallée une fois par retour, et rien n'est
    /// demandé à macOS sans un clic.
    @Test func withdrawalsAreFollowedWithoutAskingAgain() throws {
        let f = try WelcomeFixture()
        defer { f.dispose() }
        f.mac.grantAll()
        let guide = f.guide(at: .everywhere)
        let reinstalls = f.mac.reinstalls
        for _ in 0..<3 {
            _ = f.model.shortcutReceived(gesture())
            #expect(guide.reach == .done)
            f.mac.reading = .nothing
            for _ in 0..<10 { guide.tick() }
            #expect(guide.reach == .ask && f.model.controlAccess == .none)
            f.mac.grantAll()
            for _ in 0..<10 { guide.tick() }
            // L'appui d'avant le retrait ne prouve plus rien.
            #expect(guide.reach == .pressKey)
        }
        #expect(f.mac.reinstalls == reinstalls + 3)
        #expect(f.mac.controlRequests == 0 && f.mac.microphoneRequests == 0)
        #expect(f.mac.opened.isEmpty && f.mac.relaunches == 0)
    }

    @Test(arguments: [(0, false), (1, true), (2, true)])
    func theGlobeKeySettingIsMentionedOnlyWhenItInterferes(usage: Int, matters: Bool) throws {
        let f = try WelcomeFixture()
        defer { f.dispose() }
        f.keys["xai"] = "fixture"
        f.mac.fnUsage = usage
        let guide = f.guide(at: .trial)
        #expect(guide.fnSettingMatters == matters)
        guide.openKeyboardSettings()
        #expect(f.mac.keyboardSettingsOpened == 1)
        f.model.settings.keyCode = 49
        #expect(!guide.fnSettingMatters)
    }
}

// MARK: - Clé

@MainActor
@Suite(.serialized)
struct WelcomeKeyTests {
    @Test func onlyAKeyItsProviderAcceptsIsEnough() async throws {
        let f = try WelcomeFixture(settings: .online)
        defer { f.dispose() }
        let guide = f.guide(at: .key)
        #expect(guide.currentStatus == .todo)
        guide.later()
        #expect(guide.step == .key)
        f.keys["xai"] = "fixture-stored"
        for (status, check) in [(401, KeyCheck.rejected(401)), (403, .rejected(403)), (503, .unverified(503)), (200, .valid)] {
            f.status = status
            await f.model.recheckStoredKey("xai")
            #expect(f.model.keyChecks["xai"] == check)
            #expect(guide.canContinue == (check == .valid))
        }
        #expect(f.keys["xai"] == "fixture-stored")
        guide.advance()
        #expect(guide.step == .trial)
    }

    /// Une clé reconnue mais refusée n'est pas à recopier.
    @Test func eachRefusalSaysWhatToDo() {
        #expect(WelcomeCopy.key(.rejected(401), provider: .xai).detail.contains("Copie-la"))
        let unfunded = WelcomeCopy.key(.rejected(403), provider: .xai)
        #expect(unfunded.detail.contains("Crédit épuisé") && !unfunded.detail.contains("Copie"))
    }

    /// Clé enregistrée vérifiée sans réseau : elle se revérifie d'un clic, ou en revenant sur l'étape ; un résultat net est
    /// gardé.
    @Test func aStoredKeyCheckedOfflineCanBeCheckedAgain() async throws {
        let f = try WelcomeFixture(settings: .online)
        defer { f.dispose() }
        f.keys["xai"] = "fixture-stored"
        f.online = false
        let guide = f.guide(at: .key)
        let offline = await settles { guide.currentStatus == .failed(.key(.offline)) }
        #expect(offline)
        f.online = true
        guide.retryVoiceKey()
        let valid = await settles { guide.currentStatus == .succeeded }
        #expect(valid)
        let requests = f.keyRequests
        guide.go(to: .microphone)
        guide.go(to: .key)
        try await Task.sleep(for: .milliseconds(100))
        #expect(f.keyRequests == requests)
        f.model.keyChecks["xai"] = .offline
        guide.go(to: .microphone)
        guide.go(to: .key)
        let rechecked = await settles { f.model.keyChecks["xai"] == .valid }
        #expect(rechecked)
    }
}

// MARK: - Sondage hors du fil principal

/// macOS simulé pour le sondage, lu comme le vrai sur la file des autorisations : chaque lecture est comptée avec
/// la file et le fil où elle se fait. Une réponse peut être retenue (`hold`) : la lecture est faite et sa valeur prise,
/// puis sa réponse attend `release` sans retenir aucun fil, ni la file des autorisations que d'autres tests partagent.
final class PollSource: @unchecked Sendable {
    @Guarded var reading = PermissionReading.nothing
    @Guarded var reads = 0
    @Guarded var queues: [String] = []
    @Guarded var readsOnMainThread = 0
    @Guarded private var gate: AsyncResult<Void>?

    func hold() { gate = AsyncResult<Void>() }

    func release() {
        let held = gate
        gate = nil
        held?.resolve(.success(()))
    }

    var read: @Sendable () async -> PermissionReading {
        { [self] in
            let held = gate
            let reading = await PermissionReads.offMain { [self] in
                reads += 1
                queues.append(String(cString: __dispatch_queue_get_label(nil)))
                if Thread.isMainThread { readsOnMainThread += 1 }
                return self.reading
            }
            if let held { try? await held.value() }
            return reading
        }
    }
}

/// Le sondage (deux fois par seconde pendant tout l'affichage) lit les autorisations sur leur file, jamais sur le fil
/// principal : une vingtaine de millisecondes à chaque passage y feraient sauter des images. Une lecture à la fois, même
/// lente ; une réponse plus ancienne qu'une lecture déjà appliquée (relecture après un clic) ne l'efface pas.
@MainActor
@Suite(.serialized)
struct WelcomePollTests {
    @Test func pollingReadsThePermissionsOffTheMainThreadAndStopsWithTheWindow() async throws {
        #expect(OnboardingSystem().pollPermissions != nil)
        let f = try WelcomeFixture()
        defer { f.dispose() }
        let source = PollSource()
        let guide = f.guide(at: .everywhere, polling: source)
        let readsHere = f.mac.permissionReads
        let polling = Task { await guide.poll(every: .milliseconds(5)) }
        let polled = await settles { source.reads >= 5 }
        #expect(polled)
        guide.suspend()
        let stopped = await DictationCoordinator.value(of: polling, within: 2) != nil
        #expect(stopped)
        #expect(f.mac.permissionReads == readsHere)
        #expect(source.readsOnMainThread == 0)
        #expect(source.queues.allSatisfy { $0 == "wispad.autorisations" })
        // Réouverture : la clé de la tâche change, la vue relance le sondage.
        let activation = guide.activation
        guide.resume()
        #expect(guide.activation == activation + 1)
    }

    @Test func aSlowReadIsNeverStacked() async throws {
        let f = try WelcomeFixture()
        defer { f.dispose() }
        let source = PollSource()
        let guide = f.guide(at: .everywhere, polling: source)
        source.hold()
        guide.tick()
        let started = await settles { source.reads == 1 }
        #expect(started)
        for _ in 0..<20 { guide.tick() }
        try await Task.sleep(for: .milliseconds(100))
        #expect(source.reads == 1)
        source.release()
        let answered = await settles { !guide.pollingPermissions }
        #expect(answered)
        guide.tick()
        let next = await settles { source.reads == 2 && !guide.pollingPermissions }
        #expect(next)
    }

    /// Une lecture partie avant un clic répond après la relecture faite sur place : elle est écartée. Une lecture partie
    /// ensuite s'applique.
    @Test func aLateAnswerNeverOverwritesTheReadingMadeAfterAClick() async throws {
        let f = try WelcomeFixture()
        defer { f.dispose() }
        let source = PollSource()
        let guide = f.guide(at: .everywhere, polling: source)
        source.hold()
        guide.tick()
        let started = await settles { source.reads == 1 }
        #expect(started)
        f.mac.grantAll()
        guide.requestControl()
        #expect(guide.reach == .pressKey)
        source.release()
        let answered = await settles { !guide.pollingPermissions }
        #expect(answered)
        #expect(guide.reach == .pressKey && f.model.controlAccess == .everywhere)
        guide.tick()
        let withdrawn = await settles { guide.reach == .waiting }
        #expect(withdrawn)
        #expect(f.model.controlAccess == .none)
    }

    /// Fenêtre fermée pendant une lecture : sa réponse ne change rien et n'ouvre pas le micro.
    @Test func anAnswerArrivingAfterTheWindowClosedChangesNothing() async throws {
        let f = try WelcomeFixture()
        defer { f.dispose() }
        let source = PollSource()
        f.mac.reading.microphone = .denied
        source.reading = .all
        let guide = f.guide(at: .microphone, polling: source)
        source.hold()
        guide.tick()
        let started = await settles { source.reads == 1 }
        #expect(started)
        guide.suspend()
        source.release()
        let answered = await settles { !guide.pollingPermissions }
        #expect(answered)
        #expect(guide.microphoneAccess == .denied)
        #expect(f.mac.meter.starts == 0)
        f.mac.grantAll()
        guide.resume()
        let reopened = await settles { f.mac.meter.starts == 1 }
        #expect(reopened)
    }
}

// MARK: - Mots de Réglages Système

struct SystemLabelsTests {
    private let table: [String: Any] = [
        "fr": ["ACCESSIBILITY_ADD_BYPASS": "Tout permettre", "ACCESSIBILITY_ADD_CHOOSE_APPS": "", "LISTEN_EVENT": "Clavier"],
        "en": ["ACCESSIBILITY_ADD_BYPASS": "Allow Everything"],
    ]

    @Test func applesOwnWordsWin() {
        let french = SystemLabels.read(table, languages: ["fr-FR", "en"])
        #expect(french.override == "Tout permettre")
        #expect(french.inputMonitoring == "Clavier")
        // Clé vide ou absente : les mots de macOS 27.3.
        #expect(french.chooseApps == SystemLabels.french.chooseApps)
        #expect(french.confirm == SystemLabels.french.confirm)
        #expect(SystemLabels.read(table, languages: ["en-GB"]).override == "Allow Everything")
    }

    @Test func anUnreadableTableStillNamesTheButtons() {
        #expect(SystemLabels.read(nil, languages: ["fr-CA"]) == .french)
        #expect(SystemLabels.read(nil, languages: ["de-DE"]) == .english)
        #expect(SystemLabels.read([:], languages: []) == .english)
    }

    @Test func everyMacOSHasItsPath() {
        for guide in [ControlGuide.toggle, .renamedToggle, .overrides] {
            #expect(!guide.steps(.french).isEmpty)
        }
        #expect(ControlGuide.widening(.french).count == 3)
    }
}
