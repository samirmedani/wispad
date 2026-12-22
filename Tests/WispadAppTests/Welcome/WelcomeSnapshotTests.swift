import AVFoundation
import LocalVoice
import SwiftUI
import Testing
@testable import WispadApp
@testable import WispadCore

/// Un écran de l'accueil, dans un état précis.
@MainActor
struct WelcomeScene {
    let name: String
    var step: OnboardingStep
    var settings = AppSettings.local
    var voice: @MainActor (URL) -> VoiceEngine = { FakeVoice.engine(in: $0, ready: [.precise]) }
    var before: @MainActor (WelcomeFixture) -> Void = { $0.mac.grantAll() }
    var after: @MainActor (WelcomeFixture, OnboardingController) async -> Void = { _, _ in }

    static let all: [WelcomeScene] = [
        WelcomeScene(name: "bienvenue", step: .welcome, voice: { FakeVoice.engine(in: $0, received: 150_000_000) }),
        WelcomeScene(name: "bienvenue-en-ligne", step: .welcome, settings: .online),
        WelcomeScene(name: "micro-demande", step: .microphone, before: { _ in }),
        WelcomeScene(name: "micro-ecoute", step: .microphone, after: { fixture, guide in
            _ = await settles { guide.meterOpened }
            for _ in 0..<6 { fixture.mac.meter.onSound?(SoundLevel(decibels: -52, seconds: 0.05)) }
        }),
        WelcomeScene(name: "micro-entendu", step: .microphone, after: { fixture, guide in
            _ = await settles { guide.meterOpened }
            fixture.mac.meter.speak()
        }),
        WelcomeScene(name: "micro-coupe", step: .microphone, before: { $0.mac.reading.microphone = .denied }),
        WelcomeScene(name: "micro-silence", step: .microphone, after: { fixture, guide in
            _ = await settles { guide.meterOpened }
            fixture.mac.clock += MicrophoneCheck.silenceTimeout + 1
            guide.tick()
        }),
        WelcomeScene(name: "micro-absent", step: .microphone, before: {
            $0.mac.grantAll()
            $0.mac.devices = []
            $0.mac.systemDevice = nil
        }),
        WelcomeScene(name: "cle-manquante", step: .key, settings: .online),
        WelcomeScene(name: "cle-refusee", step: .key, settings: .online, before: {
            $0.mac.grantAll()
            $0.keys["xai"] = "fixture"
            $0.status = 401
        }, after: { _, guide in _ = await settles { guide.voiceKeyCheck != .verifying } }),
        WelcomeScene(name: "cle-verifiee", step: .key, settings: .online, before: {
            $0.mac.grantAll()
            $0.keys["xai"] = "fixture"
        }, after: { _, guide in _ = await settles { guide.voiceKeyCheck == .valid } }),
        WelcomeScene(name: "essai", step: .trial, before: {
            $0.mac.grantAll()
            $0.mac.fnUsage = 2
        }),
        WelcomeScene(name: "essai-en-chemin", step: .trial, voice: { FakeVoice.engine(in: $0, received: 150_000_000) }),
        WelcomeScene(name: "essai-reussi", step: .trial, after: { fixture, guide in
            guide.receiveDictation("On se retrouve à dix-neuf heures devant la gare, je prends les billets.")
            fixture.model.noteCompletion(DictationTrace(origin: .hold, outcome: .inserted))
        }),
        WelcomeScene(name: "essai-rate", step: .trial, after: { fixture, _ in
            fixture.model.noteCompletion(DictationTrace(origin: .hold, outcome: .noSpeech))
        }),
        WelcomeScene(name: "partout", step: .everywhere, before: { $0.mac.reading.microphone = .authorized }),
        WelcomeScene(name: "partout-quelques-apps", step: .everywhere, before: {
            $0.mac.reading = PermissionReading(microphone: .authorized, keyboard: KeyboardPermissions(access: .someApps), launchAtLogin: false)
        }),
        WelcomeScene(name: "partout-touche", step: .everywhere),
        WelcomeScene(name: "partout-sourd", step: .everywhere, before: {
            $0.mac.reading = PermissionReading(microphone: .authorized, keyboard: KeyboardPermissions(access: .everywhere, listenRefused: true), launchAtLogin: false)
        }),
        WelcomeScene(name: "partout-pret", step: .everywhere, after: { fixture, _ in _ = fixture.model.shortcutReceived(gesture()) }),
        WelcomeScene(name: "fin", step: .finish),
        WelcomeScene(name: "fin-sans-acces", step: .finish, before: {
            $0.mac.reading.microphone = .authorized
            $0.model.plainShortcut = PlainShortcut.standard
        }),
    ]
}

@MainActor
@Suite("Images de l'accueil", .serialized)
struct WelcomeSnapshotTests {
    @Test("Chaque étape se dessine, claire et sombre")
    func stages() async throws {
        for scene in WelcomeScene.all {
            for dark in Snapshot.appearances { try await draw(scene, dark: dark) }
        }
    }

    private func draw(_ scene: WelcomeScene, dark: Bool) async throws {
        let fixture = try WelcomeFixture(settings: scene.settings, voice: scene.voice)
        defer { fixture.dispose() }
        fixture.model.followVoice()
        scene.before(fixture)
        let guide = fixture.guide(at: scene.step)
        // L'écran est affiché quand son état arrive, comme en vrai.
        let arrival = Task {
            try? await Task.sleep(for: .milliseconds(120))
            await scene.after(fixture, guide)
        }
        let image = await Snapshot.settled("accueil-\(scene.name)-\(dark ? "sombre" : "clair")", size: CGSize(width: 860, height: 620), dark: dark,
                                           after: .milliseconds(700)) {
            WelcomeStage(controller: guide).environment(fixture.model)
        }
        await arrival.value
        #expect(image != nil, "\(scene.name)")
    }
}
