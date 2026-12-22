import Foundation
import Testing
@testable import WispadCore

struct OnboardingFlowTests {
    // MARK: Progression

    @Test func theKeyIsAskedOnlyForAnOnlineVoice() {
        #expect(OnboardingFlow.path(needsKey: false) == [.welcome, .microphone, .trial, .everywhere, .finish])
        #expect(OnboardingFlow.path(needsKey: true) == [.welcome, .microphone, .key, .trial, .everywhere, .finish])
        #expect(OnboardingFlow.next(after: .microphone, needsKey: false) == .trial)
        #expect(OnboardingFlow.next(after: .microphone, needsKey: true) == .key)
        #expect(OnboardingFlow.previous(before: .trial, needsKey: false) == .microphone)
        #expect(OnboardingFlow.previous(before: .trial, needsKey: true) == .key)
        #expect(OnboardingFlow.previous(before: .welcome, needsKey: true) == nil)
        #expect(OnboardingFlow.next(after: .finish, needsKey: false) == nil)
        // Reprise sur la clé alors que la voix est repassée sur le Mac : on en sort dans les deux sens.
        #expect(OnboardingFlow.next(after: .key, needsKey: false) == .trial)
        #expect(OnboardingFlow.previous(before: .key, needsKey: false) == .microphone)
    }

    /// On dicte une première fois avant que macOS ne demande l'accès aux autres apps.
    @Test func dictatingComesBeforeTheBigRequest() throws {
        let path = OnboardingFlow.path(needsKey: true)
        #expect(try #require(path.firstIndex(of: .trial)) < #require(path.firstIndex(of: .everywhere)))
    }

    @Test func laterIsOfferedOnlyWhereDictationStillWorks() {
        #expect(OnboardingStep.allCases.filter(\.allowsLater) == [.microphone, .trial, .everywhere])
        #expect(OnboardingStep.allCases.filter { !$0.isChecked } == [.welcome, .finish])
    }

    @Test func resumeReadsTheSavedStepTolerantly() {
        #expect(OnboardingFlow.resumeStep(saved: nil) == .welcome)
        #expect(OnboardingFlow.resumeStep(saved: "everywhere") == .everywhere)
        // Étapes d'avant la 1.0 : le parcours repart du début.
        #expect(OnboardingFlow.resumeStep(saved: "permissions") == .welcome)
        #expect(OnboardingFlow.resumeStep(saved: "finish") == .welcome)
    }

    // MARK: Autorisations

    @Test func microphoneStatesFollowMacOSAnswers() {
        #expect(PermissionState.microphone(granted: true, denied: false, requested: false) == .granted)
        #expect(PermissionState.microphone(granted: false, denied: true, requested: false) == .denied)
        #expect(PermissionState.microphone(granted: false, denied: false, requested: true) == .waiting)
        #expect(PermissionState.microphone(granted: false, denied: false, requested: false) == .notRequested)
    }

    @Test func reachIsDoneOnlyWhenTheKeyReallyArrives() {
        let none = KeyboardPermissions()
        #expect(ReachState.of(none, reaches: false, pressed: false, requested: false) == .ask)
        #expect(ReachState.of(none, reaches: false, pressed: false, requested: true) == .waiting)
        #expect(ReachState.of(.init(access: .someApps), reaches: false, pressed: false, requested: true) == .someApps)
        #expect(ReachState.of(.all, reaches: true, pressed: false, requested: true) == .pressKey)
        #expect(ReachState.of(.all, reaches: true, pressed: true, requested: true) == .done)
        // Accès donné, mais l'écoute ne reçoit rien : la surveillance de l'entrée est refusée.
        #expect(ReachState.of(.init(access: .everywhere, listenRefused: true), reaches: false, pressed: false, requested: false) == .deaf)
    }

    @Test func settingsPanesAreTheRightOnes() {
        #expect(PermissionKind.microphone.settingsAnchor == "Privacy_Microphone")
        #expect(PermissionKind.control.settingsAnchor == "Privacy_Accessibility")
        #expect(PermissionKind.inputMonitoring.settingsAnchor == "Privacy_ListenEvent")
    }

    // MARK: Micro

    @Test func levelsAreMeasuredInDecibels() {
        #expect(SignalLevel.decibels(rms: 1) == 0)
        #expect(abs(SignalLevel.decibels(rms: 0.1) + 20) < 0.0001)
        #expect(SignalLevel.decibels(rms: 0) == SignalLevel.silence)
        let samples: [Float] = [0.5, -0.5, 0.5, -0.5]
        let level = samples.withUnsafeBufferPointer { SignalLevel.decibels(samples: $0) }
        #expect(abs(level - 20 * log10(0.5)) < 0.0001)
        #expect(SignalLevel.meterFraction(-80) == 0)
        #expect(SignalLevel.meterFraction(0) == 1)
        #expect(SignalLevel.meterFraction(-35) == 0.5)
    }

