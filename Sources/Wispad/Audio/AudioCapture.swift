import AVFoundation
import Foundation
import WispadCore
import os

/// Micro des dictées : une écoute à la fois, écrite dans un fichier WAV 16 kHz mono et remise paquet par paquet.
///
/// Chaque écoute a son micro (`MicrophoneLine`) et son traitement (`CapturePipeline`) ; rien ne passe de l'une à l'autre.
/// Une écoute restée bloquée dans CoreAudio n'empêche donc jamais la suivante.
final class AudioCapture: @unchecked Sendable {
    static let shared = AudioCapture()

    private struct Recording: Sendable {
        var line: MicrophoneLine
        var pipeline: CapturePipeline
    }

    private struct Choice: Sendable {
        var inputDeviceUID: String?
        var voiceIsolation = false
        /// Le traitement de la voix a refusé de démarrer : micro standard jusqu'à ce que le réglage change.
        var isolationRefused = false
        /// Moteur du traitement de la voix, gardé prêt entre deux dictées.
        var isolated: VoiceProcessingMicrophone?
        var onPCM: (@Sendable (Data) -> Void)?
        var onPCMWithRMS: (@Sendable (Data, Double) -> Void)?
        var onInterruption: (@Sendable () -> Void)?
    }

    private static let log = Logger.wispad("audio")
    private let choice = OSAllocatedUnfairLock(initialState: Choice())
    private let current = OSAllocatedUnfairLock<Recording?>(initialState: nil)
    /// Dernière écoute terminée : son micro peut être encore en train de se fermer.
    private let ended = OSAllocatedUnfairLock<MicrophoneLine?>(initialState: nil)
    /// Micros à essayer, à la place de ceux du Mac : tests seulement.
    private let candidates: (@Sendable (Set<String>) -> [MicrophoneLine.Candidate])?
    private let limits: MicrophoneLine.Limits

    init(limits: MicrophoneLine.Limits = .init(), candidates: (@Sendable (Set<String>) -> [MicrophoneLine.Candidate])? = nil) {
        self.limits = limits
        self.candidates = candidates
    }

    // MARK: - Réglages de la prochaine écoute

    /// Micro voulu (identifiant CoreAudio) ; nil : celui du système.
    var inputDeviceUID: String? {
        get { choice.withLock { $0.inputDeviceUID } }
        set { choice.withLock { $0.inputDeviceUID = newValue } }
    }

    /// Réduire le bruit et l'écho. Changer ce choix redonne sa chance à un traitement refusé.
    var voiceIsolation: Bool {
        get { choice.withLock { $0.voiceIsolation } }
        set {
            choice.withLock { current in
                guard current.voiceIsolation != newValue else { return }
                current.voiceIsolation = newValue
                current.isolationRefused = false
                if !newValue { current.isolated = nil }
            }
        }
    }

    /// Le traitement de la voix n'a pas démarré avec ce micro : les dictées passent par le micro standard.
    var voiceIsolationRefused: Bool { choice.withLock { $0.isolationRefused } }

    /// Lus au début de l'écoute : une écoute garde ses sorties jusqu'à sa fin.
    var onPCM: (@Sendable (Data) -> Void)? {
        get { choice.withLock { $0.onPCM } }
        set { choice.withLock { $0.onPCM = newValue } }
    }
    /// Même paquet, avec son niveau déjà calculé.
    var onPCMWithRMS: (@Sendable (Data, Double) -> Void)? {
        get { choice.withLock { $0.onPCMWithRMS } }
        set { choice.withLock { $0.onPCMWithRMS = newValue } }
    }
    /// Plus aucun micro ne répond pendant l'écoute. Ne doit rien y attendre, seulement prévenir la dictée.
    var onInterruption: (@Sendable () -> Void)? {
        get { choice.withLock { $0.onInterruption } }
        set { choice.withLock { $0.onInterruption = newValue } }
    }

    // MARK: - Écoute

    var isRunning: Bool { current.withLock { $0 != nil } }
    var bands: [Float] { recording?.pipeline.bands ?? [] }
    var digitalSilence: TimeInterval { recording?.pipeline.digitalSilence ?? 0 }
    var needsVoiceTail: Bool { recording?.pipeline.needsVoiceTail ?? false }

    func finishVoiceTail() async {
        await recording?.pipeline.finishVoiceTail()
    }

    /// Rend la main quand un micro tourne. Le fichier est effacé si aucun ne s'ouvre.
    func start(directory: URL) async throws -> URL {
        let settings = choice.withLock { $0 }
        let pipeline = try CapturePipeline(
            url: directory.appendingPathComponent("\(UUID().uuidString).wav"),
            outputs: .init(pcm: settings.onPCM, pcmWithRMS: settings.onPCMWithRMS)
        )
        let line = MicrophoneLine(
            limits: limits,
            candidates: { [weak self] silent in self?.microphones(excluding: silent) ?? [] },
            consume: { samples, channels, rate in pipeline.accept(samples, channels: channels, sampleRate: rate) },
            interrupted: settings.onInterruption ?? {}
        )
        let previous = current.withLock { recording -> Recording? in
            defer { recording = Recording(line: line, pipeline: pipeline) }
            return recording
        }
        // Une seule écoute à la fois : la dictée ferme la sienne avant d'en ouvrir une autre.
        if let previous { discard(previous) }
        do {
            try await line.open()
        } catch {
            _ = take(line)
            discard(Recording(line: line, pipeline: pipeline))
            throw error
        }
        return pipeline.url
    }

