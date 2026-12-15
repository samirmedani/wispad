import AVFoundation
import CoreMedia
import Foundation
import Speech
import WispadCore
import os

/// Seconde écoute du même audio par le moteur de dictée d'Apple, entièrement sur le Mac, pendant qu'on parle.
/// Elle ne remplace jamais la transcription : seuls ses passages divergents vont à la correction (`LocalHearing`).
/// Rien n'est demandé à l'utilisateur ni téléchargé : sans macOS 26 ou sans le modèle de la langue déjà installé,
/// Wispad dicte exactement comme avant.
protocol LocalHearingSession: AnyObject, Sendable {
    /// Paquet du micro, PCM 16 bits mono à 16 kHz, appelé sur le fil du micro.
    func feed(_ pcm: Data)
    /// Même paquet avec le niveau RMS déjà calculé par le micro pour éviter un second passage.
    func feed(_ pcm: Data, rms: Double?)
    /// Texte définitif entendu jusqu'ici (les phrases déjà closes), sans attendre.
    var text: String { get }
    /// Fin du son : la dernière phrase se clôt (une centaine de millisecondes, mesuré le 31 octobre 2026).
    func finish()
    /// Tout le texte une fois la dernière phrase close, ou ce qui est prêt au bout de `limit` secondes.
    func finalText(within limit: Double) async -> String
    func stop()
}

extension LocalHearingSession {
    func feed(_ pcm: Data, rms: Double?) {
        feed(pcm)
    }
}

enum LocalHearingEngine {
    private static let log = Logger.wispad("seconde-ecoute")
    /// Langues dont le modèle est déjà sur ce Mac, avec la locale exacte installée (`fr-FR`, `fr-CA`, `en-US`, `en-GB`…).
    private static let installed = OSAllocatedUnfairLock<[DictationLanguage: String]>(initialState: [:])

    /// Au lancement, sans rien installer ni demander : quelles langues la seconde écoute peut suivre.
    static func prepare() {
        guard #available(macOS 26.0, *) else { return }
        Task.detached(priority: .utility) {
            let locales = await SpeechTranscriber.installedLocales.map { $0.identifier(.bcp47) }
            var languages: [DictationLanguage: String] = [:]
            if let fr = locales.first(where: { $0.lowercased() == "fr-fr" }) ?? locales.first(where: { $0.lowercased().hasPrefix("fr") }) {
                languages[.french] = fr
            }
            if let en = locales.first(where: { $0.lowercased() == "en-us" }) ?? locales.first(where: { $0.lowercased().hasPrefix("en") }) {
                languages[.english] = en
            }
            let found = languages
            installed.withLock { $0 = found }
            log.notice("seconde écoute : \(found.count, privacy: .public) langue(s) disponible(s)")
        }
    }

    static func make(language: DictationLanguage) -> (any LocalHearingSession)? {
        guard #available(macOS 26.0, *) else { return nil }
        let localeID: String? = installed.withLock { map in
            if language != .auto { return map[language] }
            // Langue automatique : suivre la langue préférée du système si son modèle est installé, sinon français puis anglais.
            for preferred in Locale.preferredLanguages {
                let lower = preferred.lowercased()
                if lower.hasPrefix("fr"), let fr = map[.french] { return fr }
                if lower.hasPrefix("en"), let en = map[.english] { return en }
            }
            return map[.french] ?? map[.english]
        }
        guard let localeID else { return nil }
        return AppleLocalHearing(locale: Locale(identifier: localeID))
    }
}

