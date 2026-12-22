import AVFoundation
import Foundation
import WispadCore
import os

/// Micro du système avec le traitement de la voix de macOS (bruit et écho réduits, gain automatique), celui des appels
/// FaceTime. Il passe par AVAudioEngine, seule porte vers ce traitement ; le micro standard s'en passe (`HALMicrophone`).
///
/// Le moteur reste prêt d'une dictée à l'autre : l'activer prend environ 0,7 s, le relancer 0,2 s (mesuré le
/// 17 octobre 2026). Tout se passe sur `queue`, sauf la livraison du son.
final class VoiceProcessingMicrophone: MicrophoneSource, @unchecked Sendable {
    let queue = DispatchQueue(label: "com.yatofix.wispad.micro.isolation", qos: .userInitiated)
    private var engine: AVAudioEngine?
    private var observer: NSObjectProtocol?
    private let sink = OSAllocatedUnfairLock<MicrophoneSink?>(initialState: nil)

    /// Au repos, active le traitement sans ouvrir le micro (le voyant ne s'allume pas).
    func prepare() throws {
        guard engine == nil else { return }
        engine = try makeEngine()
    }

    func open(_ sink: MicrophoneSink) throws {
        let reused = engine != nil
        do {
            try listen(sink)
        } catch {
            drop()
            // Moteur préparé devenu inutilisable (sortie changée entre-temps…) : un moteur neuf, une fois.
            guard reused else { throw error }
            do {
                try listen(sink)
            } catch {
                drop()
                throw error
            }
        }
    }

    /// Rien n'attend ici : chaque paquet part dès que macOS le livre.
    func drain() {}

    func close() {
        sink.withLock { $0 = nil }
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
    }

    private func listen(_ sink: MicrophoneSink) throws {
        let engine = try self.engine ?? makeEngine()
        self.engine = engine
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw AudioCaptureError.noInput }
        self.sink.withLock { $0 = sink }
        input.removeTap(onBus: 0)
        let rate = format.sampleRate
        let target = self.sink
        input.installTap(onBus: 0, bufferSize: 1_024, format: format) { buffer, _ in
            guard let samples = buffer.floatChannelData, buffer.frameLength > 0, let sink = target.withLock({ $0 }) else { return }
            let frames = Int(buffer.frameLength)
            if buffer.stride == 1 {
                // Le traitement rend la même voix sur plusieurs voies (9 sur un MacBook Pro) : la première suffit.
                sink.samples(UnsafeBufferPointer(start: samples[0], count: frames), 1, rate)
            } else {
                sink.samples(UnsafeBufferPointer(start: samples[0], count: frames * buffer.stride), buffer.stride, rate)
            }
        }
        engine.prepare()
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            throw AudioCaptureError.engine(error.localizedDescription)
        }
    }

    /// Les autres sons du Mac ne baissent pas pendant la dictée (« Couper le son du Mac » s'en charge s'il est réglé). La
    /// sortie du moteur reste débranchée : branchée, elle empêche le démarrage (erreur -10875, mesurée le 17 octobre 2026).
    /// L'activation change une fois la configuration de l'entrée, environ 0,3 s après : ce changement est attendu (1 s
    /// au plus) avant d'écouter, sinon il passerait pour une panne en pleine dictée.
    private func makeEngine() throws -> AVAudioEngine {
        let engine = AVAudioEngine()
        let settled = DispatchSemaphore(value: 0)
        let settling = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil
        ) { _ in settled.signal() }
        defer { NotificationCenter.default.removeObserver(settling) }
        let input = engine.inputNode
        try input.setVoiceProcessingEnabled(true)
        input.voiceProcessingOtherAudioDuckingConfiguration = AVAudioVoiceProcessingOtherAudioDuckingConfiguration(
            enableAdvancedDucking: false, duckingLevel: .min
        )
        engine.prepare()
        _ = settled.wait(timeout: .now() + 1)
        observer = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil
        ) { [weak self, weak engine] _ in
            guard let self, let changed = engine.map(ObjectIdentifier.init) else { return }
            self.queue.async {
                // Un changement signalé sans arrêt ne coûte rien : l'écoute continue telle quelle.
                guard let engine = self.engine, ObjectIdentifier(engine) == changed, !engine.isRunning,
                      let sink = self.sink.withLock({ $0 }) else { return }
                self.drop()
                sink.lost()
            }
        }
        return engine
    }

    private func drop() {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        close()
        engine = nil
    }
}
