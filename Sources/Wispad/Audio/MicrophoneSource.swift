import CoreAudio
import Foundation
import WispadCore
import os

enum AudioCaptureError: LocalizedError {
    case noInput
    /// L'ouverture n'a pas rendu la main à temps : CoreAudio est figé, ou le micro ne répond pas.
    case stalled
    /// Le micro est réservé par une autre app.
    case busy
    case engine(String)

    var errorDescription: String? {
        switch self {
        case .noInput:
            return String(localized: "Aucun microphone n'est disponible.")
        case .stalled:
            return String(localized: "Le microphone ne répond pas.")
        case .busy:
            return String(localized: "Une autre app garde le microphone pour elle seule.")
        case .engine(let message):
            return message
        }
    }
}

/// Où va le son d'un micro ouvert.
struct MicrophoneSink: Sendable {
    /// Voies entrelacées, telles que le micro les livre, sur son fil de travail (jamais le fil temps réel).
    var samples: @Sendable (_ samples: UnsafeBufferPointer<Float>, _ channels: Int, _ sampleRate: Double) -> Void
    /// Le micro ne livrera plus rien : débranché, éteint, ou arrêté par macOS.
    var lost: @Sendable () -> Void
}

/// Un micro. `open` et `close` interrogent CoreAudio, qui peut bloquer sans limite : ils s'appellent toujours sur une
/// file qui ne sert qu'à ce micro (`MicrophoneLine`), que personne n'attend sans délai.
protocol MicrophoneSource: AnyObject, Sendable {
    func open(_ sink: MicrophoneSink) throws
    /// Remet tout de suite ce qui est déjà capté, sans toucher au micro : ne bloque jamais.
    func drain()
    func close()
}

/// Un micro lu directement auprès de CoreAudio, sans moteur audio.
///
/// AVAudioEngine cherchait le format du micro dans une boucle sans fin après certains changements de périphérique : la
/// file de toutes les dictées restait prise et Wispad n'écoutait plus jusqu'à sa relance (constaté le 22 décembre 2026).
/// Il livrait aussi le son par paquets de 100 ms ; ici, 20 ms.
final class HALMicrophone: MicrophoneSource, @unchecked Sendable {
    private let uid: String
    private let worker = DispatchQueue(label: "com.yatofix.wispad.micro.paquets", qos: .userInteractive)
    private let state = OSAllocatedUnfairLock(initialState: State())

    private struct State {
        var sampleRate = 0.0
        var opened: Opened?
    }

    /// Une classe, pas une structure : optimisée, la version installée ne rendait jamais la mémoire d'une structure sortie du
    /// verrou, soit 0,4 Mo par dictée (constaté le 26 décembre 2026). Les tests, compilés sans optimisation, ne le voient pas.
    private final class Opened: @unchecked Sendable {
        let device: AudioDeviceID
        let procedure: AudioDeviceIOProcID
        let tank: SampleTank
        let signal: any DispatchSourceUserDataAdd
        let watch: DeviceWatch
        let sink: MicrophoneSink

        init(device: AudioDeviceID, procedure: @escaping AudioDeviceIOProcID, tank: SampleTank, signal: any DispatchSourceUserDataAdd,
             watch: DeviceWatch, sink: MicrophoneSink) {
            (self.device, self.procedure, self.tank, self.signal, self.watch, self.sink) = (device, procedure, tank, signal, watch, sink)
        }
    }

    init(uid: String) {
        self.uid = uid
    }

    func open(_ sink: MicrophoneSink) throws {
        guard let device = AudioInputDevices.deviceID(for: uid) else { throw AudioCaptureError.noInput }
        let rate = HAL.sampleRate(device)
        let channels = HAL.inputChannels(device)
        guard rate > 0, channels > 0 else { throw AudioCaptureError.noInput }

        let tank = SampleTank(sampleRate: rate, channels: channels)
        let signal = DispatchSource.makeUserDataAddSource(queue: worker)
        var procedure: AudioDeviceIOProcID?
        let created = AudioDeviceCreateIOProcIDWithBlock(&procedure, device, nil) { _, input, _, _, _ in
            if tank.write(input) { signal.add(data: 1) }
        }
        guard created == noErr, let procedure else { throw Self.error(created) }
        HAL.leaveOutputAlone(device, for: procedure)
        let watch = DeviceWatch(device: device) { [weak self] change in
            switch change {
            case .lost: sink.lost()
            case .sampleRate(let rate): self?.state.withLock { $0.sampleRate = rate }
            }
        }
        state.withLock {
            $0.sampleRate = rate
            $0.opened = Opened(device: device, procedure: procedure, tank: tank, signal: signal, watch: watch, sink: sink)
        }
        signal.setEventHandler { [weak self] in self?.deliver() }
        signal.activate()
        let started = AudioDeviceStart(device, procedure)
        guard started == noErr else {
            close()
            throw Self.error(started)
        }
    }

