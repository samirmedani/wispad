import AVFoundation
import Foundation
@testable import WispadApp
@testable import WispadCore

/// Horloge et réponses de macOS simulées : aucune vraie autorisation, aucun micro, aucun réglage système.
@MainActor
final class FakeMac {
    var reading = PermissionReading.nothing
    /// L'écoute du clavier a reçu une frappe.
    var hears = true
    var clock = Date(timeIntervalSince1970: 1_000_000)
    var controlRequests = 0
    var guides: [Int] = []
    var microphoneRequests = 0
    var opened: [PermissionKind] = []
    var keyboardSettingsOpened = 0
    var relaunches = 0
    var reinstalls = 0
    /// Lectures des autorisations : chaque passage du sondage en fait une.
    var permissionReads = 0
    var fnUsage: Int?
    /// Micros branchés et micro du système ; vides : un Mac sans micro.
    var devices = [AudioInputDevice(uid: "fixture-builtin", name: "Fixture")]
    var systemDevice: AudioInputDevice? = AudioInputDevice(uid: "fixture-builtin", name: "Fixture")
    let meter = FakeMeter()
    /// Mesure à ouvrir à la place de la fausse habituelle (ouverture qui ne rend jamais la main).
    var meterInUse: (any MicrophoneMetering)?

    var system: OnboardingSystem {
        var system = OnboardingSystem()
        system.permissions = { [self] in
            permissionReads += 1
            return reading
        }
        // Le sondage lit aussi ce macOS simulé sur place : ces tests en attendent l'effet dès le retour de `tick()`.
        // Sa lecture hors du fil principal est prouvée par `WelcomePollTests`.
        system.pollPermissions = nil
        system.requestMicrophone = { [self] in
            microphoneRequests += 1
            return reading.microphone == .authorized
        }
        system.requestControl = { [self] in controlRequests += 1 }
        system.showGuide = { [self] steps in guides.append(steps.count) }
        system.openSettings = { [self] kind in opened.append(kind) }
        system.openKeyboardSettings = { [self] in keyboardSettingsOpened += 1 }
        system.relaunch = { [self] in relaunches += 1 }
        system.reinstallKeyboard = { [self] model in
            reinstalls += 1
            // L'écoute réinstallée dit jusqu'où elle porte, comme la vraie.
            let keyboard = reading.keyboard
            model.keyboardReach = keyboard.access == .everywhere && !keyboard.listenRefused ? .everywhere : .ownWindows(keyboard)
        }
        system.keyboardHears = { [self] _ in hears }
        system.inputDevices = { [self] in devices }
        system.systemInput = { [self] in systemDevice }
        system.makeMeter = { [self] in meterInUse ?? meter }
        system.fnUsage = { [self] in fnUsage }
        system.now = { [self] in clock }
        return system
    }

    func grantAll() { reading = .all }
}

extension PermissionReading {
    static let nothing = PermissionReading(microphone: .notDetermined, keyboard: KeyboardPermissions(), launchAtLogin: false)
    static let all = PermissionReading(microphone: .authorized, keyboard: .all, launchAtLogin: true)
}

final class FakeMeter: MicrophoneMetering, @unchecked Sendable {
    @Guarded var onSound: (@MainActor @Sendable (SoundLevel) -> Void)?
    @Guarded var starts = 0
    @Guarded var stops = 0

    func start(deviceUID: String?, onSound: @escaping @MainActor @Sendable (SoundLevel) -> Void) async throws {
        starts += 1
        self.onSound = onSound
    }

    func stop() { stops += 1 }

    /// Une pièce calme, puis une voix.
    @MainActor func speak() {
        for _ in 0..<20 { onSound?(SoundLevel(decibels: -62, seconds: 0.05)) }
        for _ in 0..<16 { onSound?(SoundLevel(decibels: -26, seconds: 0.05)) }
    }
}

/// Ouverture du micro qui ne rend jamais la main (périphérique bloqué), jusqu'à `release`.
final class StuckMeter: MicrophoneMetering, @unchecked Sendable {
    private let gate = AsyncResult<Void>()
    @Guarded var starts = 0
    @Guarded var stops = 0

    func start(deviceUID: String?, onSound: @escaping @MainActor @Sendable (SoundLevel) -> Void) async throws {
        starts += 1
        try await gate.value()
    }

    func stop() { stops += 1 }

    func release() { gate.resolve(.success(())) }
}

/// Un geste de dictée, tel que l'écoute du clavier le transmet.
func gesture(_ effects: [GestureEffect] = [], pressedAt: Int? = 1) -> HotkeyOutput {
    var output = HotkeyOutput()
    output.pressedAt = pressedAt
    output.effects = effects
    return output
}

/// Attend qu'une condition devienne vraie, sans bloquer le fil principal : rend la main dès qu'elle l'est, les 15 s ne
/// servent qu'aux machines de CI chargées. Jamais pour prouver une absence.
@MainActor
func settles(_ condition: () -> Bool, seconds: Double = 15) async -> Bool {
    let deadline = Date().addingTimeInterval(seconds)
    while !condition() {
        if Date() > deadline { return false }
        try? await Task.sleep(nanoseconds: 10_000_000)
    }
    return true
}
