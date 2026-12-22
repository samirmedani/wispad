import AVFoundation
import Foundation
import LocalVoice
import os
import Testing
@testable import WispadApp
@testable import WispadCore

/// Banc de la voix sur ce Mac (`scripts/voice-bench.py`) : de vrais enregistrements traversent toute l'app, du micro au
/// collage, à la vitesse de la parole. Rien ne s'entend, rien ne s'affiche, rien n'est envoyé.
@MainActor
@Suite(.serialized, .enabled(if: VoiceBench.plan != nil, "Lancé par scripts/voice-bench.py"))
struct VoiceBenchTests {
    @Test func bench() async throws {
        let plan = try VoiceBench.read()
        let model = try #require(VoiceModel.named(plan.model))
        let engine = VoiceEngine(directory: URL(fileURLWithPath: plan.models))
        engine.follow(enabled: true, choice: model)
        // Le modèle vient par le vrai téléchargement s'il n'est pas déjà là.
        while engine.active != model {
            if case .stopped(_, let error) = engine.activity { throw error }
            try await Task.sleep(for: .milliseconds(200))
        }
        // Prêt comme après un premier lancement : la carte graphique ne compte pas dans les attentes.
        await withCheckedContinuation { ready in engine.host.prepare { _ in ready.resume() } }
        let results = try VoiceBench.Results(plan.results)
        if plan.live {
            try await dictate(plan, engine: engine, results: results)
        } else {
            for clip in plan.clips {
                let pcm = try VoiceBench.sound(clip, plan), began = ContinuousClock.now
                let text = try await engine.transcribe(pcm: VoiceBench.bytes(pcm), language: plan.language, likely: plan.language)
                try results.append(clip, heard: text, written: text, wait: ContinuousClock.now - began)
            }
        }
    }

    private func dictate(_ plan: VoiceBench.Plan, engine: VoiceEngine, results: VoiceBench.Results) async throws {
        let playing = OSAllocatedUnfairLock<ClipMicrophone?>(initialState: nil)
        var pasted: ContinuousClock.Instant?
        let app = try EndFixture(settings: {
            $0.voiceSource = .mac
            $0.voiceModelChoice = plan.model
            $0.language = DictationLanguage(rawValue: plan.language) ?? .auto
            $0.structureDictation = true
        }, dependencies: {
            $0.makeVoice = { _ in engine }
            $0.loadKey = { _ in nil }
            $0.makeCapture = { AudioCapture(candidates: { _ in playing.withLock { $0 }.map { [$0.candidate] } ?? [] }) }
            $0.transcribe = { _, _ in throw URLError(.notConnectedToInternet) }
            $0.insert = { _, _, _, _ in
                pasted = .now
                return .inserted
            }
        })
        defer { app.dispose() }
        app.model.followVoice()
        for clip in plan.clips {
            let microphone = ClipMicrophone(try VoiceBench.sound(clip, plan))
            playing.withLock { $0 = microphone }
            pasted = nil
            await app.coordinator.begin(.toggle)
            await microphone.finished()
            let released = ContinuousClock.now
            await app.coordinator.end()
            let record = app.model.history.first
            let wait = try #require(pasted, "\(clip.id) : rien n'a été collé") - released
            try results.append(clip, heard: record?.rawText ?? "", written: record?.finalText ?? "", wait: wait)
        }
    }
}

enum VoiceBench {
    struct Clip: Decodable {
        let id: String
        let audio: String
    }

    struct Plan: Decodable {
        let model: String
        let models: String
        let language: String
        /// Une vraie dictée ; sinon, l'enregistrement d'un bloc, comme « Retranscrire ».
        let live: Bool
        /// Bruit ajouté, en décibels sous la voix ; nil : l'enregistrement tel quel.
        let noise: Double?
        /// Voix plus basse, en décibels.
        let softer: Double?
        let results: String
        let clips: [Clip]
    }

    static var plan: String? { ProcessInfo.processInfo.environment["WISPAD_VOICE_BENCH"] }

    static func read() throws -> Plan {
        try JSONDecoder().decode(Plan.self, from: Data(contentsOf: URL(fileURLWithPath: plan ?? "")))
    }

    /// Écrits au fil du banc : une panne garde ce qui est déjà mesuré.
    final class Results {
        private let file: FileHandle

        init(_ path: String) throws {
            FileManager.default.createFile(atPath: path, contents: nil)
            file = try FileHandle(forWritingTo: URL(fileURLWithPath: path))
        }