    func drain() {
        worker.sync { deliver() }
    }

    func close() {
        guard let opened = state.withLock({ current -> Opened? in
            defer { current.opened = nil }
            return current.opened
        }) else { return }
        opened.watch.stop()
        AudioDeviceStop(opened.device, opened.procedure)
        AudioDeviceDestroyIOProcID(opened.device, opened.procedure)
        opened.signal.cancel()
    }

    /// Fil de travail.
    private func deliver() {
        let (opened, rate) = state.withLock { ($0.opened, $0.sampleRate) }
        guard let opened, rate > 0 else { return }
        opened.tank.take { samples, channels in opened.sink.samples(samples, channels, rate) }
    }

    private static func error(_ status: OSStatus) -> AudioCaptureError {
        switch status {
        case kAudioDevicePermissionsError: .busy
        case kAudioHardwareBadDeviceError, kAudioHardwareBadObjectError: .noInput
        default: .engine(String(localized: "Le microphone a refusé de démarrer (\(fourCharacterCode(status)))."))
        }
    }

    private static func fourCharacterCode(_ status: OSStatus) -> String {
        let bytes = withUnsafeBytes(of: UInt32(bitPattern: status).bigEndian) { Array($0) }
        guard bytes.allSatisfy({ (32..<127).contains($0) }) else { return String(status) }
        return String(decoding: bytes, as: UTF8.self)
    }
}

/// Changements d'un micro ouvert signalés par CoreAudio : disparu, arrêté, autre fréquence.
///
/// Fonction C et numéro, jamais un bloc : Swift remet à CoreAudio un bloc différent à l'ajout et au retrait, qui ne
/// retire alors rien. Un signal arrivé après l'arrêt ne trouve plus son numéro et s'ignore.
final class DeviceWatch: @unchecked Sendable {
    enum Change: Sendable {
        case lost
        case sampleRate(Double)
    }

    private struct Entry: Sendable {
        var device: AudioDeviceID
        var report: @Sendable (Change) -> Void
    }

    private static let entries = OSAllocatedUnfairLock<(next: Int, live: [Int: Entry])>(initialState: (1, [:]))
    /// Les lectures qui suivent un signal ne retiennent pas le fil de CoreAudio.
    private static let queue = DispatchQueue(label: "com.yatofix.wispad.micro.signaux", qos: .userInitiated, attributes: .concurrent)
    private static let system = AudioObjectID(kAudioObjectSystemObject)

    private let number: Int
    private let device: AudioDeviceID

    init(device: AudioDeviceID, report: @escaping @Sendable (Change) -> Void) {
        self.device = device
        number = Self.entries.withLock { current in
            defer { current.next += 1 }
            current.live[current.next] = Entry(device: device, report: report)
            return current.next
        }
        for (object, selector) in Self.watched(device) {
            var address = HAL.address(selector)
            AudioObjectAddPropertyListener(object, &address, Self.listener, UnsafeMutableRawPointer(bitPattern: number))
        }
    }

    func stop() {
        guard Self.entries.withLock({ $0.live.removeValue(forKey: number) }) != nil else { return }
        for (object, selector) in Self.watched(device) {
            var address = HAL.address(selector)
            AudioObjectRemovePropertyListener(object, &address, Self.listener, UnsafeMutableRawPointer(bitPattern: number))
        }
    }

    private static func watched(_ device: AudioDeviceID) -> [(AudioObjectID, AudioObjectPropertySelector)] {
        [(device, kAudioDevicePropertyDeviceIsAlive), (device, kAudioDevicePropertyIOStoppedAbnormally),
         (device, kAudioDevicePropertyNominalSampleRate), (system, kAudioHardwarePropertyServiceRestarted)]
    }

    private static let listener: AudioObjectPropertyListenerProc = { object, count, addresses, client in
        let number = Int(bitPattern: client)
        let selectors = (0..<Int(count)).map { addresses[$0].mSelector }
        DeviceWatch.queue.async { DeviceWatch.changed(number, selectors) }
        return noErr
    }

    private static func changed(_ number: Int, _ selectors: [AudioObjectPropertySelector]) {
        guard let entry = entries.withLock({ $0.live[number] }) else { return }
        for selector in selectors {
            switch selector {
            case kAudioDevicePropertyDeviceIsAlive:
                if !HAL.isAlive(entry.device) { entry.report(.lost) }
            case kAudioDevicePropertyIOStoppedAbnormally, kAudioHardwarePropertyServiceRestarted:
                entry.report(.lost)
            case kAudioDevicePropertyNominalSampleRate:
                let rate = HAL.sampleRate(entry.device)
                if rate > 0 { entry.report(.sampleRate(rate)) }
            default:
                break
            }
        }
    }
}