    @Test func voiceAboveTheRoomIsDetected() {
        var detector = VoiceDetector()
        for _ in 0..<20 { detector.add(level: -62, seconds: 0.05) }
        #expect(!detector.detected)
        for _ in 0..<14 { detector.add(level: -28, seconds: 0.05) }
        #expect(detector.detected)
        #expect(detector.progress == 1)
    }

    @Test func clicksAndSteadyNoiseAreNotAVoice() {
        var click = VoiceDetector()
        for _ in 0..<20 { click.add(level: -60, seconds: 0.05) }
        for _ in 0..<4 { click.add(level: -20, seconds: 0.05) }
        for _ in 0..<20 { click.add(level: -60, seconds: 0.05) }
        #expect(!click.detected)

        var fan = VoiceDetector()
        for _ in 0..<200 { fan.add(level: -32, seconds: 0.05) }
        #expect(!fan.detected)

        var whisper = VoiceDetector()
        for _ in 0..<100 { whisper.add(level: -75, seconds: 0.05) }
        for _ in 0..<40 { whisper.add(level: -55, seconds: 0.05) }
        #expect(!whisper.detected)
    }

    @Test func voiceIsHeardOverANoisyRoom() {
        var detector = VoiceDetector()
        for _ in 0..<60 { detector.add(level: -40, seconds: 0.05) }
        for _ in 0..<16 { detector.add(level: -24, seconds: 0.05) }
        #expect(detector.detected)
    }

    @Test func microphoneStepSucceedsOnlyWithARealVoice() {
        var detector = VoiceDetector()
        func status(_ permission: PermissionState, device: Bool = true, failed: Bool = false) -> OnboardingStatus {
            MicrophoneCheck.status(permission: permission, hasInputDevice: device, meterFailed: failed, detector: detector)
        }
        #expect(status(.notRequested) == .todo)
        #expect(status(.waiting) == .inProgress)
        #expect(status(.granted) == .todo)
        #expect(status(.denied) == .failed(.microphoneDenied))
        #expect(status(.granted, device: false) == .failed(.noInputDevice))
        #expect(status(.granted, failed: true) == .failed(.microphoneUnavailable))
        detector.add(level: -70, seconds: 1)
        #expect(status(.granted) == .inProgress)
        detector.add(level: -70, seconds: MicrophoneCheck.silenceTimeout)
        #expect(status(.granted) == .failed(.silence))
        detector.add(level: -25, seconds: 1)
        #expect(status(.granted) == .succeeded)
    }

    /// Un micro qui ne livre aucun son (aucun paquet), ou dont l'ouverture ne rend jamais la main, finit en problème
    /// expliqué, jamais en attente sans fin.
    @Test func microphoneThatDeliversNothingEndsInAnExplainedFailure() {
        func status(_ detector: VoiceDetector, listening: Double, started: Bool = true, permission: PermissionState = .granted,
                    device: Bool = true) -> OnboardingStatus {
            MicrophoneCheck.status(permission: permission, hasInputDevice: device, meterFailed: false, detector: detector,
                                   listening: listening, meterStarted: started)
        }
        let nothing = VoiceDetector()
        #expect(status(nothing, listening: MicrophoneCheck.silenceTimeout - 0.5) == .todo)
        #expect(status(nothing, listening: MicrophoneCheck.silenceTimeout) == .failed(.silence))
        #expect(status(nothing, listening: MicrophoneCheck.silenceTimeout, started: false) == .failed(.microphoneUnavailable))
        // Un paquet reçu prouve que le micro s'est ouvert ; une voix entendue l'emporte toujours.
        var heard = VoiceDetector()
        heard.add(level: -70, seconds: 1)
        #expect(status(heard, listening: MicrophoneCheck.silenceTimeout, started: false) == .failed(.silence))
        heard.add(level: -25, seconds: 1)
        #expect(status(heard, listening: 600) == .succeeded)
        // Sans autorisation ni micro, ces problèmes-là passent d'abord.
        #expect(status(nothing, listening: 600, permission: .denied) == .failed(.microphoneDenied))
        #expect(status(nothing, listening: 600, device: false) == .failed(.noInputDevice))
    }

    @Test func unpluggedMicrophoneFallsBackToTheSystemOne() {
        #expect(InputDeviceChoice.effectiveUID(saved: "usb-mic", available: ["builtin", "usb-mic"]) == "usb-mic")
        #expect(InputDeviceChoice.effectiveUID(saved: "usb-mic", available: ["builtin"]) == nil)
        #expect(InputDeviceChoice.effectiveUID(saved: nil, available: ["builtin"]) == nil)
    }

