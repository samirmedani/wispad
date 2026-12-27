import Foundation
import os
@testable import WispadApp
@testable import WispadCore

/// Micro simulé : le son arrive par paquets de 20 ms, sans attendre le temps réel.
final class EndAudio: AudioRecording, @unchecked Sendable {
    var onPCM: (@Sendable (Data) -> Void)?
    let bands = Array(repeating: Float(0), count: SpectrumAnalyzer.bandCount)
    private var url: URL?
    private(set) var seconds = 0.0
    /// Fermeture du fichier, après le dernier paquet.
    var closeFile: @Sendable () -> Void = {}
    /// Fin de mot encore en cours à l'arrêt, en secondes.
    var tail = 0.0
    var needsVoiceTail: Bool { tail > 0 }
    func finishVoiceTail() async { try? await Task.sleep(for: .seconds(tail)) }
    /// Écrit un vrai enregistrement au lieu d'un fichier factice.
    var writesSound = false
    private var file: WAVStream?

    func start(directory: URL) async throws -> URL {
        let url = directory.appendingPathComponent(UUID().uuidString + ".wav")
        if writesSound { file = try WAVStream(url: url, sampleRate: 16_000) } else { try Data(repeating: 0, count: 128).write(to: url) }
        self.url = url
        seconds = 0
        speak(0.5)
        return url
    }

    func stop() -> (url: URL?, duration: Double) { stop(drained: { _ in }) }

    func stop(drained: (_ seconds: Double) -> Void) -> (url: URL?, duration: Double) {
        drained(seconds)
        file?.close()
        file = nil
        closeFile()
        return (url, seconds)
    }

    /// Écoute trop brève pour être gardée.
    func forget() { seconds = 0.1 }
    func speak(_ seconds: Double) { push(level: 6_000, seconds) }
    func pause(_ seconds: Double = 0.4) { push(level: 0, seconds) }

    private func push(level: Int16, _ duration: Double) {
        // Un son, pas une tension fixe : celle-ci n'est pas de la voix.
        let packet = (0..<320).map { $0.isMultiple(of: 2) ? level : -level }.withUnsafeBytes { Data($0) }
        for _ in 0..<Int((duration / 0.02).rounded()) {
            seconds += 0.02
            file?.append(packet)
            onPCM?(packet)
        }
    }
}

/// Flux simulé : le test dit ce qui est entendu, et quand le texte final arrive.
final class EndStream: SpeechStreaming, @unchecked Sendable {
    var onPartial: (@Sendable (String) -> Void)?
    var onSettled: (@Sendable (String) -> Void)?
    var text = ""
    var endingFinalized = true
    var onFinish: @Sendable () -> Void = {}
    /// Texte final retenu tant qu'il n'est pas résolu ; l'annulation rend la main aussitôt.
    var hold: AsyncResult<Void>?
    let started = AsyncResult<Void>()

    func start() async throws { started.resolve(.success(())) }
    func send(_ data: Data) {}
    func finish() async throws -> StreamFinish {
        onFinish()
        try await withTaskCancellationHandler { try await hold?.value() } onCancel: { cancel() }
        return StreamFinish(text: text, endingFinalized: endingFinalized)
    }
    func cancel() { hold?.resolve(.failure(CancellationError())) }
}

/// Seconde écoute dont le test choisit le texte à chaque instant.
final class EndHearing: LocalHearingSession, @unchecked Sendable {
    private let heard = OSAllocatedUnfairLock(initialState: "")
    var text: String {
        get { heard.withLock { $0 } }
        set { heard.withLock { $0 = newValue } }
    }
    func feed(_ pcm: Data) {}
    func finish() {}
    func finalText(within limit: Double) async -> String { text }
    func stop() {}
}

/// Dictée complète, frontières simulées : ni micro, ni réseau, ni collage réels.
@MainActor
final class EndFixture {
    let directory: URL
    let audio = EndAudio()
    let stream = EndStream()
    var fileText = ""
    var fileCalls: [ProviderID] = []
    /// Textes demandés à la correction, dans l'ordre ; la réponse par défaut est le même texte en majuscules.
    var asked: [String] = []
    var correct: @MainActor (String, CorrectionRequest) async -> CleanupOutcome = { text, _ in EndFixture.corrected(text) }
    var inserted: [String] = []
    var model: AppModel!

    init(settings configure: (inout AppSettings) -> Void = { _ in },
         dependencies adjust: (inout AppDependencies) -> Void = { _ in }) throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("wispad-fin-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var dependencies = AppDependencies()
        dependencies.skipsModelWhenReady = false
        dependencies.copyText = { _ in }
        dependencies.loadKey = { "fixture-" + $0 }
        dependencies.saveKey = { _, _ in true }
        dependencies.refreshKeys = { true }
        dependencies.requestMicrophone = { true }
        dependencies.captureContext = {
            let context = DictationContext()
            context.pid = 4_242
            context.bundleID = "com.example.fictif.editeur"
            context.appName = "Éditeur fictif"
            return (context, Task { nil })
        }
        dependencies.readWindow = { _ in nil }
        dependencies.makeCapture = { [audio] in audio }
        dependencies.makeLocalHearing = { _ in nil }
        dependencies.makeSession = { [stream] _ in stream }
        dependencies.transcribe = { [weak self] _, speech in
            self?.fileCalls.append(speech.provider)
            return self?.fileText ?? ""
        }
        dependencies.clean = { [weak self] text, request, _, enabled in
            guard enabled, let self else { return CleanupOutcome(text: text) }
            self.asked.append(text)
            return await self.correct(text, request)
        }
        dependencies.playCue = { _, _ in }
        dependencies.muteOutput = { _, _ in }
        dependencies.restoreOutput = {}
        dependencies.watchCorrections = { _, _, _, _ in }
        dependencies.judgeTerms = { _, _, _ in TermJudgement(kept: []) }
        dependencies.insert = { [weak self] text, _, allowed, _ in
            guard allowed() else { return .cancelled }
            self?.inserted.append(text)
            return .inserted
        }
        adjust(&dependencies)
        var settings = AppSettings()
        // Les phrases de ces essais sont françaises, sur un Mac anglais aussi.
        settings.language = .french
        settings.learnCorrections = false
        settings.soundsEnabled = false
        settings.muteWhileDictating = false
        settings.structureDictation = false
        settings.verifyWithFile = false
        configure(&settings)
        model = try AppModel(supportDirectory: directory, settings: settings, dependencies: dependencies)
        model.overlay.displaysPanel = false
    }

    static func corrected(_ text: String) -> CleanupOutcome {
        CleanupOutcome(text: text.uppercased(), usage: UsageEvent(api: .deepSeekCleanup, model: CleanupModel.deepSeek, costUSD: 0.00001))
    }

    var coordinator: DictationCoordinator { model.coordinator }

    /// L'écoute a commencé et le flux est branché.
    func begin(_ mode: ListenMode = .toggle) async throws {
        await coordinator.begin(mode)
        try await stream.started.value()
        // Le branchement se note sur le fil principal, juste après.
        try await Task.sleep(for: .milliseconds(50))
    }

    /// Attend une condition ; la limite de temps du test l'interrompt si elle n'arrive jamais.
    func wait(until condition: () -> Bool) async throws {
        while !condition() { try await Task.sleep(for: .milliseconds(5)) }
    }

    func trace() throws -> DictationTrace? { try model.store.recentTraces(limit: 1).first }

    func dispose() {
        stream.hold?.resolve(.failure(CancellationError()))
        coordinator.cancel()
        try? FileManager.default.removeItem(at: directory)
    }
}
