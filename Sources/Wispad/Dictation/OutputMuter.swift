import AudioToolbox
import CoreAudio
import Foundation
import WispadCore

/// Coupe le son du Mac pendant une dictée et le rétablit ensuite. Ne touche à rien si le son était déjà coupé.
/// Chaque sortie coupée est notée dans les préférences jusqu'à son rétablissement réussi : après un plantage, un casque
/// débranché pendant la dictée ou un refus de CoreAudio, elle est rétablie au lancement ou à la dictée suivante.
@MainActor
final class OutputMuter {
    static let shared = OutputMuter()
    private static let storeKey = "wispad.output.muted"
    private let output: OutputDevices
    private let defaults: UserDefaults

    init(output: OutputDevices = OutputDevices(), defaults: UserDefaults = .standard) {
        self.output = output
        self.defaults = defaults
    }

    /// Coupe la sortie par défaut si la règle le demande.
    func mute(enabled: Bool, mode: OutputMuteMode) {
        restore()
        guard let device = output.current(), let uid = output.uid(device) else { return }
        let alreadyMuted = (output.isMuted(device) ?? false) || (output.volume(device) ?? 1) == 0
        guard OutputMutePolicy.shouldMute(enabled: enabled, mode: mode, outputIsHeadphones: output.isHeadphones(device),
                                          alreadyMuted: alreadyMuted) else { return }
        if output.setMuted(device, true) {
            notes.append(["uid": uid])
        } else if let volume = output.volume(device), output.setVolume(device, 0) {
            notes.append(["uid": uid, "volume": volume])
        }
    }

    /// Rétablit le son coupé par Wispad, pendant cette dictée ou avant.
    func restore() {
        let muted = notes
        guard !muted.isEmpty else { return }
        notes = muted.filter { note in
            guard let uid = note["uid"] as? String else { return false }
            guard let device = output.device(uid) else { return true }
            let restored = (note["volume"] as? Float).map { output.setVolume(device, $0) } ?? output.setMuted(device, false)
            return !restored
        }
    }

    /// Sorties coupées par Wispad et pas encore rétablies. Les versions précédentes n'en notaient qu'une, sans tableau.
    private var notes: [[String: Any]] {
        get {
            defaults.array(forKey: Self.storeKey) as? [[String: Any]]
                ?? defaults.dictionary(forKey: Self.storeKey).map { [$0] } ?? []
        }
        set {
            if newValue.isEmpty { defaults.removeObject(forKey: Self.storeKey) } else { defaults.set(newValue, forKey: Self.storeKey) }
        }
    }
}

/// Sorties audio du Mac (CoreAudio), remplacées dans les tests : jamais le vrai son.
struct OutputDevices {
    var current: () -> AudioDeviceID? = { Self.defaultOutput() }
    var uid: (AudioDeviceID) -> String? = { Self.uid(of: $0) }
    var device: (String) -> AudioDeviceID? = { Self.deviceID(uid: $0) }
    var isHeadphones: (AudioDeviceID) -> Bool = { Self.isHeadphones($0) }
    var isMuted: (AudioDeviceID) -> Bool? = { Self.readMute($0) }
    /// Faux si la sortie n'a pas d'interrupteur, ou le refuse.
    var setMuted: (AudioDeviceID, Bool) -> Bool = { Self.canSetMute($0) && Self.setMute($0, $1) }
    var volume: (AudioDeviceID) -> Float? = { Self.readVolume($0) }
    var setVolume: (AudioDeviceID, Float) -> Bool = { Self.setVolume($0, $1) }

    // MARK: - Core Audio

    private static func address(_ selector: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    private static func defaultOutput() -> AudioDeviceID? {
        var device = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var where_ = address(kAudioHardwarePropertyDefaultOutputDevice)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &where_, 0, nil, &size, &device) == noErr, device != 0 else { return nil }
        return device
    }