    // MARK: Clé

    @Test func keyAnswersSayWhetherTheKeyIsWrong() {
        #expect(KeyCheck.from(httpStatus: 200) == .valid)
        // xAI répond 400 à une clé fausse : refusée, et non « à réessayer ».
        for status in [400, 401, 403] { #expect(KeyCheck.from(httpStatus: status) == .rejected(status)) }
        // Une limite ou une panne passagère : réessayer plus tard a du sens.
        for status in [429, 500, 502, 503] { #expect(KeyCheck.from(httpStatus: status) == .unverified(status)) }
    }

    @Test func providerStepNeedsAValidVoiceKey() {
        #expect(ProviderCheck.status(voice: .missing) == .todo)
        #expect(ProviderCheck.status(voice: .verifying) == .inProgress)
        #expect(ProviderCheck.status(voice: .valid) == .succeeded)
        #expect(ProviderCheck.status(voice: .rejected(401)) == .failed(.key(.rejected(401))))
        #expect(ProviderCheck.status(voice: .offline) == .failed(.key(.offline)))
    }

    // MARK: Touche

    @Test func fnSettingMattersOnlyForTheFnShortcut() {
        #expect(FunctionKey.settingMatters(shortcutIsFn: true, usage: 2))
        #expect(!FunctionKey.settingMatters(shortcutIsFn: true, usage: 0))
        #expect(!FunctionKey.settingMatters(shortcutIsFn: true, usage: nil))
        #expect(!FunctionKey.settingMatters(shortcutIsFn: false, usage: 2))
    }

    // MARK: Essai

    private func trial(dictating: Bool = false, _ outcome: DictationOutcome? = nil, route: VoiceRoute = .online, arrived: Bool = false,
                       waited: Double = 0, stalled: Double = 0, sincePress: Double? = nil) -> OnboardingStatus {
        TrialCheck.status(dictating: dictating, outcome: outcome, route: route, textArrived: arrived, waited: waited, stalled: stalled,
                          sincePress: sincePress)
    }

    @Test func trialFailuresNameTheirCause() {
        #expect(TrialCheck.failure(for: .inserted, route: .online) == nil)
        #expect(TrialCheck.failure(for: .microphoneDenied, route: .mac) == .microphone)
        #expect(TrialCheck.failure(for: .keyUnavailable, route: .online) == .key)
        #expect(TrialCheck.failure(for: .transcriptionFailed, route: .disconnected) == .network)
        #expect(TrialCheck.failure(for: .transcriptionFailed, route: .online) == .provider)
        // Sur ce Mac, ni le réseau ni un fournisseur n'y sont pour rien.
        #expect(TrialCheck.failure(for: .transcriptionFailed, route: .mac) == .voice)
        #expect(TrialCheck.failure(for: .noSpeech, route: .mac) == .noSpeech)
        #expect(TrialCheck.failure(for: .insertionFailed, route: .mac) == .paste)
        #expect(TrialCheck.failure(for: .cancelled, route: .mac) == .cancelled)
        #expect(TrialCheck.failure(for: .historyFailed, route: .mac) == .storage)
    }

    @Test func trialSucceedsOnlyWhenTheDictationLandsOnThePage() {
        // Du texte tapé à la main ne prouve rien.
        #expect(trial(arrived: true) == .todo)
        #expect(trial(dictating: true) == .inProgress)
        #expect(trial(.inserted, arrived: true) == .succeeded)
        #expect(trial(.pasteSent, waited: 0.5) == .inProgress)
        #expect(trial(.pasteSent, waited: TrialCheck.pasteGrace) == .failed(.trial(.paste)))
        #expect(trial(.transcriptionFailed, route: .disconnected) == .failed(.trial(.network)))
    }

    /// Un geste reçu sans qu'aucune écoute ne s'ouvre, ou une dictée qui n'avance plus, finit toujours par se dire.
    @Test func trialNeverWaitsForever() {
        #expect(trial(sincePress: 1) == .inProgress)
        #expect(trial(sincePress: TrialCheck.startGrace) == .failed(.trial(.notStarted)))
        // Une issue arrivée entre-temps l'emporte sur l'attente du geste.
        #expect(trial(.keyUnavailable, sincePress: TrialCheck.startGrace) == .failed(.trial(.key)))
        // L'écoute elle-même n'a pas de limite ; l'ouverture du micro et la fin de la dictée en ont une.
        #expect(trial(dictating: true) == .inProgress)
        #expect(trial(dictating: true, stalled: TrialCheck.stallLimit) == .failed(.trial(.timeout)))
        #expect(trial(dictating: true, route: .disconnected, stalled: TrialCheck.stallLimit) == .failed(.trial(.network)))
    }
}
