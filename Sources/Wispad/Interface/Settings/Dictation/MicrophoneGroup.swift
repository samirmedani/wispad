import SwiftUI
import WispadCore

/// Le micro des dictées : lequel, est-ce qu'il t'entend, et ce qu'il laisse passer.
struct MicrophoneGroup: View {
    /// CoreAudio peut faire attendre : jamais sur un fil de Swift concurrency.
    private static let listing = BlockingQueue(label: "wispad.micros")

    @Environment(AppModel.self) private var model
    @State private var devices: [AudioInputDevice] = []
    @State private var system: AudioInputDevice?
    @State private var test = MicrophoneTest()

    var body: some View {
        SettingGroup(String(localized: "Micro et son")) {
            SettingRow(String(localized: "Micro"), test.verdict ?? String(localized: "Ouvert seulement pendant que tu dictes.")) {
                HStack(spacing: 8) {
                    Picker("Micro", selection: chosen) {
                        Text(system.map { String(localized: "Celui du Mac (\($0.name))") } ?? String(localized: "Celui du Mac")).tag("")
                        ForEach(devices) { Text($0.name).tag($0.uid) }
                    }
                    .labelsHidden()
                    .fixedSize()
                    Button(test.isRunning ? "Arrêter" : "Essayer") { test.isRunning ? test.stop() : test.start(uid: effective) }
                        .buttonStyle(.quiet)
                        .disabled(model.microphoneStatus != .authorized || model.coordinator.phase != .idle)
                }
            }
            if test.isRunning {
                SettingLine { InkThread(isOpen: test.isOpen, string: test.string).padding(.vertical, 2) }
            }
            SettingToggle(String(localized: "Réduire le bruit"), isolation, isOn: model.setting(\.voiceIsolation) { model.prepareVoiceIsolation() })
            SettingToggle(String(localized: "Couper le son du Mac"), String(localized: "La musique se tait pendant que tu parles, puis reprend."),
                          isOn: model.setting(\.muteWhileDictating))
            if model.settings.muteWhileDictating {
                SettingRow(String(localized: "Avec un casque"), String(localized: "Ton micro n'entend pas la musique : elle peut continuer.")) {
                    Segments(selection: model.setting(\.muteMode), options: [.speakersOnly, .always]) {
                        $0 == .always ? String(localized: "Couper aussi") : String(localized: "Laisser jouer")
                    }
                }
            }
        }
        .task {
            // Un micro branché ou débranché pendant qu'on regarde se voit aussitôt.
            while !Task.isCancelled {
                let found = await Self.listing.run { (AudioInputDevices.all(), AudioInputDevices.systemDefault()) }
                if found.0 != devices { devices = found.0 }
                if found.1 != system { system = found.1 }
                try? await Task.sleep(for: .seconds(2))
            }
        }
        .onChange(of: model.coordinator.phase) { _, phase in if phase != .idle { test.stop() } }
        .onDisappear { test.stop() }
    }

    /// Micro choisi, tant qu'il est branché ; nil : celui du Mac.
    private var effective: String? {
        let saved = model.settings.microphoneUID
        return InputDeviceChoice.effectiveUID(saved: saved.isEmpty ? nil : saved, available: devices.map(\.uid))
    }

    private var chosen: Binding<String> {
        Binding(get: { effective ?? "" }, set: { uid in
            model.settings.microphoneUID = uid
            model.saveSettings()
            if test.isRunning { test.start(uid: uid.isEmpty ? nil : uid) }
        })
    }

    private var isolation: String {
        if model.settings.voiceIsolation {
            if let effective, effective != system?.uid {
                return String(localized: "Sans effet ici : macOS ne traite que le micro du Mac.")
            }
            if model.dependencies.makeCapture().voiceIsolationRefused {
                return String(localized: "Ce micro ne le permet pas : tes dictées passent sans traitement.")
            }
        }
        return String(localized: "Le traitement des appels FaceTime, pour une pièce qui résonne ou un Mac un peu loin.")
    }
}

/// Le trait de la bulle, agité par un micro ouvert depuis les réglages.
struct InkThread: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var isOpen: Bool
    var string: (Date) -> VoiceString

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60)) { timeline in
            VoiceThread(string: string(timeline.date), tone: isOpen ? .voice : .opening, reduceMotion: reduceMotion)
        }
        .frame(height: 44)
        .frame(maxWidth: .infinity)
        .background(Capsule().fill(Palette.ink))
        .accessibilityHidden(true)
    }
}

/// Essai d'un micro depuis les réglages : ouvert par un clic, refermé seul au bout de vingt secondes. Rien n'est gardé.
@MainActor
@Observable
final class MicrophoneTest {
    static let limit = Duration.seconds(20)
    /// Sans voix au bout de ce temps, on dit quoi vérifier.
    static let patience = Duration.seconds(5)

    private(set) var isRunning = false
    private(set) var isOpen = false
    /// Ce que l'essai a montré ; nil avant le premier.
    private(set) var verdict: String?
    @ObservationIgnored var makeMeter: @MainActor () -> any MicrophoneMetering = { MicrophoneMeter() }
    @ObservationIgnored private var meter: (any MicrophoneMetering)?
    @ObservationIgnored private var detector = VoiceDetector()
    @ObservationIgnored private var bands: [Float] = []
    @ObservationIgnored private var string = VoiceString()
    @ObservationIgnored private var last: Date?
    @ObservationIgnored private var run: Task<Void, Never>?

    func start(uid: String?) {
        stop()
        let meter = makeMeter()
        self.meter = meter
        isRunning = true
        verdict = String(localized: "Dis quelques mots.")
        run = Task { [weak self] in
            do {
                try await meter.start(deviceUID: uid) { [weak self] sound in self?.heard(sound, from: meter) }
            } catch {
                guard let self, self.meter === meter else { return }
                self.stop()
                self.verdict = String(localized: "Ce micro ne s'ouvre pas. Une autre app l'occupe peut-être.")
                return
            }
            guard let self, self.meter === meter else { return meter.stop() }
            self.isOpen = true
            guard (try? await Task.sleep(for: Self.patience)) != nil else { return }
            if !self.detector.detected { self.verdict = String(localized: "Aucune voix. Vérifie que ce micro n'est pas coupé, ou choisis-en un autre.") }
            guard (try? await Task.sleep(for: Self.limit - Self.patience)) != nil else { return }
            self.stop()
        }
    }

    func stop() {
        run?.cancel()
        meter?.stop()
        (run, meter) = (nil, nil)
        (isRunning, isOpen) = (false, false)
        (detector, bands, string, last) = (VoiceDetector(), [], VoiceString(), nil)
    }

    private func heard(_ sound: SoundLevel, from meter: any MicrophoneMetering) {
        guard self.meter === meter else { return }
        bands = sound.bands
        guard !detector.detected else { return }
        detector.add(level: sound.decibels, seconds: sound.seconds)
        if detector.detected { verdict = String(localized: "Il t'entend bien.") }
    }

    /// L'onde à cet instant.
    func string(at date: Date) -> VoiceString {
        let elapsed = min(0.1, max(0, last.map { date.timeIntervalSince($0) } ?? 0))
        last = date
        string.advance(by: elapsed, bands: bands)
        return string
    }
}