    /// Casque : Bluetooth (AirPods…) ou prise jack du Mac. Le reste (haut-parleurs du Mac, écran, HDMI…) : haut-parleurs.
    static func isHeadphones(_ device: AudioDeviceID) -> Bool {
        var transport = UInt32(0)
        var size = UInt32(MemoryLayout<UInt32>.size)
        var where_ = address(kAudioDevicePropertyTransportType)
        if AudioObjectGetPropertyData(device, &where_, 0, nil, &size, &transport) == noErr,
           transport == kAudioDeviceTransportTypeBluetooth || transport == kAudioDeviceTransportTypeBluetoothLE {
            return true
        }
        var source = UInt32(0)
        size = UInt32(MemoryLayout<UInt32>.size)
        var sourceAddress = address(kAudioDevicePropertyDataSource, kAudioDevicePropertyScopeOutput)
        if AudioObjectHasProperty(device, &sourceAddress),
           AudioObjectGetPropertyData(device, &sourceAddress, 0, nil, &size, &source) == noErr {
            return source == 0x6864706E // 'hdpn' : casque branché sur la prise jack
        }
        return false
    }

    private static func readMute(_ device: AudioDeviceID) -> Bool? {
        var value = UInt32(0)
        var size = UInt32(MemoryLayout<UInt32>.size)
        var where_ = address(kAudioDevicePropertyMute, kAudioDevicePropertyScopeOutput)
        guard AudioObjectHasProperty(device, &where_), AudioObjectGetPropertyData(device, &where_, 0, nil, &size, &value) == noErr else { return nil }
        return value != 0
    }

    private static func canSetMute(_ device: AudioDeviceID) -> Bool {
        var where_ = address(kAudioDevicePropertyMute, kAudioDevicePropertyScopeOutput)
        var settable: DarwinBoolean = false
        return AudioObjectHasProperty(device, &where_) && AudioObjectIsPropertySettable(device, &where_, &settable) == noErr && settable.boolValue
    }

    private static func setMute(_ device: AudioDeviceID, _ on: Bool) -> Bool {
        var value = UInt32(on ? 1 : 0)
        var where_ = address(kAudioDevicePropertyMute, kAudioDevicePropertyScopeOutput)
        return AudioObjectSetPropertyData(device, &where_, 0, nil, UInt32(MemoryLayout<UInt32>.size), &value) == noErr
    }

    private static func readVolume(_ device: AudioDeviceID) -> Float32? {
        var value = Float32(0)
        var size = UInt32(MemoryLayout<Float32>.size)
        var where_ = address(kAudioHardwareServiceDeviceProperty_VirtualMainVolume, kAudioDevicePropertyScopeOutput)
        guard AudioObjectHasProperty(device, &where_), AudioObjectGetPropertyData(device, &where_, 0, nil, &size, &value) == noErr else { return nil }
        return value
    }

    private static func setVolume(_ device: AudioDeviceID, _ volume: Float32) -> Bool {
        var value = volume
        var where_ = address(kAudioHardwareServiceDeviceProperty_VirtualMainVolume, kAudioDevicePropertyScopeOutput)
        return AudioObjectSetPropertyData(device, &where_, 0, nil, UInt32(MemoryLayout<Float32>.size), &value) == noErr
    }

    private static func uid(of device: AudioDeviceID) -> String? {
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        var where_ = address(kAudioDevicePropertyDeviceUID)
        guard AudioObjectGetPropertyData(device, &where_, 0, nil, &size, &value) == noErr, let value else { return nil }
        return value.takeRetainedValue() as String
    }

    private static func deviceID(uid: String) -> AudioDeviceID? {
        var device = AudioDeviceID(0)
        var cfUID = uid as CFString
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var where_ = address(kAudioHardwarePropertyTranslateUIDToDevice)
        let status = withUnsafeMutablePointer(to: &cfUID) { pointer in
            AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &where_, UInt32(MemoryLayout<CFString>.size), pointer, &size, &device)
        }
        return status == noErr && device != 0 ? device : nil
    }
}