@available(macOS 26.0, *)
private final class AppleLocalHearing: LocalHearingSession, @unchecked Sendable {
    private struct State {
        var finished = ""
        var closed = false
        var waiters: [UUID: CheckedContinuation<Void, Never>] = [:]
    }
    /// Pauses suivies sur le fil du micro : chaque pause clôt les phrases déjà dites.
    private struct Pauses {
        var fed = 0.0
        var quiet = 0.0
        var spoke = false
        var closedThrough = 0.0
    }
    private struct FormatState {
        var converter: AVAudioConverter?
        var target: AVAudioFormat?
        /// Paquets arrivés avant la fin de `bestAvailableAudioFormat` : mis en attente (2 s max) au lieu d'être perdus.
        var buffered: [(Data, Double?)] = []
        var closed = false
        var analyzerStarted = false
        var finishRequested = false
    }
    private let pauses = OSAllocatedUnfairLock(initialState: Pauses())
    /// File série dédiée à la conversion audio et à l'envoi vers `AsyncStream` (évite tout accès concurrent à `AVAudioConverter`).
    private let deliverQueue = DispatchQueue(label: "com.yatofix.wispad.local-hearing.deliver", qos: .userInitiated)
    /// Tampons réutilisés exclusivement sur `deliverQueue` pour éviter 1 à 2 allocations `AVAudioPCMBuffer` par paquet.
    private var scratchSourceBuffer: AVAudioPCMBuffer?
    private var scratchTargetBuffer: AVAudioPCMBuffer?
    /// Sous ce niveau (environ -40 dBFS), le paquet est un silence ; mesuré : voix vers -25 dB, pauses sous -50 dB.
    private static let quietLevel = 0.01
    /// Une pause de ce temps après de la voix clôt les phrases ; jamais deux clôtures à moins de 1,5 s.
    private static let pauseSeconds = 0.3
    private static let closeSpacing = 1.5
    private static let maxBufferedBytes = 64_000
    private let state = OSAllocatedUnfairLock(initialState: State())
    private let input: AsyncStream<AnalyzerInput>.Continuation
    private let source = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: true)!
    private let formatState = OSAllocatedUnfairLock(initialState: FormatState())
    private var work: Task<Void, Never>?
    private var analyzer: SpeechAnalyzer?

    private static func close(_ state: OSAllocatedUnfairLock<State>) {
        let waiting = state.withLock { current -> [CheckedContinuation<Void, Never>] in
            current.closed = true
            defer { current.waiters.removeAll() }
            return Array(current.waiters.values)
        }
        waiting.forEach { $0.resume() }
    }

    init(locale: Locale) {
        let (stream, continuation) = AsyncStream<AnalyzerInput>.makeStream()
        input = continuation
        // Résultats définitifs seulement : le préréglage progressif, plus réactif, se trompait sur des phrases que
        // celui-ci entend juste (même audio, mesuré le 31 octobre 2026).
        let transcriber = SpeechTranscriber(locale: locale, preset: .transcription)
        let options = SpeechAnalyzer.Options(priority: .userInitiated, modelRetention: .processLifetime)
        let analyzer = SpeechAnalyzer(modules: [transcriber], options: options)
        let state = state
        let analyzerBox = analyzer
        self.analyzer = analyzerBox
        work = Task.detached(priority: .userInitiated) { [weak self] in
            let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber])
            self?.useFormat(format)
            let results = Task {
                do {
                    for try await result in transcriber.results where result.isFinal {
                        let words = String(result.text.characters).trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !words.isEmpty else { continue }
                        state.withLock { $0.finished += ($0.finished.isEmpty ? "" : " ") + words }
                    }
                } catch {}
                Self.close(state)
            }
            do {
                try await analyzer.start(inputSequence: stream)
            } catch {
                results.cancel()
                Self.close(state)
                return
            }
            let shouldFinalizeNow = self?.formatState.withLock { current -> Bool in
                current.analyzerStarted = true
                return current.finishRequested
            } ?? false
            if shouldFinalizeNow {
                try? await analyzer.finalizeAndFinishThroughEndOfInput()
            }
            await withTaskCancellationHandler {
                _ = await results.value
            } onCancel: {
                Task { await analyzer.cancelAndFinishNow() }
            }
        }
    }

    private func useFormat(_ format: AVAudioFormat?) {
        let target = format ?? source
        let converter = target == source ? nil : AVAudioConverter(from: source, to: target)
        let (pending, shouldFinish): ([(Data, Double?)], Bool) = formatState.withLock { current in
            current.converter = converter
            current.target = target
            let queued = current.buffered
            current.buffered.removeAll()
            return (queued, current.closed)
        }
        deliverQueue.async { [weak self] in
            guard let self else { return }
            for (chunk, rms) in pending {
                self.deliverOnQueue(chunk, rms: rms, converter: converter, target: target)
            }
            if shouldFinish { self.input.finish() }
        }
    }

    func feed(_ pcm: Data) {
        feed(pcm, rms: nil)
    }

    func feed(_ pcm: Data, rms: Double?) {
        let ready: (AVAudioConverter?, AVAudioFormat)? = formatState.withLock { current in
            guard !current.closed else { return nil }
            if let target = current.target { return (current.converter, target) }
            let queuedBytes = current.buffered.reduce(0) { $0 + $1.0.count }
            if queuedBytes + pcm.count <= Self.maxBufferedBytes {
                current.buffered.append((pcm, rms))
            }
            return nil
        }
        guard let (converter, target) = ready else { return }
        deliverQueue.async { [weak self] in
            self?.deliverOnQueue(pcm, rms: rms, converter: converter, target: target)
        }
    }

    private func deliverOnQueue(_ pcm: Data, rms: Double?, converter: AVAudioConverter?, target: AVAudioFormat) {
        let frames = AVAudioFrameCount(pcm.count / 2)
        guard frames > 0 else { return }
        let buffer: AVAudioPCMBuffer
        if let existing = scratchSourceBuffer, existing.frameCapacity >= frames {
            buffer = existing
        } else {
            guard let allocated = AVAudioPCMBuffer(pcmFormat: source, frameCapacity: max(frames, 2_048)) else { return }
            scratchSourceBuffer = allocated
            buffer = allocated
        }
        buffer.frameLength = frames
        pcm.withUnsafeBytes { raw in
            if let base = raw.baseAddress, let channel = buffer.int16ChannelData {
                channel[0].update(from: base.assumingMemoryBound(to: Int16.self), count: Int(frames))
            }
        }
        if let converter {
            let capacity = AVAudioFrameCount(Double(frames) * target.sampleRate / source.sampleRate + 32)
            let output: AVAudioPCMBuffer
            if let existing = scratchTargetBuffer, existing.format == target, existing.frameCapacity >= capacity {
                output = existing
            } else {
                guard let allocated = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: max(capacity, 2_048)) else { return }
                scratchTargetBuffer = allocated
                output = allocated
            }
            output.frameLength = 0
            var consumed = false
            var error: NSError?
            converter.convert(to: output, error: &error) { _, status in
                if consumed { status.pointee = .noDataNow; return nil }
                consumed = true
                status.pointee = .haveData
                return buffer
            }
            guard error == nil, output.frameLength > 0 else { return }
            // `AnalyzerInput(buffer:)` recopie les échantillons synchroniquement à la construction.
            input.yield(AnalyzerInput(buffer: output))
        } else {
            input.yield(AnalyzerInput(buffer: buffer))
        }
        notePause(pcm, rms: rms)
    }

    /// Le réglage précis d'Apple garde tout pour la fin (0,44 s pour 22 s de voix) : clore à chaque pause ne laisse
    /// que la dernière phrase au relâchement (0,14 s), sans perdre en précision (mesuré le 31 octobre 2026).
    private func notePause(_ pcm: Data, rms: Double?) {
        let seconds = Double(pcm.count / 2) / 16_000
        let level = rms ?? VoiceTail.rms(pcm16: pcm)
        let through: Double? = pauses.withLock { current in
            current.fed += seconds
            if level < Self.quietLevel { current.quiet += seconds } else { current.quiet = 0; current.spoke = true }
            guard current.spoke, current.quiet >= Self.pauseSeconds,
                  current.fed - current.closedThrough >= Self.closeSpacing else { return nil }
            current.spoke = false
            current.closedThrough = current.fed
            return current.fed - 0.15
        }
        guard let through, let analyzer else { return }
        Task.detached(priority: .utility) {
            try? await analyzer.finalize(through: CMTime(seconds: through, preferredTimescale: 16_000))
        }
    }

    var text: String {
        state.withLock { $0.finished.trimmingCharacters(in: .whitespacesAndNewlines) }
    }

    func finish() {
        let (readyNow, startedNow) = formatState.withLock { current -> (Bool, Bool) in
            current.closed = true
            current.finishRequested = true
            return (current.target != nil, current.analyzerStarted)
        }
        if readyNow {
            deliverQueue.async { [weak self] in
                self?.input.finish()
            }
        }
        guard let analyzer else { Self.close(state); return }
        let workTask = work
        let state = state
        Task.detached(priority: .userInitiated) {
            if startedNow {
                try? await analyzer.finalizeAndFinishThroughEndOfInput()
            }
            // Laisser la boucle `transcriber.results` finir de consommer la dernière phrase avant de réveiller `finalText`.
            await workTask?.value
            Self.close(state)
        }
    }

    func finalText(within limit: Double) async -> String {
        let id = UUID()
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let closed = state.withLock { current -> Bool in
                if current.closed { return true }
                current.waiters[id] = continuation
                return false
            }
            if closed { continuation.resume(); return }
            let state = state
            Task {
                try? await Task.sleep(nanoseconds: UInt64(max(0, limit) * 1_000_000_000))
                state.withLock { $0.waiters.removeValue(forKey: id) }?.resume()
            }
        }
        return text
    }

    func stop() {
        formatState.withLock { current in
            current.closed = true
            current.buffered.removeAll()
        }
        deliverQueue.async { [weak self] in
            self?.input.finish()
        }
        work?.cancel()
        Self.close(state)
    }
}