    /// La dictée n'attend plus : l'ouverture en cours se refermera seule, et son fichier disparaît.
    func abandonStart() {
        guard let recording = current.withLock({ held -> Recording? in
            defer { held = nil }
            return held
        }) else { return }
        discard(recording)
    }

    /// Aucun son n'est arrivé : un autre essai, dans le même fichier. Sans effet sur une écoute qui reçoit déjà du son.
    func restart() async throws {
        guard let recording else { throw CancellationError() }
        guard !recording.line.heard else { return }
        do {
            try await recording.line.open()
        } catch {
            if take(recording.line) != nil {
                recording.line.close()
                _ = recording.pipeline.close()
            }
            throw error
        }
    }

    /// Fin de l'écoute : ce qui est capté est écrit, le fichier se ferme et la main revient tout de suite. Le micro se
    /// ferme ensuite, sur sa file.
    func stop() -> (url: URL?, duration: Double) { stop(drained: { _ in }) }

    func stop(drained: (_ seconds: Double) -> Void) -> (url: URL?, duration: Double) {
        guard let recording = current.withLock({ held -> Recording? in
            defer { held = nil }
            return held
        }) else { return (nil, 0) }
        ended.withLock { $0 = recording.line }
        recording.line.close()
        return recording.pipeline.close(drained: drained)
    }

    /// Une fois le micro rendu à macOS par `stop()` : la seconde écoute ne clôt sa dernière phrase qu'ensuite, car la
    /// reconnaissance vocale d'Apple reconfigure le micro intégré (plantage du 2 novembre 2026). Une seconde au plus.
    func afterStop(_ work: @escaping @Sendable () -> Void) {
        guard let line = ended.withLock({ $0 }) else {
            work()
            return
        }
        line.afterClose(work)
    }

    /// Au repos, prépare le traitement de la voix sans ouvrir le micro : son activation, environ 0,7 s, ne retarde plus
    /// le début de la dictée suivante. Rien sans le réglage, sans l'accès au micro déjà accordé, ni pendant une écoute.
    func prepareVoiceIsolation() {
        guard voiceIsolation, !isRunning, AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else { return }
        guard let microphone = isolatedMicrophone() else { return }
        microphone.queue.async { [self] in
            guard !isRunning, isolationApplies(to: AudioInputDevices.preferred(chosen: inputDeviceUID).first) else { return }
            do {
                try microphone.prepare()
            } catch {
                refuseIsolation()
            }
        }
    }

    private var recording: Recording? { current.withLock { $0 } }

    /// Retire cette écoute si elle est toujours celle en cours.
    private func take(_ line: MicrophoneLine) -> Recording? {
        current.withLock { held -> Recording? in
            guard let recording = held, recording.line === line else { return nil }
            held = nil
            return recording
        }
    }

    private func discard(_ recording: Recording) {
        recording.line.close()
        try? FileManager.default.removeItem(at: recording.pipeline.close().url)
    }

    // MARK: - Micros

    /// Peut bloquer : appelé sur la file jetable de l'écoute.
    private func microphones(excluding silent: Set<String>) -> [MicrophoneLine.Candidate] {
        if let candidates { return candidates(silent) }
        let devices = AudioInputDevices.preferred(chosen: inputDeviceUID, excluding: silent)
        var list = devices.prefix(3).map { device in
            MicrophoneLine.Candidate(
                source: HALMicrophone(uid: device.uid),
                queue: DispatchQueue(label: "com.yatofix.wispad.micro", qos: .userInitiated),
                uid: device.uid, kind: "\(device.transport)",
                // Un casque Bluetooth change de profil avant d'écouter : une à deux secondes.
                limit: device.transport == .bluetooth ? 2.6 : 1.4
            )
        }
        if isolationApplies(to: devices.first), let microphone = isolatedMicrophone() {
            list.insert(MicrophoneLine.Candidate(
                source: microphone, queue: microphone.queue, uid: nil, kind: "traitement de la voix", limit: 2.2,
                refused: { [weak self] in self?.refuseIsolation() }
            ), at: 0)
        }
        return list
    }

    /// Le traitement de la voix vaut pour le micro du système seulement : il règle aussi la sortie du Mac, et y choisir un
    /// micro n'est pas sûr.
    private func isolationApplies(to device: AudioInputDevice?) -> Bool {
        let settings = choice.withLock { $0 }
        guard settings.voiceIsolation, !settings.isolationRefused, let device else { return false }
        return device.uid == AudioInputDevices.systemDefault()?.uid
    }

    private func isolatedMicrophone() -> VoiceProcessingMicrophone? {
        choice.withLock { current in
            guard current.voiceIsolation, !current.isolationRefused else { return nil }
            if current.isolated == nil { current.isolated = VoiceProcessingMicrophone() }
            return current.isolated
        }
    }

    private func refuseIsolation() {
        Self.log.error("traitement de la voix refusé : micro standard")
        choice.withLock {
            $0.isolationRefused = true
            $0.isolated = nil
        }
    }
}
