import AudioToolbox
import AVFoundation
import CoreAudio
import Foundation
import os

/// Micro (périphérique d'entrée) vu par CoreAudio.
struct AudioInputDevice: Identifiable, Hashable, Sendable {
    var uid: String
    var name: String
    var id: String { uid }
}

/// Périphériques d'entrée du Mac. Lecture seule, sauf le choix du micro d'un moteur audio de Wispad : le micro
/// du système n'est jamais modifié.
enum AudioInputDevices {
    private struct CacheState: Sendable {
        var devicesGeneration: UInt64 = 0
        var devices: [AudioInputDevice]?
        var deviceIDsByUID: [String: AudioDeviceID]?
        var defaultGeneration: UInt64 = 0
        var systemDefaultCached = false
        var systemDefault: AudioInputDevice?
    }

    private struct ListenerStatus: Sendable {
        var devices: Bool
        var defaultDevice: Bool
    }

    private static let cache = OSAllocatedUnfairLock(initialState: CacheState())
    private static let listenerQueue = DispatchQueue(label: "com.yatofix.wispad.audio-devices", qos: .utility)
    /// Écoutes CoreAudio posées une fois sur l'objet système ; invalident le cache dès qu'un micro change.
    private static let listeners: ListenerStatus = installListeners()

    static func all() -> [AudioInputDevice] {
        let listening = listeners.devices
        let snapshot: ([AudioInputDevice]?, UInt64) = cache.withLock { state in
            (listening ? state.devices : nil, state.devicesGeneration)
        }
        if let cached = snapshot.0 { return cached }
        let loaded = loadDevices()
        if listening {
            cache.withLock { state in
                guard state.devicesGeneration == snapshot.1 else { return }
                state.devices = loaded.devices
                state.deviceIDsByUID = loaded.idsByUID
            }
        }
        return loaded.devices
    }

    /// Micro choisi dans Réglages Système › Son › Entrée.
    static func systemDefault() -> AudioInputDevice? {
        let listening = listeners.defaultDevice && listeners.devices
        let snapshot: (Bool, AudioInputDevice?, UInt64) = cache.withLock { state in
            (listening && state.systemDefaultCached, state.systemDefault, state.defaultGeneration)
        }
        if snapshot.0 { return snapshot.1 }
        let current = readSystemDefault()
        if listening {
            cache.withLock { state in
                guard state.defaultGeneration == snapshot.2 else { return }
                state.systemDefault = current
                state.systemDefaultCached = true
            }
        }
        return current
    }

    /// Fait écouter ce micro au moteur, avant son démarrage. Faux si le micro a disparu entre-temps : le moteur
    /// garde alors celui du système.
    @discardableResult
    static func use(_ uid: String, in engine: AVAudioEngine) -> Bool {
        guard let unit = engine.inputNode.audioUnit else { return false }
        let listening = listeners.devices
        let cachedID: AudioDeviceID? = listening ? cache.withLock { $0.deviceIDsByUID?[uid] } : nil
        if let cachedID, setInputDevice(cachedID, on: unit) {
            return true
        }
        // Cache absent ou périmé juste avant la notification CoreAudio : relecture fraîche de la HAL.
        let generation = cache.withLock { state -> UInt64 in
            if cachedID != nil {
                state.devicesGeneration &+= 1
                state.devices = nil
                state.deviceIDsByUID = nil
            }
            return state.devicesGeneration
        }
        let loaded = loadDevices()
        if listening {
            cache.withLock { state in
                guard state.devicesGeneration == generation else { return }
                state.devices = loaded.devices
                state.deviceIDsByUID = loaded.idsByUID
            }
        }
        guard let device = loaded.idsByUID[uid] else { return false }
        return setInputDevice(device, on: unit)
    }

    private static func setInputDevice(_ device: AudioDeviceID, on unit: AudioUnit) -> Bool {
        var chosen = device
        let status = AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0,
                                          &chosen, UInt32(MemoryLayout<AudioDeviceID>.size))
        return status == noErr
    }

    private static func installListeners() -> ListenerStatus {
        let system = AudioObjectID(kAudioObjectSystemObject)
        var devicesAddress = address(kAudioHardwarePropertyDevices)
        let devicesStatus = AudioObjectAddPropertyListenerBlock(system, &devicesAddress, listenerQueue) { _, _ in
            cache.withLock { state in
                state.devicesGeneration &+= 1
                state.devices = nil
                state.deviceIDsByUID = nil
                state.defaultGeneration &+= 1
                state.systemDefaultCached = false
                state.systemDefault = nil
            }
        }
        var defaultAddress = address(kAudioHardwarePropertyDefaultInputDevice)
        let defaultStatus = AudioObjectAddPropertyListenerBlock(system, &defaultAddress, listenerQueue) { _, _ in
            cache.withLock { state in
                state.defaultGeneration &+= 1
                state.systemDefaultCached = false
                state.systemDefault = nil
            }
        }
        return ListenerStatus(devices: devicesStatus == noErr, defaultDevice: defaultStatus == noErr)
    }

    private static func loadDevices() -> (devices: [AudioInputDevice], idsByUID: [String: AudioDeviceID]) {
        var devices: [AudioInputDevice] = []
        var idsByUID: [String: AudioDeviceID] = [:]
        for device in deviceIDs() {
            guard inputChannels(device) > 0,
                  let uid = string(device, kAudioDevicePropertyDeviceUID),
                  let name = string(device, kAudioObjectPropertyName) else { continue }
            devices.append(AudioInputDevice(uid: uid, name: name))
            idsByUID[uid] = device
        }
        return (devices, idsByUID)
    }

    private static func readSystemDefault() -> AudioInputDevice? {
        var address = Self.address(kAudioHardwarePropertyDefaultInputDevice)
        var device = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device) == noErr,
              device != 0,
              let uid = string(device, kAudioDevicePropertyDeviceUID),
              let name = string(device, kAudioObjectPropertyName) else { return nil }
        return AudioInputDevice(uid: uid, name: name)
    }

    private static func address(_ selector: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    private static func deviceIDs() -> [AudioDeviceID] {
        var address = Self.address(kAudioHardwarePropertyDevices)
        var size: UInt32 = 0
        let system = AudioObjectID(kAudioObjectSystemObject)
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        var devices = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &devices) == noErr else { return [] }
        return devices
    }

    private static func inputChannels(_ device: AudioDeviceID) -> Int {
        var address = Self.address(kAudioDevicePropertyStreamConfiguration, kAudioObjectPropertyScopeInput)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(device, &address, 0, nil, &size) == noErr, size > 0 else { return 0 }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, raw) == noErr else { return 0 }
        let buffers = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        return buffers.reduce(0) { $0 + Int($1.mNumberChannels) }
    }

    private static func string(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var address = Self.address(selector)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr, let value else { return nil }
        return value.takeRetainedValue() as String
    }
}
