import CoreAudio
import Foundation
import WispadCore
import os

/// Micro (périphérique d'entrée) vu par CoreAudio.
struct AudioInputDevice: Identifiable, Hashable, Sendable {
    /// Branchement du micro : il décide du temps laissé à son ouverture et de l'ordre des micros de secours.
    enum Transport: Hashable, Sendable {
        case builtIn, wired, bluetooth, continuity, virtual, other
    }

    var uid: String
    var name: String
    var transport = Transport.other
    var id: String { uid }
}

/// Périphériques d'entrée du Mac, en lecture seule : le micro du système n'est jamais modifié.
///
/// Chaque lecture peut bloquer si CoreAudio est figé. Pendant une dictée, elles se font donc sur la file jetable de
/// l'écoute (`MicrophoneLine`), jamais sur le fil principal.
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

    /// Au lancement, en arrière-plan et sans ouvrir de micro : lie Wispad à CoreAudio et lit la liste, pour que la
    /// première dictée ne l'attende pas.
    static func prepare() {
        DispatchQueue(label: "com.yatofix.wispad.audio-preload", qos: .userInitiated).async {
            _ = all()
            _ = systemDefault()
        }
    }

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

    /// Identifiant CoreAudio de ce micro, relu si le cache ne le connaît pas ; nil s'il n'est plus branché.
    static func deviceID(for uid: String) -> AudioDeviceID? {
        if listeners.devices, let known = cache.withLock({ $0.deviceIDsByUID?[uid] }), HAL.isAlive(known) { return known }
        invalidate()
        _ = all()
        if let known = cache.withLock({ $0.deviceIDsByUID?[uid] }) { return known }
        return loadDevices().idsByUID[uid]
    }

    /// Micros à essayer pour une écoute, du meilleur au dernier recours : celui choisi dans Wispad, celui du système,
    /// celui du Mac, puis un micro filaire. Un micro virtuel (qui ne capte rien) ou celui d'un iPhone (qui s'allume)
    /// n'est jamais pris de lui-même.
    static func preferred(chosen: String?, excluding lost: Set<String> = []) -> [AudioInputDevice] {
        order(all(), chosen: chosen, systemDefault: systemDefault(), excluding: lost)
    }

    static func order(_ devices: [AudioInputDevice], chosen: String?, systemDefault: AudioInputDevice?,
                      excluding lost: Set<String> = []) -> [AudioInputDevice] {
        var ordered: [AudioInputDevice] = []
        func add(_ device: AudioInputDevice?) {
            guard let device, !lost.contains(device.uid), !ordered.contains(where: { $0.uid == device.uid }) else { return }
            ordered.append(device)
        }
        if let chosen { add(devices.first { $0.uid == chosen }) }
        // Le micro du système peut manquer à la liste (elle se relit au même instant) : il reste essayé.
        add(systemDefault.flatMap { wanted in devices.first { $0.uid == wanted.uid } ?? wanted })
        add(devices.first { $0.transport == .builtIn })
        add(devices.first { $0.transport == .wired })
        return ordered
    }

    private static func invalidate() {
        cache.withLock { state in
            state.devicesGeneration &+= 1
            state.devices = nil
            state.deviceIDsByUID = nil
        }
    }

    private static func installListeners() -> ListenerStatus {
        let system = AudioObjectID(kAudioObjectSystemObject)
        var devicesAddress = HAL.address(kAudioHardwarePropertyDevices)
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
        var defaultAddress = HAL.address(kAudioHardwarePropertyDefaultInputDevice)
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
        for id in HAL.deviceIDs() where HAL.inputChannels(id) > 0 {
            guard let device = describe(id) else { continue }
            devices.append(device)
            idsByUID[device.uid] = id
        }
        return (devices, idsByUID)
    }

    private static func readSystemDefault() -> AudioInputDevice? {
        let id: AudioDeviceID = HAL.value(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultInputDevice) ?? 0
        return id == 0 ? nil : describe(id)
    }

    private static func describe(_ id: AudioDeviceID) -> AudioInputDevice? {
        guard let uid = HAL.string(id, kAudioDevicePropertyDeviceUID),
              let name = HAL.string(id, kAudioObjectPropertyName) else { return nil }
        return AudioInputDevice(uid: uid, name: name, transport: transport(of: id))
    }

    private static func transport(of id: AudioDeviceID) -> AudioInputDevice.Transport {
        let raw: UInt32 = HAL.value(id, kAudioDevicePropertyTransportType) ?? 0
        switch raw {
        case kAudioDeviceTransportTypeBuiltIn:
            return .builtIn
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE:
            return .bluetooth
        case kAudioDeviceTransportTypeUSB, kAudioDeviceTransportTypeThunderbolt, kAudioDeviceTransportTypeFireWire,
             kAudioDeviceTransportTypePCI:
            return .wired
        case kAudioDeviceTransportTypeContinuityCaptureWired, kAudioDeviceTransportTypeContinuityCaptureWireless:
            return .continuity
        case kAudioDeviceTransportTypeVirtual, kAudioDeviceTransportTypeAggregate, kAudioDeviceTransportTypeAutoAggregate:
            return .virtual
        default:
            return .other
        }
    }
}