        func append(_ clip: Clip, heard: String, written: String, wait: Duration) throws {
            let milliseconds = Int((wait / .milliseconds(1)).rounded())
            let line = try JSONSerialization.data(withJSONObject: ["id": clip.id, "heard": heard, "written": written, "wait": milliseconds] as [String: Any],
                                                  options: [.sortedKeys, .withoutEscapingSlashes])
            try file.write(contentsOf: line + Data("\n".utf8))
        }
    }

    /// 16 kHz mono, avec 120 ms de silence après le dernier mot : le temps de relâcher la touche.
    static func sound(_ clip: Clip, _ plan: Plan) throws -> [Float] {
        let file = try AVAudioFile(forReading: URL(fileURLWithPath: clip.audio), commonFormat: .pcmFormatFloat32, interleaved: false)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)))
        try file.read(into: buffer)
        let distance = Float(pow(10, -(plan.softer ?? 0) / 20))
        let read = UnsafeBufferPointer(start: buffer.floatChannelData?[0], count: Int(buffer.frameLength)).map { $0 * distance }
        var samples = read + [Float](repeating: 0, count: 1_920)
        guard let noise = plan.noise else { return samples }
        // Bruit rose, le même d'un essai à l'autre.
        var state = clip.id.utf8.reduce(UInt64(5_381)) { $0 &* 33 &+ UInt64($1) }, low = (0.0, 0.0, 0.0)
        let hiss = samples.indices.map { _ -> Double in
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            let white = Double(state >> 40) / Double(1 << 23) - 1
            low = (0.99765 * low.0 + white * 0.0990460, 0.963 * low.1 + white * 0.2965164, 0.57 * low.2 + white * 1.0526913)
            return low.0 + low.1 + low.2 + white * 0.1848
        }
        let voice = level(read.map(Double.init)), gain = voice / pow(10, noise / 20) / level(hiss)
        for index in samples.indices { samples[index] = max(-1, min(1, samples[index] + Float(hiss[index] * gain))) }
        return samples
    }

    static func bytes(_ samples: [Float]) -> Data {
        samples.map { Int16(($0 * 32_767).rounded()) }.withUnsafeBytes { Data($0) }
    }

    private static func level(_ values: [Double]) -> Double {
        (values.reduce(0) { $0 + $1 * $1 } / Double(max(1, values.count))).squareRoot()
    }
}

/// Micro qui rejoue un enregistrement à la vitesse de la parole, puis le souffle d'une pièce calme jusqu'à sa fermeture.
private final class ClipMicrophone: MicrophoneSource, @unchecked Sendable {
    private let samples: [Float]
    private let queue = DispatchQueue(label: "wispad.banc.micro", qos: .userInteractive)
    private let end = AsyncResult<Void>()
    // Sur `queue`.
    private var sink: MicrophoneSink?
    private var timer: (any DispatchSourceTimer)?
    private var began = ContinuousClock.now
    private var sent = 0

    init(_ samples: [Float]) { self.samples = samples }

    var candidate: MicrophoneLine.Candidate {
        MicrophoneLine.Candidate(source: self, queue: DispatchQueue(label: "wispad.banc.ligne"), uid: "banc", kind: "banc", limit: 5)
    }

    func finished() async { try? await end.value() }

    func open(_ sink: MicrophoneSink) throws {
        queue.sync {
            self.sink = sink
            began = .now
            let timer = DispatchSource.makeTimerSource(flags: .strict, queue: queue)
            timer.schedule(deadline: .now() + .milliseconds(20), repeating: .milliseconds(20), leeway: .milliseconds(1))
            timer.setEventHandler { [weak self] in self?.deliver() }
            timer.activate()
            self.timer = timer
        }
    }

    func drain() { queue.sync { deliver() } }

    func close() {
        queue.sync {
            timer?.cancel()
            (timer, sink) = (nil, nil)
        }
    }

    private func deliver() {
        let due = Int((ContinuousClock.now - began) / .seconds(1) * 16_000)
        while sent + 320 <= due {
            let packet = (sent..<sent + 320).map { $0 < samples.count ? samples[$0] : Float.random(in: -0.0005...0.0005) }
            packet.withUnsafeBufferPointer { sink?.samples($0, 1, 16_000) }
            sent += 320
        }
        if sent >= samples.count { end.resolve(.success(())) }
    }
}