/// Lectures CoreAudio élémentaires.
enum HAL {
    static func address(_ selector: AudioObjectPropertySelector,
                        _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    /// Valeur simple (nombre, identifiant) ; nil si l'objet ne la connaît pas.
    static func value<Value: BitwiseCopyable>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
                                              _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> Value? {
        var address = Self.address(selector, scope)
        var size = UInt32(MemoryLayout<Value>.size)
        return withUnsafeTemporaryAllocation(of: Value.self, capacity: 1) { storage in
            guard let base = storage.baseAddress,
                  AudioObjectGetPropertyData(object, &address, 0, nil, &size, base) == noErr,
                  size == UInt32(MemoryLayout<Value>.size) else { return nil }
            return base.pointee
        }
    }

    static func string(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var address = Self.address(selector)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr, let value else { return nil }
        return value.takeRetainedValue() as String
    }

    static func objects(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
                        _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> [AudioObjectID] {
        var address = Self.address(selector, scope)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(object, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, &ids) == noErr else { return [] }
        return Array(ids.prefix(Int(size) / MemoryLayout<AudioObjectID>.size))
    }

    static func deviceIDs() -> [AudioDeviceID] {
        objects(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDevices)
    }

    static func isAlive(_ device: AudioDeviceID) -> Bool {
        let alive: UInt32? = value(device, kAudioDevicePropertyDeviceIsAlive)
        return alive.map { $0 != 0 } ?? false
    }

    static func sampleRate(_ device: AudioDeviceID) -> Double {
        value(device, kAudioDevicePropertyNominalSampleRate) ?? 0
    }

    static func inputChannels(_ device: AudioDeviceID) -> Int {
        var address = Self.address(kAudioDevicePropertyStreamConfiguration, kAudioObjectPropertyScopeInput)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(device, &address, 0, nil, &size) == noErr, size > 0 else { return 0 }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, raw) == noErr else { return 0 }
        let buffers = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        return buffers.reduce(0) { $0 + Int($1.mNumberChannels) }
    }

    /// Un appareil qui a aussi une sortie (casque USB) l'allumerait avec son micro : ses flux de sortie sont laissés
    /// de côté pour cette écoute.
    static func leaveOutputAlone(_ device: AudioDeviceID, for procedure: AudioDeviceIOProcID) {
        let streams = objects(device, kAudioDevicePropertyStreams, kAudioObjectPropertyScopeOutput).count
        guard streams > 0 else { return }
        let size = MemoryLayout<AudioHardwareIOProcStreamUsage>.size + (streams - 1) * MemoryLayout<UInt32>.size
        let raw = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: MemoryLayout<AudioHardwareIOProcStreamUsage>.alignment)
        defer { raw.deallocate() }
        memset(raw, 0, size)
        let usage = raw.assumingMemoryBound(to: AudioHardwareIOProcStreamUsage.self)
        usage.pointee.mIOProc = unsafeBitCast(procedure, to: UnsafeMutableRawPointer.self)
        usage.pointee.mNumberStreams = UInt32(streams)
        var address = Self.address(kAudioDevicePropertyIOProcStreamUsage, kAudioObjectPropertyScopeOutput)
        AudioObjectSetPropertyData(device, &address, 0, nil, UInt32(size), raw)
    }
}
