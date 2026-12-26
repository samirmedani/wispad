import AppKit
import ApplicationServices
import Foundation
import os
import SQLite3
import SwiftUI
import Testing
@testable import WispadApp
@testable import WispadCore

private final class FakeAudio: GatedAudioRecording, @unchecked Sendable {
    @Guarded var onPCM: (@Sendable (Data) -> Void)?
    /// Posé par la dictée : le test l'appelle pour simuler un micro qui disparaît en pleine écoute.
    @Guarded var onInterruption: (@Sendable () -> Void)?
    @Guarded var bands = Array(repeating: Float(0), count: SpectrumAnalyzer.bandCount)
    @Guarded var duration = 2.0
    @Guarded var url: URL?
    @Guarded var starts = 0
    @Guarded var isRunning = false
    @Guarded var emitsPCMOnStart = true
    @Guarded var startGate: AsyncResult<Void>?
    @Guarded var onStarting: (@Sendable () -> Void)?
    @Guarded var startError: Error?
    /// Démarrages qui ont rendu la main (même abandonnés par la dictée).
    @Guarded var finishedStarts = 0
    @Guarded var restarts = 0
    @Guarded var restartEmitsPCM = true
    /// Redémarrage retenu jusqu'à sa résolution (moteur neuf qui ne rend pas la main).
    @Guarded var restartGate: AsyncResult<Void>?
    @Guarded var abandoned = 0
    @Guarded var needsVoiceTail = false
    @Guarded var tails = 0
    @Guarded var stops = 0
    let tailRelease = AsyncResult<Void>()
    func finishVoiceTail() async {
        tails += 1
        await withTaskCancellationHandler {
            try? await tailRelease.value()
        } onCancel: { tailRelease.resolve(.success(())) }
    }
    func start(directory: URL) async throws -> URL {
        starts += 1
        onStarting?()
        if let startGate { try await startGate.value() }
        defer { finishedStarts += 1 }
        if let startError { throw startError }
        isRunning = true
        let url = directory.appendingPathComponent(UUID().uuidString + ".wav")
        try Data(repeating: 0, count: 128).write(to: url)
        self.url = url
        if emitsPCMOnStart { onPCM?(Data(repeating: 0, count: 1024)) }
        return url
    }
    func stop() -> (url: URL?, duration: Double) {
        stops += 1
        isRunning = false
        return (url, duration)
    }
    func restart() async throws {
        restarts += 1
        if let restartGate { try await restartGate.value() }
        if restartEmitsPCM { onPCM?(Data(repeating: 0, count: 1024)) }
    }
    func abandonStart() {
        abandoned += 1
    }
}

/// Attend qu'une condition devienne vraie, sans bloquer le fil principal. Rend la main dès qu'elle l'est : les 15 s
/// ne servent qu'aux machines de CI chargées, où 2 s ne suffisaient pas toujours. Jamais pour prouver une absence.
@MainActor
private func waitFor(_ condition: () -> Bool, seconds: Double = 15) async -> Bool {
    let deadline = Date().addingTimeInterval(seconds)
    while !condition() {
        if Date() > deadline { return false }
        try? await Task.sleep(nanoseconds: 10_000_000)
    }
    return true
}

/// Mots retenus par un juge simulé : DeepSeek, comme l'appel compté par le juge du montage.
private func learnedTerms(_ terms: [String]) -> [LearnedTerm] {
    let judge = DictionaryJudge(kind: .correctionModel, provider: "DeepSeek", model: CleanupModel.deepSeek)
    return terms.map { LearnedTerm(term: $0, judge: judge) }
}

private final class OpenedAt: @unchecked Sendable {
    var date: Date?
}

private final class FakeStream: SpeechStreaming, @unchecked Sendable {
    var onPartial: (@Sendable (String) -> Void)?
    var text = ""
    let started = AsyncResult<Void>()
    func start() async throws { started.resolve(.success(())) }
    func send(_ data: Data) {}
    var endingFinalized = true
    var coveredSeconds: Double?
    func finish() async throws -> StreamFinish {
        StreamFinish(text: text, endingFinalized: endingFinalized, coveredSeconds: coveredSeconds)
    }
    /// Fermetures demandées : un flux ouvert ne doit jamais survivre à sa dictée.
    var cancels = 0
    func cancel() { cancels += 1 }
}

/// Rejoue de vrais événements xAI, sans socket : intermédiaire puis `done`, pas de segment final.
private final class UnfinalizedReplay: SpeechStreaming, @unchecked Sendable {
    var onPartial: (@Sendable (String) -> Void)?
    let session: LiveSpeechSession
    private let log = OutboundLog()
    private let closedDone = OSAllocatedUnfairLock(initialState: false)

    init() {
        session = LiveSpeechSession(request: SpeechRequest(
            provider: .xai, liveModel: "fixture", fileModel: "fixture", apiKey: "fixture",
            language: .french, keyterms: [], prompt: ""
        ))
        session.tailFinalWaitSeconds = 0.05
        session.onOutbound = { [weak self] message in
            guard let self else { return }
            self.log.add(message)
            guard self.kind(message) == "audio.done" else { return }
            let first = self.closedDone.withLock { flag -> Bool in
                if flag { return false }
                flag = true
                return true
            }
            guard first else { return }
            self.session.handle(.string(#"{"type":"transcript.done","text":"Tu vois un autre truc","duration":1.1}"#))
        }
    }

    func start() async throws {
        session.handle(.string(#"{"type":"transcript.created"}"#))
    }

    func send(_ data: Data) { session.send(data) }

    func finish() async throws -> StreamFinish {
        session.handle(.string(#"{"type":"transcript.partial","text":"Tu vois un autre truc","is_final":false,"speech_final":false}"#))
        return try await session.finish()
    }

    func cancel() { session.cancel() }

    func kinds() -> [String] { log.snapshot() }

    private func kind(_ message: URLSessionWebSocketTask.Message) -> String {
        guard case .string(let text) = message,
              let object = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
              let type = object["type"] as? String else { return "" }
        return type
    }
}

/// Segment final puis `done` : le flux est fiable, le fichier ne doit pas être rappelé.
private final class FinalizedReplay: SpeechStreaming, @unchecked Sendable {
    var onPartial: (@Sendable (String) -> Void)?
    let session = LiveSpeechSession(request: SpeechRequest(
        provider: .xai, liveModel: "fixture", fileModel: "fixture", apiKey: "fixture",
        language: .french, keyterms: [], prompt: ""
    ))

    func start() async throws {
        session.handle(.string(#"{"type":"transcript.created"}"#))
    }

    func send(_ data: Data) { session.send(data) }

    func finish() async throws -> StreamFinish {
        session.handle(.string(#"{"type":"transcript.partial","text":"Phrase finale du flux.","is_final":true,"speech_final":true,"start":0,"duration":1.8}"#))
        session.handle(.string(#"{"type":"transcript.done","text":"Phrase finale du flux.","duration":1.8}"#))
        return try await session.finish()
    }

    func cancel() { session.cancel() }
}

private final class OutboundLog: @unchecked Sendable {
    private let lock = NSLock()
    private var kinds: [String] = []

    func add(_ message: URLSessionWebSocketTask.Message) {
        let kind: String
        switch message {
        case .data(let data):
            kind = "audio:\(data.count)"
        case .string(let text):
            let object = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any]
            kind = object?["type"] as? String ?? "text"
        @unknown default:
            kind = "other"
        }
        lock.lock()
        kinds.append(kind)
        lock.unlock()
    }

    func snapshot() -> [String] {
        lock.lock()
        defer { lock.unlock() }
        return kinds
    }
}

@MainActor
private final class Fixture {
    let directory: URL
    let audio = FakeAudio()
    let stream = FakeStream()
    var inserted = 0
    /// Textes collés, dans l'ordre.
    var insertedTexts: [String] = []
    /// Textes copiés automatiquement après un collage raté (jamais dans le vrai presse-papiers).
    var copied: [String] = []
    var transcriptions = 0
    var cues: [DictationCue] = []
    var watches: [(String, pid_t, [String], @MainActor ([CorrectionLearner.Candidate]) -> Void)] = []
    /// Mots soumis au juge, et ceux qu'il accepte (tous par défaut). Aucun appel réseau.
    var judged: [[CorrectionLearner.Candidate]] = []
    /// Coupures et rétablissements du son demandés (jamais exécutés : le vrai son du Mac n'est pas touché).
    var mutes: [OutputMuteMode] = []
    var restores = 0
    var approved: Set<String>?
    var microphoneRequests = 0
    var model: AppModel!

    init(configure: (inout AppDependencies) -> Void = { _ in }) throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("wispad-tests-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var deps = AppDependencies()
        deps.focusTakesText = { false }
        deps.copyText = { _ in }
        deps.loadKey = { "fixture-" + $0 }
        deps.saveKey = { _, _ in true }
        deps.refreshKeys = { true }
        deps.requestMicrophone = { [weak self] in self?.microphoneRequests += 1; return true }
        deps.captureContext = { let context = DictationContext(); context.pid = 4242; return (context, Task { nil }) }
        deps.frontmostApp = {
            let context = DictationContext()
            context.pid = 5151
            context.appName = "Éditeur de test"
            context.bundleID = "test.editeur"
            return context
        }
        deps.makeCapture = { [audio] in audio }
        deps.makeSession = { [stream] _ in stream }
        deps.transcribe = { [weak self] _, _ in self?.transcriptions += 1; return "Phrase de test." }
        deps.playCue = { [weak self] cue, _ in self?.cues.append(cue) }
        deps.watchCorrections = { [weak self] text, pid, known, learned in
            self?.watches.append((text, pid, known, learned))
        }
        deps.clean = { text, _, _, _ in CleanupOutcome(text: text) }
        deps.muteOutput = { [weak self] _, mode in self?.mutes.append(mode) }
        deps.restoreOutput = { [weak self] in self?.restores += 1 }
        deps.judgeTerms = { [weak self] candidates, _, _ in
            self?.judged.append(candidates)
            let kept = candidates.map(\.corrected).filter { self?.approved?.contains($0) ?? true }
            return TermJudgement(kept: learnedTerms(kept), usages: [UsageEvent(api: .deepSeekCleanup, model: CleanupModel.deepSeek, costUSD: 0.00001)])
        }
        deps.insert = { [weak self] text, _, shouldProceed, _ in
            guard shouldProceed() else { return .cancelled }
            self?.inserted += 1
            self?.insertedTexts.append(text)
            return .inserted
        }
        deps.systemShortcuts = { [] }
        configure(&deps)
        model = try AppModel(supportDirectory: directory, settings: AppSettings(), dependencies: deps)
    }

    func dispose() {
        audio.tailRelease.resolve(.success(()))
        model.coordinator.cancel()
        try? FileManager.default.removeItem(at: directory)
    }
}

@MainActor
private final class TransactionLog {
    struct Entry {
        var mode: OverlayMode
        var animated: Bool
        var disablesAnimations: Bool
    }
    var entries: [Entry] = []
}

/// Relève la transaction de chaque changement de mode de la bulle, comme la vue la reçoit.
private struct ModeProbe: View {
    var state: OverlayState
    var log: TransactionLog

    var body: some View {
        // Un Text et non Color.clear : une vue sans rien à dessiner ne reçoit pas les transactions.
        Text(String(describing: state.mode)).transaction(value: state.mode) { transaction in
            log.entries.append(.init(mode: state.mode, animated: transaction.animation != nil, disablesAnimations: transaction.disablesAnimations))
        }
    }
}

/// Le micro peut continuer à tourner alors que macOS a retiré son panneau : vérifier la fenêtre,
/// pas seulement la phase du coordinateur. Ces contrôles partagent l'écran et se suivent donc.
@Suite(.serialized)
@MainActor
struct OverlayVisibilityRegressionTests {
    @Test func listeningRestoresUnexpectedlyHiddenPanelWithoutRestartingCapture() async throws {
        _ = NSApplication.shared
        let f = try Fixture()
        let overlay = f.model.overlay
        overlay.displaysPanel = true
        // Le Mac peut changer d'espace pendant le test : le panneau suivi ici ne doit pas être remplacé.
        overlay.isOnActiveSpace = { _ in true }
        overlay.install(model: f.model)
        let panel = try #require(overlay.panel)
        // Rien à l'écran : la fenêtre transparente, sans ombre, n'a plus que du vide à dessiner.
        panel.contentView?.isHidden = true
        defer {
            f.dispose()
            panel.orderOut(nil)
        }
        let coordinator = f.model.coordinator
        await coordinator.begin(.toggle)
        #expect(coordinator.phase == .listening(.toggle))
        #expect(overlay.state.presented)
        #expect(panel.isVisible)
        #expect(!panel.isKeyWindow)
        #expect(f.audio.starts == 1)
        #expect(f.microphoneRequests == 1)

        // Simule un retrait externe du panneau, sans arrêter le micro ni changer la phase.
        panel.orderOut(nil)
        #expect(!panel.isVisible)
        let deadline = Date().addingTimeInterval(0.6)
        while !panel.isVisible, Date() < deadline {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        #expect(panel.isVisible)
        #expect(overlay.state.presented)
        #expect(coordinator.phase == .listening(.toggle))
        #expect(f.audio.isRunning)
        #expect(f.audio.starts == 1)
        #expect(f.microphoneRequests == 1)
        #expect(!panel.isKeyWindow)

        await coordinator.end()
        #expect(coordinator.phase == .idle)
        // Le retrait voulu doit rester retiré, même après le filet de 900 ms et la surveillance.
        try await Task.sleep(nanoseconds: 1_050_000_000)
        #expect(!overlay.state.presented)
        #expect(!panel.isVisible)
        #expect(!f.audio.isRunning)
        #expect(f.inserted == 1)
    }

    @Test func dictationStaysVisibleAfterReplacingAnExpiringNotice() async throws {
        _ = NSApplication.shared
        let f = try Fixture()
        let overlay = f.model.overlay
        overlay.displaysPanel = true
        // Le Mac peut changer d'espace pendant le test : le panneau suivi ici ne doit pas être remplacé.
        overlay.isOnActiveSpace = { _ in true }
        overlay.install(model: f.model)
        let panel = try #require(overlay.panel)
        // Rien à l'écran : la fenêtre transparente, sans ombre, n'a plus que du vide à dessiner.
        panel.contentView?.isHidden = true
        defer {
            f.dispose()
            panel.orderOut(nil)
        }
        let coordinator = f.model.coordinator
        coordinator.announce("Information de démonstration.", relay: false)
        #expect(overlay.state.presented)
        #expect(panel.isVisible)
        await coordinator.begin(.toggle)
        #expect(coordinator.notice == nil)
        #expect(coordinator.phase == .listening(.toggle))

        // Traverse l'ancienne disparition et l'expiration de l'annonce pendant la même écoute.
        let deadline = Date().addingTimeInterval(DictationCoordinator.noticeSeconds + 0.15)
        while Date() < deadline {
            #expect(overlay.state.presented)
            #expect(panel.isVisible)
            #expect(!panel.isKeyWindow)
            #expect(coordinator.phase == .listening(.toggle))
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        #expect(f.audio.starts == 1)
        #expect(f.microphoneRequests == 1)
        coordinator.cancel()
    }
}

/// macOS ne montre pas la bulle dans une app passée en plein écran après sa première apparition :
/// seul un panneau neuf rejoint cet espace. Sans espace plein écran dans les tests, la lecture de
/// `isOnActiveSpace` est simulée. Panneaux jamais visibles : contenu masqué, fond transparent.
@Suite(.serialized)
@MainActor
struct OverlaySpaceRegressionTests {
    /// Panneaux que la simulation place hors de l'espace actif.
    @MainActor
    private final class OffSpace {
        var windows: Set<ObjectIdentifier> = []
        func contains(_ window: NSWindow) -> Bool { windows.contains(ObjectIdentifier(window)) }
        func insert(_ window: NSWindow) { windows.insert(ObjectIdentifier(window)) }
    }

    private func postSpaceChange(_ overlay: OverlayController) async throws {
        let generation = overlay.spaceGeneration
        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.activeSpaceDidChangeNotification, object: NSWorkspace.shared)
        let deadline = Date().addingTimeInterval(1)
        while overlay.spaceGeneration == generation, Date() < deadline {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(overlay.spaceGeneration == generation + 1)
    }

    @Test func panelOffTheActiveSpaceIsReplacedKeepingItsContent() async throws {
        _ = NSApplication.shared
        let f = try Fixture()
        defer { f.dispose() }
        let overlay = f.model.overlay
        overlay.install(model: f.model)
        let original = try #require(overlay.panel)
        let content = try #require(original.contentView)
        #expect(!overlay.replacePanelIfOffActiveSpace())
        #expect(overlay.panel === original)

        let start = Date()
        overlay.now = { start }
        overlay.isOnActiveSpace = { _ in false }
        #expect(overlay.replacePanelIfOffActiveSpace())
        let replacement = try #require(overlay.panel)
        #expect(replacement !== original)
        #expect(replacement.contentView === content)
        #expect(original.contentView !== content)
        #expect(!replacement.isVisible && !original.isVisible)
        #expect(replacement.level == original.level)
        #expect(replacement.collectionBehavior == original.collectionBehavior)
        #expect(replacement.styleMask == original.styleMask)
        #expect(replacement.frame == original.frame)
        #expect(replacement.ignoresMouseEvents)
        #expect(!replacement.hidesOnDeactivate && !replacement.canHide)
        #expect(overlay.diagnosticState.spaceReplacements == 1)

        // Même espace : pas de nouvelle tentative aussitôt, même si le panneau neuf n'y est pas non plus.
        #expect(!overlay.replacePanelIfOffActiveSpace())
        #expect(overlay.panel === replacement)

        try await postSpaceChange(overlay)
        #expect(overlay.replacePanelIfOffActiveSpace())
        #expect(overlay.panel !== replacement)
        #expect(overlay.panel?.contentView === content)
        #expect(overlay.diagnosticState.spaceReplacements == 2)

        overlay.isOnActiveSpace = { _ in true }
        try await postSpaceChange(overlay)
        let current = overlay.panel
        #expect(!overlay.replacePanelIfOffActiveSpace())
        #expect(overlay.panel === current)
        #expect(overlay.diagnosticState.spaceReplacements == 2)
    }

    /// macOS n'annonce pas toujours le changement d'espace : une bulle déjà remplacée doit pouvoir l'être encore.
    @Test func bubbleComesBackWhenTheSpaceChangeIsNotAnnounced() throws {
        _ = NSApplication.shared
        let f = try Fixture()
        defer { f.dispose() }
        let overlay = f.model.overlay
        overlay.install(model: f.model)
        var clock = Date()
        overlay.now = { clock }
        overlay.isOnActiveSpace = { _ in false }
        #expect(overlay.replacePanelIfOffActiveSpace())
        // Revue dans l'espace actif, puis perdue sans annonce : remplacée tout de suite.
        overlay.isOnActiveSpace = { _ in true }
        #expect(!overlay.replacePanelIfOffActiveSpace())
        overlay.isOnActiveSpace = { _ in false }
        #expect(overlay.replacePanelIfOffActiveSpace())
        // Jamais revue : essais de plus en plus espacés, sans abandon.
        for wait in [1.0, 2, 4, 8, 8, 8] {
            clock += wait - 0.1
            #expect(!overlay.replacePanelIfOffActiveSpace())
            clock += 0.1
            #expect(overlay.replacePanelIfOffActiveSpace())
        }
        #expect(overlay.spaceGeneration == 0)
    }

    @Test func dictationShowsTheBubbleOnANewPanelWhenTheOldOneIsOffTheActiveSpace() async throws {
        _ = NSApplication.shared
        let f = try Fixture()
        let overlay = f.model.overlay
        overlay.displaysPanel = true
        overlay.install(model: f.model)
        let stale = try #require(overlay.panel)
        let content = try #require(stale.contentView)
        // Rien à l'écran : la fenêtre transparente, sans ombre, n'a plus que du vide à dessiner.
        content.isHidden = true
        let offSpace = OffSpace()
        offSpace.insert(stale)
        overlay.isOnActiveSpace = { !offSpace.contains($0) }
        defer {
            f.dispose()
            overlay.panel?.orderOut(nil)
            stale.orderOut(nil)
        }
        let coordinator = f.model.coordinator
        // Maintien : la bulle laisse passer la souris pendant tout le test.
        await coordinator.begin(.pushToTalk)
        #expect(coordinator.phase == .listening(.pushToTalk))
        let first = try #require(overlay.panel)
        #expect(first !== stale)
        #expect(first.isVisible)
        #expect(!stale.isVisible)
        #expect(first.contentView === content)
        #expect(first.ignoresMouseEvents)
        #expect(!first.isKeyWindow)
        #expect(overlay.state.presented)

        // Passage à une autre app en plein écran pendant que l'utilisateur parle.
        offSpace.insert(first)
        try await postSpaceChange(overlay)
        let deadline = Date().addingTimeInterval(0.6)
        while overlay.panel === first, Date() < deadline {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        let second = try #require(overlay.panel)
        #expect(second !== first)
        #expect(second.isVisible)
        #expect(!first.isVisible)
        #expect(second.contentView === content)
        #expect(!second.isKeyWindow)
        #expect(coordinator.phase == .listening(.pushToTalk))
        #expect(f.audio.isRunning)
        #expect(f.audio.starts == 1)
        #expect(f.microphoneRequests == 1)

        // Un autre plein écran que macOS n'annonce pas : la bulle revient quand même, pendant la même dictée.
        offSpace.insert(second)
        let unannounced = Date().addingTimeInterval(4)
        while overlay.panel === second, Date() < unannounced {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        let third = try #require(overlay.panel)
        #expect(third !== second)
        #expect(third.isVisible)
        #expect(!second.isVisible)
        #expect(third.contentView === content)
        #expect(!third.isKeyWindow)
        #expect(overlay.diagnosticState.spaceReplacements == 3)
        #expect(f.audio.starts == 1)

        await coordinator.end()
        #expect(coordinator.phase == .idle)
        try await Task.sleep(nanoseconds: 1_050_000_000)
        #expect(!overlay.state.presented)
        #expect(!third.isVisible)
        #expect(!f.audio.isRunning)
        #expect(f.inserted == 1)
    }
}

@MainActor
struct AppRegressionTests {
    @Test func tooShortDictationIsDiscardedWithoutCallingTheAPI() async throws {
        let f = try Fixture()
        defer { f.dispose() }
        f.audio.duration = 0.1
        await f.model.coordinator.begin(.pushToTalk)
        let url = try #require(f.audio.url)
        await f.model.coordinator.end()
        #expect(f.transcriptions == 0)
        #expect(f.inserted == 0)
        #expect(f.model.history.isEmpty)
        #expect(f.model.coordinator.phase == .idle)
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }

    @Test func dictationRecordsEachBilledCall() async throws {
        let f = try Fixture {
            $0.clean = { text, _, _, _ in
                let cleanup = UsageEvent(api: .deepSeekCleanup, model: CleanupModel.deepSeek, tokens: TokenUsage(input: 80, output: 20), costUSD: 0.00005)
                return CleanupOutcome(text: text, usage: cleanup)
            }
        }
        defer { f.dispose() }
        await f.model.coordinator.begin(.pushToTalk)
        await f.model.coordinator.end()
        // Flux en direct vide → repli fichier : les deux sont facturés, plus la correction.
        let apis = Set(f.model.usage.map(\.api))
        #expect(apis == [.xaiStreaming, .xaiFile, .deepSeekCleanup])
        let stream = try #require(f.model.usage.first { $0.api == .xaiStreaming })
        #expect(stream.audioSeconds == 2)
        #expect(abs((stream.costUSD ?? 0) - 0.20 * 2 / 3_600) < 1e-9)
        let stored = try f.model.store.usageEvents()
        #expect(stored.count == 3)
        #expect(UsageSummary.make(events: f.model.usage).rows.count == 3)
    }

    @Test func interimThenDoneWithoutFinalUsesTheFile() async throws {
        let files = OSAllocatedUnfairLock(initialState: 0)
        let replay = UnfinalizedReplay()
        let f = try Fixture {
            $0.makeSession = { _ in replay }
            $0.transcribe = { _, _ in
                files.withLock { $0 += 1 }
                return "Phrase complète du fichier."
            }
        }
        defer { f.dispose() }
        f.model.overlay.displaysPanel = false
        f.model.settings.learnCorrections = false
        f.model.settings.soundsEnabled = false
        // Vérification coupée : ce test verrouille le repli quand la fin du flux n'est pas finalisée.
        f.model.settings.verifyWithFile = false
        await f.model.coordinator.begin(.toggle)
        await f.model.coordinator.end()
        #expect(files.withLock { $0 } == 1)
        #expect(f.insertedTexts == ["Phrase complète du fichier."])
        #expect(f.model.usage.contains { $0.api == .xaiStreaming && $0.succeeded })
        #expect(f.model.usage.contains { $0.api == .xaiFile && $0.succeeded })
        let trace = try #require(try f.model.store.recentTraces(limit: 1).first)
        #expect(trace.streamFallback == .unfinalized)
        let kinds = replay.kinds()
        let finalize = try #require(kinds.firstIndex(of: "finalize"))
        let done = try #require(kinds.firstIndex(of: "audio.done"))
        let audio = try #require(kinds.firstIndex { $0.hasPrefix("audio:") })
        #expect(audio < finalize)
        #expect(finalize < done)
    }

    @Test func finalThenDoneDoesNotUseTheFile() async throws {
        let files = OSAllocatedUnfairLock(initialState: 0)
        let replay = FinalizedReplay()
        let f = try Fixture {
            $0.makeSession = { _ in replay }
            $0.transcribe = { _, _ in
                files.withLock { $0 += 1 }
                return "Phrase du fichier."
            }
        }
        defer { f.dispose() }
        f.model.overlay.displaysPanel = false
        f.model.settings.learnCorrections = false
        f.model.settings.soundsEnabled = false
        // Vérification coupée : un flux finalisé ne rappelle pas le fichier.
        f.model.settings.verifyWithFile = false
        await f.model.coordinator.begin(.toggle)
        await f.model.coordinator.end()
        #expect(files.withLock { $0 } == 0)
        #expect(f.insertedTexts == ["Phrase finale du flux."])
        #expect(!f.model.usage.contains { $0.api == .xaiFile })
        let trace = try #require(try f.model.store.recentTraces(limit: 1).first)
        #expect(trace.streamFallback == nil)
    }

    @Test func shortCoverageUsesTheFileAndASmallGapDoesNot() async throws {
        let files = OSAllocatedUnfairLock(initialState: 0)
        let f = try Fixture {
            $0.transcribe = { _, _ in
                files.withLock { $0 += 1 }
                return "Phrase complète du fichier."
            }
        }
        defer { f.dispose() }
        f.model.overlay.displaysPanel = false
        f.model.settings.learnCorrections = false
        // Vérification coupée : la couverture courte part au fichier, un petit trou reste au flux.
        f.model.settings.verifyWithFile = false
        f.audio.duration = 6
        f.stream.text = "Trop court."
        f.stream.endingFinalized = true
        f.stream.coveredSeconds = 1
        await f.model.coordinator.begin(.pushToTalk)
        await f.model.coordinator.end()
        #expect(files.withLock { $0 } == 1)
        #expect(f.insertedTexts == ["Phrase complète du fichier."])
        let trace = try #require(try f.model.store.recentTraces(limit: 1).first)
        #expect(trace.streamFallback == .shortCoverage)

        files.withLock { $0 = 0 }
        f.audio.duration = 4
        f.stream.text = "Phrase assez couverte."
        f.stream.endingFinalized = true
        f.stream.coveredSeconds = 2
        await f.model.coordinator.begin(.pushToTalk)
        await f.model.coordinator.end()
        #expect(files.withLock { $0 } == 0)
        #expect(f.insertedTexts.last == "Phrase assez couverte.")
    }

    @Test func failedFileTranscriptionIsCountedAsFailure() async throws {
        let f = try Fixture { $0.transcribe = { _, _ in throw URLError(.notConnectedToInternet) } }
        defer { f.dispose() }
        await f.model.coordinator.begin(.pushToTalk)
        await f.model.coordinator.end()
        let file = try #require(f.model.usage.first { $0.api == .xaiFile })
        #expect(!file.succeeded)
        #expect(file.costUSD == nil)
    }

    @Test func silentVoiceProviderFallsBackToOpenAIAndSaysSo() async throws {
        let f = try Fixture {
            $0.transcribe = { _, speech in
                if speech.provider == .xai { throw URLError(.timedOut) }
                return "Phrase de secours."
            }
        }
        defer { f.dispose() }
        f.model.overlay.displaysPanel = false
        let coordinator = f.model.coordinator
        await coordinator.begin(.pushToTalk)
        await coordinator.end()
        // Le texte arrive quand même, transcrit par OpenAI, et la bulle le dit une fois.
        #expect(f.model.history.first?.finalText == "Phrase de secours.")
        #expect(f.model.history.first?.provider == ProviderID.openAI.rawValue)
        #expect(coordinator.relay == "OpenAI")
        #expect(coordinator.notice == "xAI ne répond pas : OpenAI prend le relais.")
        #expect(coordinator.noticeIsRelay)
        #expect(f.model.usage.contains { $0.api == .xaiFile && !$0.succeeded })
        #expect(f.model.usage.contains { $0.api == .openAIFile && $0.succeeded })
        // Deuxième échec : xAI est mis de côté, la dictée suivante part directement chez OpenAI, sans nouveau message.
        await coordinator.begin(.pushToTalk)
        await coordinator.end()
        #expect(f.model.health.isDown(ServiceHealth.voice(.xai)))
        await coordinator.begin(.pushToTalk)
        #expect(coordinator.relay == "OpenAI")
        coordinator.cancel()
    }

    @Test func pasteWithoutTextFieldOffersCopyWithCountdown() async throws {
        let box = CopyBox()
        let f = try Fixture {
            $0.insert = { _, _, _, _ in .noTarget }
            $0.copyText = { box.texts.append($0) }
            $0.focusTakesText = { false }
        }
        defer { f.dispose() }
        f.model.overlay.displaysPanel = false
        await f.model.coordinator.begin(.pushToTalk)
        await f.model.coordinator.end()
        // Le texte n'est allé nulle part : la bulle le dit et propose Copier assez longtemps, sans rien copier d'office.
        #expect(f.model.coordinator.phase == .failure("Pas de champ où écrire : le texte est prêt"))
        // Sous le titre « Texte prêt à copier », la carte dit quoi faire : la dictée a commencé sans champ.
        #expect(f.model.coordinator.failureDetail == "Clique dans un champ : le texte s'y écrira")
        #expect(f.model.coordinator.failureText == "Phrase de test.")
        #expect(box.texts.isEmpty)
        #expect(DictationCoordinator.failureSeconds >= 10)
        #expect(f.model.history.first?.insertionStatus == InsertionStatus.noTarget.rawValue)
    }

    /// Champ illisible (Codex, apps Electron) : collage envoyé sans carte ni copie, audio gardé pour la reprise.
    @Test func unconfirmedPasteStaysSilentAndKeepsRecoveryAudio() async throws {
        let copies = CopyBox()
        let f = try Fixture {
            $0.insert = { _, _, _, _ in .pasteSent }
            $0.copyText = { copies.texts.append($0) }
        }
        defer { f.dispose() }
        f.model.overlay.displaysPanel = false
        f.model.settings.retention = .deleteOnSuccess
        await f.model.coordinator.begin(.pushToTalk)
        let audio = try #require(f.audio.url)
        await f.model.coordinator.end()
        #expect(f.model.coordinator.phase == .idle)
        #expect(f.model.coordinator.failureText == nil)
        #expect(f.model.statusBanner == nil)
        #expect(copies.texts.isEmpty)
        #expect(f.watches.isEmpty)
        let record = try #require(f.model.history.first)
        #expect(record.insertionStatus == InsertionStatus.pasteSent.rawValue)
        #expect(record.finalText == "Phrase de test.")
        #expect(record.audioPath == audio.path)
        #expect(FileManager.default.fileExists(atPath: audio.path))
    }

    @Test func speakersAreMutedWhileTalkingAndRestoredAfter() async throws {
        let f = try Fixture()
        defer { f.dispose() }
        f.model.overlay.displaysPanel = false
        let coordinator = f.model.coordinator
        await coordinator.begin(.toggle)
        #expect(await waitFor { !f.mutes.isEmpty })
        #expect(f.mutes == [.speakersOnly])
        await coordinator.end()
        #expect(f.restores == 1)
        // Annulation : le son revient aussi.
        await coordinator.begin(.toggle)
        #expect(await waitFor { f.mutes.count == 2 })
        coordinator.cancel()
        #expect(f.mutes.count == 2)
        #expect(f.restores == 2)
        // Réglage coupé : rien n'est touché.
        f.model.settings.muteWhileDictating = false
        await coordinator.begin(.toggle)
        try await Task.sleep(nanoseconds: 400_000_000)
        coordinator.cancel()
        #expect(f.mutes.count == 2)
    }

    @Test func olderSavedSettingsGetTheMuteDefaults() throws {
        let old = Data(#"{"provider":"xai","soundsEnabled":true}"#.utf8)
        let settings = try JSONDecoder().decode(AppSettings.self, from: old)
        #expect(settings.muteWhileDictating)
        #expect(settings.muteMode == .speakersOnly)
    }

    @Test func mainWindowOpensOnTheActiveSpace() {
        #expect(WindowStage.openingBehavior.contains(.moveToActiveSpace))
        #expect(WindowStage.openingBehavior.contains(.fullScreenAuxiliary))
        // Fermée, réduite ou sur un autre bureau : elle vient sur le bureau actif.
        #expect(WindowStage.needsMoveToActiveSpace(isVisible: false, isOnActiveSpace: false))
        #expect(WindowStage.needsMoveToActiveSpace(isVisible: false, isOnActiveSpace: true))
        #expect(WindowStage.needsMoveToActiveSpace(isVisible: true, isOnActiveSpace: false))
        // Déjà visible ici : rien ne bouge.
        #expect(!WindowStage.needsMoveToActiveSpace(isVisible: true, isOnActiveSpace: true))
    }

    /// Régression : la fenêtre gardait `.moveToActiveSpace` et quittait sa place quand on passait au bureau ou à
    /// une autre app. Hors ouverture, elle se comporte comme une fenêtre ordinaire.
    @Test func mainWindowStaysOnItsSpaceOnceShown() {
        let window = WindowStage.window(Color.clear, size: NSSize(width: 400, height: 300), minimum: NSSize(width: 200, height: 200), name: nil)
        #expect(window.collectionBehavior == WindowStage.settledBehavior)
        #expect(!WindowStage.settledBehavior.contains(.moveToActiveSpace))
        #expect(!WindowStage.settledBehavior.contains(.canJoinAllSpaces))
        #expect(!WindowStage.settledBehavior.contains(.transient))
        #expect(!window.hidesOnDeactivate)
        #expect(window.level == .normal)
    }

    @Test func cleanupRelayIsRecordedAndAnnounced() async throws {
        let failed = UsageEvent(api: .deepSeekCleanup, model: CleanupModel.deepSeek, costUSD: 0, succeeded: false)
        let relayed = UsageEvent(api: .openAICleanup, model: CleanupModel.openAIFallback, tokens: TokenUsage(input: 300, output: 20), costUSD: 0.0003)
        let f = try Fixture {
            $0.clean = { text, _, _, _ in CleanupOutcome(text: text, usage: relayed, failedUsages: [failed], fallback: "OpenAI") }
        }
        defer { f.dispose() }
        f.model.overlay.displaysPanel = false
        await f.model.coordinator.begin(.pushToTalk)
        await f.model.coordinator.end()
        #expect(f.model.usage.contains { $0.api == .deepSeekCleanup && !$0.succeeded })
        #expect(f.model.usage.contains { $0.api == .openAICleanup && $0.succeeded })
        #expect(f.model.coordinator.relay == "OpenAI")
        #expect(f.model.coordinator.notice == "DeepSeek ne répond pas : OpenAI prend le relais.")
        // Après deux échecs, DeepSeek passe après le relais pour les dictées suivantes.
        await f.model.coordinator.begin(.pushToTalk)
        await f.model.coordinator.end()
        #expect(f.model.speechRequest(context: nil).pausedCleanups == [.deepSeekCleanup])
    }

    @Test func cancelledDictationStillCountsStreamedAudio() async throws {
        let f = try Fixture()
        defer { f.dispose() }
        await f.model.coordinator.begin(.toggle)
        try await f.stream.started.value()
        f.model.coordinator.cancel()
        #expect(f.model.usage.map(\.api) == [.xaiStreaming])
        #expect(f.model.usage.first?.costUSD == nil)
    }

    @Test func cancellationBeforeStreamingStartsDoesNotInventAnAPICall() async throws {
        let f = try Fixture()
        defer { f.dispose() }
        await f.model.coordinator.begin(.toggle)
        // Le nouveau Task n'a pas encore repris sur cet acteur : aucun handshake n'a commencé.
        f.model.coordinator.cancel()
        await Task.yield()
        #expect(f.model.usage.isEmpty)
        #expect(f.transcriptions == 0)
    }

    @Test func insertedDictationWatchesCorrectionsAndLearns() async throws {
        let f = try Fixture()
        defer { f.dispose() }
        try f.model.store.addTerm("OpenAI")
        f.model.reload()
        await f.model.coordinator.begin(.pushToTalk)
        await f.model.coordinator.end()
        let watch = try #require(f.watches.first)
        #expect(watch.0 == "Phrase de test.")
        #expect(watch.1 == 4242)
        #expect(watch.2 == ["OpenAI"])
        watch.3([
            CorrectionLearner.Candidate(heard: "Sidance", corrected: "Seedance"),
            CorrectionLearner.Candidate(heard: "open ai", corrected: "openai")
        ])
        await f.model.learning?.value
        // Le mot déjà connu n'est même pas soumis au juge.
        #expect(f.judged == [[CorrectionLearner.Candidate(heard: "Sidance", corrected: "Seedance")]])
        #expect(f.model.dictionary.map(\.term).sorted() == ["OpenAI", "Seedance"])
        #expect(f.model.coordinator.learnedNotice == ["Seedance"])
        #expect(f.model.usage.first?.api == .deepSeekCleanup)
    }

    @Test func correctionJudgedIrrelevantIsNotLearned() async throws {
        let f = try Fixture()
        defer { f.dispose() }
        f.approved = ["Seedance"]
        await f.model.coordinator.begin(.pushToTalk)
        await f.model.coordinator.end()
        let watch = try #require(f.watches.first)
        watch.3([
            CorrectionLearner.Candidate(heard: "commande", corrected: "Commande"),
            CorrectionLearner.Candidate(heard: "Sidance", corrected: "Seedance")
        ])
        await f.model.learning?.value
        #expect(f.model.dictionary.map(\.term) == ["Seedance"])
        #expect(f.model.coordinator.learnedNotice == ["Seedance"])
        f.approved = []
        watch.3([CorrectionLearner.Candidate(heard: "bonjour", corrected: "Bonjour")])
        await f.model.learning?.value
        #expect(f.model.dictionary.map(\.term) == ["Seedance"])
        // L'appel de jugement compte dans la consommation, même quand rien n'est retenu.
        #expect(f.model.usage.filter { $0.api == .deepSeekCleanup }.count == 2)
    }

    @Test func learningCanBeTurnedOff() async throws {
        let f = try Fixture()
        defer { f.dispose() }
        f.model.settings.learnCorrections = false
        await f.model.coordinator.begin(.pushToTalk)
        await f.model.coordinator.end()
        #expect(f.watches.isEmpty)
    }

    @Test func soundCuesFollowSettings() async throws {
        let f = try Fixture()
        defer { f.dispose() }
        await f.model.coordinator.begin(.pushToTalk)
        await f.model.coordinator.end()
        #expect(f.cues == [.start, .stop])
        f.model.settings.soundsEnabled = false
        await f.model.coordinator.begin(.toggle)
        f.model.coordinator.cancel()
        #expect(f.cues == [.start, .stop])
    }

    @Test func startSoundWaitsForTheFirstAudioPacketAndPlaysOnce() async throws {
        let heard = AsyncResult<Void>()
        var cues: [DictationCue] = []
        let f = try Fixture {
            $0.playCue = { cue, _ in
                cues.append(cue)
                if cue == .start { heard.resolve(.success(())) }
            }
        }
        defer { f.dispose() }
        f.audio.emitsPCMOnStart = false
        await f.model.coordinator.begin(.toggle)
        #expect(cues.isEmpty)
        f.audio.onPCM?(Data())
        #expect(cues.isEmpty)
        f.audio.onPCM?(Data([0, 0]))
        try await heard.value()
        f.audio.onPCM?(Data([0, 0]))
        await Task.yield()
        #expect(cues == [.start])
        let sound = try #require(NSSound(data: SoundCues.startSignalData()))
        #expect(sound.duration > 0.1 && sound.duration < 0.25)
    }

    @Test func cancelledAudioCannotPlayAStartSoundInTheNextDictation() async throws {
        let f = try Fixture()
        defer { f.dispose() }
        f.audio.emitsPCMOnStart = false
        await f.model.coordinator.begin(.toggle)
        let latePacket = f.audio.onPCM
        f.model.coordinator.cancel()
        #expect(f.cues == [.cancel])
        await f.model.coordinator.begin(.toggle)
        latePacket?(Data([0, 0]))
        await Task.yield()
        #expect(f.cues == [.cancel])
    }

    @Test(.timeLimit(.minutes(1)))
    func cancellationDuringAudioStartupKeepsUIResponsiveAndDiscardsLateAudio() async throws {
        let f = try Fixture()
        defer { f.dispose() }
        let (entered, gate) = f.audio.holdStart(for: f.model.coordinator)
        let begin = Task { await f.model.coordinator.begin(.toggle) }
        try await entered.value()
        #expect(f.model.coordinator.phase == .starting)
        f.model.coordinator.cancel()
        gate.resolve(.success(()))
        await begin.value
        #expect(f.model.coordinator.phase == .idle)
        #expect(f.audio.abandoned == 0)
        #expect(!f.audio.isRunning)
        #expect(!f.cues.contains(.start))
        #expect(f.transcriptions == 0 && f.inserted == 0)
        let audio = try #require(f.audio.url)
        #expect(!FileManager.default.fileExists(atPath: audio.path))
    }

    // MARK: Démarrage du micro (première dictée après un lancement)

    @Test func audioStartThatHangsEndsWithMessageAndNextDictationWorks() async throws {
        let gate = AsyncResult<Void>()
        let f = try Fixture()
        defer {
            gate.resolve(.success(()))
            f.dispose()
        }
        f.audio.startGate = gate
        f.model.coordinator.audioStartLimit = 0.05
        await f.model.coordinator.begin(.toggle)
        // La bulle ne reste pas figée : elle dit pourquoi, sans bouton Historique (rien n'a été enregistré).
        #expect(f.model.coordinator.phase == .failure(DictationCoordinator.microphoneStalledMessage))
        #expect(!f.model.coordinator.failureOffersHistory)
        #expect(f.model.statusBanner == DictationCoordinator.microphoneStalledMessage)
        #expect(f.audio.abandoned == 1)
        #expect(!f.cues.contains(.start))
        // Le démarrage lent finit par rendre la main : la dictée abandonnée ne reprend pas.
        f.audio.startGate = nil
        gate.resolve(.success(()))
        let finished = await waitFor { f.audio.finishedStarts == 1 }
        #expect(finished)
        #expect(f.model.coordinator.phase == .failure(DictationCoordinator.microphoneStalledMessage))
        // Un nouvel appui relance une dictée, message encore affiché ; délai réel (en CI, les tests se partagent
        // le fil principal : 50 ms ne suffiraient pas à un démarrage normal).
        f.model.coordinator.audioStartLimit = MicrophoneStartWatch.startLimit
        await f.model.coordinator.begin(.toggle)
        #expect(f.model.coordinator.phase == .listening(.toggle))
        let heard = await waitFor { f.cues.contains(.start) }
        #expect(heard)
    }

    @Test func silentMicrophoneRestartsOnceThenListensNormally() async throws {
        let f = try Fixture()
        defer { f.dispose() }
        f.audio.emitsPCMOnStart = false
        f.model.coordinator.firstPacketLimit = 0.05
        await f.model.coordinator.begin(.toggle)
        #expect(f.model.coordinator.phase == .listening(.toggle))
        #expect(!f.cues.contains(.start))
        // Moteur muet au premier démarrage : relancé une fois, le son de début suit le premier vrai paquet.
        let heard = await waitFor { f.cues.contains(.start) }
        #expect(heard)
        #expect(f.audio.restarts == 1)
        #expect(f.model.coordinator.phase == .listening(.toggle))
        try await Task.sleep(nanoseconds: 150_000_000)
        #expect(f.audio.restarts == 1)
        #expect(f.model.coordinator.phase == .listening(.toggle))
        await f.model.coordinator.end()
        #expect(f.inserted == 1)
    }

    @Test func microphoneThatStaysSilentEndsWithMessageAndNextDictationWorks() async throws {
        let f = try Fixture()
        defer { f.dispose() }
        f.audio.emitsPCMOnStart = false
        f.audio.restartEmitsPCM = false
        f.model.coordinator.firstPacketLimit = 0.05
        await f.model.coordinator.begin(.toggle)
        let failed = await waitFor { f.model.coordinator.phase == .failure(DictationCoordinator.microphoneStalledMessage) }
        #expect(failed)
        #expect(f.audio.restarts == 1)
        #expect(!f.audio.isRunning)
        #expect(!f.cues.contains(.start))
        #expect(!f.model.coordinator.failureOffersHistory)
        #expect(f.transcriptions == 0 && f.inserted == 0)
        let audio = try #require(f.audio.url)
        #expect(!FileManager.default.fileExists(atPath: audio.path))
        // Wispad est de nouveau prêt : la dictée suivante écoute et entend.
        f.audio.emitsPCMOnStart = true
        await f.model.coordinator.begin(.toggle)
        #expect(f.model.coordinator.phase == .listening(.toggle))
        let heard = await waitFor { f.cues.contains(.start) }
        #expect(heard)
    }

    @Test func audioStartErrorIsShownInTheBubble() async throws {
        let f = try Fixture()
        defer { f.dispose() }
        f.audio.startError = AudioCaptureError.noInput
        await f.model.coordinator.begin(.pushToTalk)
        let message = try #require(AudioCaptureError.noInput.errorDescription)
        #expect(f.model.coordinator.phase == .failure(message))
        #expect(f.model.statusBanner == message)
        #expect(!f.model.coordinator.failureOffersHistory)
        #expect(!f.cues.contains(.start))
    }

    @Test(.timeLimit(.minutes(1)))
    func releaseDuringSlowAudioStartStillEndsTheDictation() async throws {
        let f = try Fixture()
        defer { f.dispose() }
        let (entered, gate) = f.audio.holdStart(for: f.model.coordinator)
        let coordinator = f.model.coordinator
        coordinator.enqueue { await coordinator.begin(.pushToTalk) }
        // Touche relâchée pendant le démarrage à froid : la fin attend son tour, elle n'est pas perdue.
        coordinator.enqueue { coordinator.endCapture() }
        try await entered.value()
        #expect(coordinator.phase == .starting)
        gate.resolve(.success(()))
        let pasted = await waitFor { f.inserted == 1 }
        #expect(pasted)
        #expect(coordinator.phase == .idle)
        #expect(f.audio.abandoned == 0)
        #expect(!f.audio.isRunning)
    }

    @Test func microphoneRestartThatHangsEndsWithMessageAndNextDictationWorks() async throws {
        let gate = AsyncResult<Void>()
        let f = try Fixture()
        defer {
            gate.resolve(.success(()))
            f.dispose()
        }
        f.audio.emitsPCMOnStart = false
        f.audio.restartEmitsPCM = false
        f.audio.restartGate = gate
        f.model.coordinator.firstPacketLimit = 0.05
        f.model.coordinator.audioRestartLimit = 0.1
        await f.model.coordinator.begin(.toggle)
        // Micro muet, puis moteur neuf qui ne rend pas la main : même délai qu'au démarrage, puis la bulle le dit.
        let failed = await waitFor { f.model.coordinator.phase == .failure(DictationCoordinator.microphoneStalledMessage) }
        #expect(failed)
        #expect(f.audio.restarts == 1)
        // Le micro se refermera seul en rendant la main : la dictée ne l'attend pas.
        #expect(f.audio.abandoned == 1)
        #expect(!f.model.coordinator.failureOffersHistory)
        #expect(!f.model.coordinator.isMetering)
        #expect(!f.cues.contains(.start))
        #expect(f.transcriptions == 0 && f.inserted == 0)
        let audio = try #require(f.audio.url)
        #expect(!FileManager.default.fileExists(atPath: audio.path))
        // Wispad est de nouveau prêt : la dictée suivante écoute et entend.
        f.audio.restartGate = nil
        gate.resolve(.success(()))
        f.audio.emitsPCMOnStart = true
        await f.model.coordinator.begin(.toggle)
        #expect(f.model.coordinator.phase == .listening(.toggle))
        let heard = await waitFor { f.cues.contains(.start) }
        #expect(heard)
    }

    @Test func microphoneThatStaysSilentAlsoClosesTheLiveStreamAndTheSpectrum() async throws {
        let f = try Fixture()
        defer { f.dispose() }
        f.audio.emitsPCMOnStart = false
        f.audio.restartEmitsPCM = false
        // Assez long pour que le flux en direct soit branché avant l'abandon.
        f.model.coordinator.firstPacketLimit = 0.3
        await f.model.coordinator.begin(.toggle)
        #expect(f.model.coordinator.isListening)
        #expect(f.model.coordinator.isMetering)
        let failed = await waitFor { f.model.coordinator.phase == .failure(DictationCoordinator.microphoneStalledMessage) }
        #expect(failed)
        // Rien ne reste ouvert : ni le flux en direct déjà branché, ni le spectre à la cadence de l'écran.
        #expect(f.stream.cancels == 1)
        #expect(!f.model.coordinator.isMetering)
        #expect(!f.audio.isRunning)
    }

    @Test func microphoneLostWhileListeningEndsTheDictationAndKeepsWhatWasSaid() async throws {
        let f = try Fixture()
        defer { f.dispose() }
        let coordinator = f.model.coordinator
        await coordinator.begin(.toggle)
        #expect(coordinator.phase == .listening(.toggle))
        // Micro débranché en pleine dictée, sans autre micro : le moteur ne peut pas repartir.
        let lost = try #require(f.audio.onInterruption)
        lost()
        let stopped = await waitFor { coordinator.phase == .failure(DictationCoordinator.microphoneLostMessage) }
        #expect(stopped)
        #expect(!f.audio.isRunning)
        #expect(!coordinator.isMetering)
        #expect(!coordinator.failureOffersHistory)
        #expect(f.cues.contains(.stop))
        // Ce qui a été dit avant la coupure est transcrit et collé.
        let pasted = await waitFor { f.inserted == 1 }
        #expect(pasted)
        #expect(f.insertedTexts == ["Phrase de test."])
        // Le raccourci démarre aussitôt une nouvelle dictée, qu'un signal tardif de la précédente n'arrête pas.
        await coordinator.begin(.toggle)
        #expect(coordinator.phase == .listening(.toggle))
        lost()
        try await Task.sleep(nanoseconds: 50_000_000)
        #expect(coordinator.phase == .listening(.toggle))
    }

    @Test func cancellingPlaysCancelCue() async throws {
        let f = try Fixture()
        defer { f.dispose() }
        await f.model.coordinator.begin(.toggle)
        f.model.coordinator.cancel()
        #expect(f.cues == [.start, .cancel])
    }

    @Test func bubbleMessagesNeverEndWithAPeriod() {
        #expect(OverlayText.display("Aucun microphone n'est disponible.") == "Aucun microphone n'est disponible")
        #expect(OverlayText.display("Collé") == "Collé")
        #expect(OverlayText.display("Patiente...") == "Patiente...")
    }

    @Test func learnedBatchIsAnnouncedOnceAndCanBeUndone() async throws {
        let f = try Fixture()
        defer { f.dispose() }
        f.model.overlay.displaysPanel = false
        let coordinator = f.model.coordinator
        f.model.learn(learnedTerms(["Seedance", "OpenRouter", "Seedance"]))
        #expect(coordinator.learningOfferedTerms == ["Seedance", "OpenRouter"])
        #expect(f.model.dictionary.count == 2)
        #expect(coordinator.notice == "« Seedance » et « OpenRouter » ajoutés au dictionnaire")
        // Une ligne discrète, comme « Collé » : jamais une carte pour quelques mots.
        let line = ImageRenderer(content: BubbleContent(mode: .learning(coordinator.notice ?? ""))
            .environment(f.model).environment(\.colorScheme, .dark))
        line.scale = 2
        let lineImage = try #require(line.nsImage)
        #expect(lineImage.size.height <= OverlayLayout.messageMaxHeight)
        #expect(lineImage.size.width <= OverlayLayout.messageMaxWidth)
        if let folder = ProcessInfo.processInfo.environment["WISPAD_OVERLAY_SNAPSHOTS"] {
            f.model.overlay.state.isHovered = true
            let renderer = ImageRenderer(content: BubbleContent(mode: .learning(coordinator.notice ?? ""))
                .environment(f.model).environment(\.colorScheme, .dark))
            renderer.scale = 2
            let image = try #require(renderer.nsImage)
            #expect(image.size.height <= OverlayLayout.panelSize.height - 20)
            #expect(image.size.width <= OverlayLayout.panelSize.width - 40)
            let tiff = try #require(image.tiffRepresentation)
            let data = try #require(NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]))
            try data.write(to: URL(fileURLWithPath: folder).appendingPathComponent("learning-batch.png"))
        }
        await coordinator.begin(.pushToTalk)
        #expect(coordinator.learningOfferedTerms.isEmpty)
        coordinator.cancel()
        #expect(coordinator.learningOfferedTerms == ["Seedance", "OpenRouter"])
        coordinator.declineLearning()
        #expect(f.model.dictionary.isEmpty)
        #expect(try f.model.store.hasRefused("Seedance"))
        #expect(try f.model.store.hasRefused("OpenRouter"))
        #expect(coordinator.notice == nil)
        f.model.learn(learnedTerms(["Seedance", "OpenRouter"]))
        #expect(f.model.dictionary.isEmpty)
        #expect(coordinator.notice == nil)
    }

    @Test func learnedWordIsShownBrieflyAndGivesWayToDictation() async throws {
        let f = try Fixture()
        defer { f.dispose() }
        f.model.overlay.displaysPanel = false
        let coordinator = f.model.coordinator
        let message = DictationCoordinator.learnedLine(["Seedance"])
        #expect(message == "« Seedance » ajouté au dictionnaire")
        coordinator.notifyLearned(["Seedance"])
        #expect(coordinator.notice == message)
        #expect(coordinator.learningOffer == "Seedance")
        #expect(OverlayMode.resolve(phase: coordinator.phase, notice: coordinator.notice, confirmsLearning: true) == .learning(message))
        #expect(OverlayMode.learning("x").isInteractive)
        #expect(OverlayMode.notice("x").isInteractive)
        // Une dictée qui commence remplace le message, sans le perdre.
        await coordinator.begin(.pushToTalk)
        #expect(coordinator.notice == nil)
        #expect(OverlayMode.resolve(phase: coordinator.phase, notice: coordinator.notice) == .listening)
        coordinator.notifyLearned(["OpenRouter"])
        #expect(coordinator.notice == nil)
        coordinator.cancel()
        #expect(coordinator.learningOfferedTerms == ["Seedance", "OpenRouter"])
        #expect(coordinator.notice == "« Seedance » et « OpenRouter » ajoutés au dictionnaire")
        #expect(f.model.dictionary.isEmpty)
    }

    @Test func keepingOrRefusingALearnedWord() async throws {
        let f = try Fixture()
        defer { f.dispose() }
        f.model.overlay.displaysPanel = false
        let coordinator = f.model.coordinator
        f.model.learn(learnedTerms(["Seedance"]))
        f.model.learn(learnedTerms(["OpenRouter"]))
        #expect(f.model.dictionary.map(\.term) == ["OpenRouter", "Seedance"])
        #expect(coordinator.notice == DictationCoordinator.learnedLine(["Seedance"]))
        coordinator.dismissCurrentNotice()
        #expect(coordinator.notice == DictationCoordinator.learnedLine(["OpenRouter"]))
        #expect(f.model.dictionary.map(\.term) == ["OpenRouter", "Seedance"])
        coordinator.declineLearning()
        #expect(coordinator.notice == nil)
        #expect(f.model.dictionary.map(\.term) == ["Seedance"])
        #expect(try f.model.store.hasRefused("OpenRouter"))
        #expect(try !f.model.store.hasRefused("Seedance"))

        let path = f.model.supportURL.appendingPathComponent("wispad.sqlite").path
        let reopened = try HistoryStore(path: path)
        #expect(try reopened.hasRefused("openrouter"))
        #expect(try reopened.dictionary().map(\.term) == ["Seedance"])

        let speech = SpeechRequest(provider: .xai, liveModel: "m", fileModel: "m", apiKey: "x", language: .french, keyterms: [], prompt: "")
        f.model.considerLearning(
            [CorrectionLearner.Candidate(heard: "open router", corrected: "OpenRouter")],
            dictated: "On passe par open router.",
            speech: speech
        )
        await f.model.learning?.value
        #expect(f.judged.isEmpty)
        #expect(f.model.dictionary.map(\.term) == ["Seedance"])

        f.model.considerLearning(
            [CorrectionLearner.Candidate(heard: "cloude", corrected: "Cloudflare")],
            dictated: "Le cache est chez cloude.",
            speech: speech
        )
        await f.model.learning?.value
        #expect(f.judged.map { $0.map(\.corrected) } == [["Cloudflare"]])
        #expect(f.model.dictionary.map(\.term).sorted() == ["Cloudflare", "Seedance"])
    }

    @Test func learningOfferWaitsUntilTheDictationEnds() async throws {
        let f = try Fixture()
        defer { f.dispose() }
        f.model.overlay.displaysPanel = false
        let coordinator = f.model.coordinator
        await coordinator.begin(.pushToTalk)
        f.model.learn(learnedTerms(["Seedance"]))
        #expect(coordinator.notice == nil)
        #expect(coordinator.phase != .idle)
        #expect(f.model.dictionary.map(\.term) == ["Seedance"])
        coordinator.cancel()
        #expect(coordinator.phase == .idle)
        #expect(coordinator.notice == DictationCoordinator.learnedLine(["Seedance"]))
        #expect(f.model.dictionary.map(\.term) == ["Seedance"])
    }

    @Test func unansweredLearningOfferKeepsTheWord() throws {
        let f = try Fixture()
        defer { f.dispose() }
        f.model.overlay.displaysPanel = false
        #expect(DictationCoordinator.learningSeconds == 5)
        f.model.learn(learnedTerms(["Seedance"]))
        #expect(f.model.coordinator.notice == DictationCoordinator.learnedLine(["Seedance"]))
        // Même geste que la minuterie de 5 s : le mot reste, le message part, rien n'est refusé.
        f.model.coordinator.dismissCurrentNotice()
        #expect(f.model.coordinator.notice == nil)
        #expect(f.model.dictionary.map(\.term) == ["Seedance"])
        #expect(try !f.model.store.hasRefused("Seedance"))
    }

    /// Nouvelle version : rappelée une seule fois, quand la bulle se libère après une dictée (jamais pendant), avec
    /// Voir et Ne plus me rappeler ; jamais pendant la configuration guidée.
    @Test func updateReminderComesOnceAfterADictation() async throws {
        let f = try Fixture()
        defer { f.dispose() }
        f.model.overlay.displaysPanel = false
        let coordinator = f.model.coordinator
        var release = ReleaseInfo(version: SemanticVersion(major: 0, minor: 1, patch: 2), tag: "v0.1.2", notes: "",
                                  pageURL: ReleaseCheck.releasesURL, diskImage: nil)
        let message = DictationCoordinator.updateMessage(release.version)
        #expect(message == "Wispad 0.1.2 est disponible")
        // Configuration guidée en cours : aucun rappel.
        #expect(f.model.onboarding != nil)
        f.model.noteAvailableRelease(release)
        #expect(coordinator.pendingUpdate == nil)
        f.model.completeOnboarding()

        // Rien au repos tant qu'aucune dictée n'a eu lieu : on n'est peut-être pas devant le Mac.
        f.model.noteAvailableRelease(release)
        #expect(coordinator.notice == nil)
        await coordinator.begin(.pushToTalk)
        #expect(coordinator.notice == nil)
        coordinator.cancel()
        #expect(coordinator.notice == message)
        #expect(coordinator.noticeOffersUpdate)
        #expect(OverlayMode.resolve(phase: coordinator.phase, notice: coordinator.notice, offersUpdate: true) == .update(message))
        #expect(OverlayMode.update(message).isInteractive && OverlayMode.update(message).isMessage)
        #expect(f.model.settings.updateRemindedVersion == "0.1.2")
        #expect(f.model.updateSheet == nil)

        // Coupé par une dictée, il reparaît à la fin de celle-ci.
        await coordinator.begin(.pushToTalk)
        #expect(coordinator.notice == nil)
        coordinator.cancel()
        #expect(coordinator.notice == message)

        // Ne plus me rappeler : il part et ne revient plus pour cette version, même à la vérification suivante.
        coordinator.declineUpdateOffer()
        #expect(coordinator.notice == nil)
        f.model.noteAvailableRelease(release)
        await coordinator.begin(.pushToTalk)
        coordinator.cancel()
        #expect(coordinator.notice == nil)

        // Une version plus récente est rappelée à son tour ; Voir ouvre la fenêtre sur ses notes.
        release.version = SemanticVersion(major: 0, minor: 1, patch: 3)
        release.tag = "v0.1.3"
        f.model.noteAvailableRelease(release)
        await coordinator.begin(.pushToTalk)
        coordinator.cancel()
        #expect(coordinator.notice == DictationCoordinator.updateMessage(release.version))
        coordinator.openUpdateOffer()
        #expect(coordinator.notice == nil)
        #expect(f.model.updateSheet == release)
        #expect(f.model.settings.updateRemindedVersion == "0.1.3")
    }

    @Test func hoveringHoldsAMessageAndTheCrossClosesIt() async throws {
        let f = try Fixture()
        defer { f.dispose() }
        f.model.overlay.displaysPanel = false
        let coordinator = f.model.coordinator
        // Messages seulement : la bulle d'enregistrement n'a ni décompte ni ✕.
        #expect(OverlayMode.notice("x").isMessage && OverlayMode.failure("x").isMessage && OverlayMode.learning("x").isMessage)
        #expect(!OverlayMode.listening.isMessage && !OverlayMode.handsFree.isMessage && !OverlayMode.finishing.isMessage)

        coordinator.announce("Collé", relay: false, seconds: 0.2)
        coordinator.holdMessages(true)
        #expect(coordinator.noticeTimer.countdown?.isPaused == true)
        try await Task.sleep(nanoseconds: 400_000_000)
        #expect(coordinator.notice == "Collé")
        // Le pointeur sort : le décompte reprend où il s'était arrêté, puis le message part.
        coordinator.holdMessages(false)
        #expect(coordinator.noticeTimer.countdown?.isPaused == false)
        let deadline = Date().addingTimeInterval(15)
        while coordinator.notice != nil, Date() < deadline { try await Task.sleep(nanoseconds: 20_000_000) }
        #expect(coordinator.notice == nil)
        #expect(coordinator.noticeTimer.countdown == nil)

        // Pointeur qui a bougé sur la bulle : le message suivant attend aussi ; ✕ le ferme tout de suite.
        coordinator.holdMessages(true)
        coordinator.announce("Collé", relay: false)
        #expect(coordinator.noticeTimer.countdown?.isPaused == true)
        coordinator.closeMessage()
        #expect(coordinator.notice == nil)
        #expect(coordinator.noticeTimer.countdown == nil)
        coordinator.holdMessages(false)

        // ✕ sur une proposition de mot : le mot reste, comme à la fin du décompte.
        f.model.learn(learnedTerms(["Seedance"]))
        #expect(coordinator.notice == DictationCoordinator.learnedLine(["Seedance"]))
        coordinator.closeMessage()
        #expect(coordinator.notice == nil)
        #expect(f.model.dictionary.map(\.term) == ["Seedance"])
        #expect(try !f.model.store.hasRefused("Seedance"))
    }

    /// Cadre, en points, des pixels au moins à moitié aussi opaques que le plus opaque (le flou ne compte pas).
    private static func opaqueBox(_ rep: NSBitmapImageRep) -> CGRect {
        var alphas: [[CGFloat]] = []
        for y in 0..<rep.pixelsHigh {
            alphas.append((0..<rep.pixelsWide).map { rep.colorAt(x: $0, y: y)?.alphaComponent ?? 0 })
        }
        let threshold = (alphas.joined().max() ?? 0) * 0.5
        var box = CGRect.null
        for (y, row) in alphas.enumerated() {
            for (x, alpha) in row.enumerated() where alpha >= threshold && alpha > 0 {
                box = box.union(CGRect(x: x, y: y, width: 1, height: 1))
            }
        }
        let scale = CGFloat(rep.pixelsWide) / rep.size.width
        return CGRect(x: box.minX / scale, y: box.minY / scale, width: box.width / scale, height: box.height / scale)
    }

    @Test func overlayModeFollowsPhaseAndOnlyButtonStatesCatchTheMouse() {
        #expect(OverlayMode(.idle) == nil)
        #expect(OverlayMode(.starting) == .listening)
        #expect(OverlayMode(.listening(.pushToTalk)) == .listening)
        #expect(OverlayMode(.listening(.toggle)) == .handsFree)
        #expect(OverlayMode(.finishing) == .finishing)
        #expect(OverlayMode(.failure("x")) == .failure("x"))
        #expect(!OverlayMode.listening.isInteractive)
        #expect(!OverlayMode.finishing.isInteractive)
        #expect(OverlayMode.handsFree.isInteractive)
        #expect(OverlayMode.failure("x").isInteractive)
        #expect(OverlayMode.learning("x").isInteractive)
        #expect(OverlayMode.notice("x").isInteractive)
    }

    @Test func overlaySitsJustAboveTheDockOrNearTheScreenEdge() {
        let screen = NSRect(x: 0, y: 0, width: 1512, height: 982)
        // Dock en bas : la pilule repose 6 pt au-dessus de son bord haut.
        let withDock = NSRect(x: 0, y: 72, width: 1512, height: 877)
        #expect(OverlayLayout.pillBottom(screen: screen, visible: withDock, dockShown: true) == 78)
        let panel = OverlayLayout.panelFrame(screen: screen, visible: withDock, dockShown: true)
        #expect(panel.size == OverlayLayout.panelSize)
        #expect(panel.minY + OverlayLayout.bottomMargin == 78)
        #expect(panel.midX == withDock.midX)
        // App en plein écran : le Dock est caché mais visibleFrame lui garde sa place (minY = 59).
        // La pilule descend à 10 pt du bas au lieu de flotter 65 pt au-dessus du contenu.
        let fullScreenVisible = NSRect(x: 0, y: 59, width: 1512, height: 890)
        #expect(OverlayLayout.pillBottom(screen: screen, visible: fullScreenVisible, dockShown: false) == 10)
        // Le panneau dépasse sous l'écran de la place de l'ombre (invisible) ; la pilule, elle, est à 10 pt.
        #expect(OverlayLayout.panelFrame(screen: screen, visible: fullScreenVisible, dockShown: false).minY + OverlayLayout.bottomMargin == 10)
        // Dock masqué ou sur le côté : 10 pt du bas de l'écran, que sa fenêtre soit là ou non.
        let dockOnLeft = NSRect(x: 64, y: 0, width: 1448, height: 949)
        #expect(OverlayLayout.pillBottom(screen: screen, visible: dockOnLeft, dockShown: true) == 10)
        #expect(OverlayLayout.pillBottom(screen: screen, visible: dockOnLeft, dockShown: false) == 10)
        #expect(OverlayLayout.panelFrame(screen: screen, visible: dockOnLeft, dockShown: true).minY + OverlayLayout.bottomMargin == 10)
        // Écran secondaire placé sous le principal : mêmes règles, en coordonnées globales.
        let lower = NSRect(x: -200, y: -1080, width: 1920, height: 1080)
        let lowerVisible = NSRect(x: -200, y: -1010, width: 1920, height: 985)
        #expect(OverlayLayout.pillBottom(screen: lower, visible: lowerVisible, dockShown: true) == -1004)
        #expect(OverlayLayout.pillBottom(screen: lower, visible: lowerVisible, dockShown: false) == -1070)
    }

    @Test func dockCountsOnlyWhenItsWindowIsOnThatScreen() {
        let level = Int(CGWindowLevelForKey(.dockWindow))
        func window(pid: pid_t, layer: Int, _ bounds: CGRect) -> [String: Any] {
            [kCGWindowOwnerPID as String: NSNumber(value: pid), kCGWindowLayer as String: NSNumber(value: layer),
             kCGWindowBounds as String: bounds.dictionaryRepresentation]
        }
        let main = NSRect(x: 0, y: 0, width: 1512, height: 982)
        let dock: Set<pid_t> = [640]
        // Bureau ordinaire : la fenêtre du Dock (niveau Dock, tout l'écran) est affichée.
        let desktop = [window(pid: 640, layer: level, CGRect(x: 0, y: 0, width: 1512, height: 982))]
        #expect(OverlayLayout.dockShown(on: main, primaryHeight: 982, windows: desktop, dockPIDs: dock))
        // Espace plein écran : elle n'est plus dans la liste des fenêtres à l'écran.
        #expect(!OverlayLayout.dockShown(on: main, primaryHeight: 982, windows: [], dockPIDs: dock))
        // Autres fenêtres du Dock (autre niveau) ou autre app au niveau du Dock : ne comptent pas.
        let others = [
            window(pid: 640, layer: 0, CGRect(x: 0, y: 900, width: 1512, height: 82)),
            window(pid: 77, layer: level, CGRect(x: 0, y: 0, width: 1512, height: 982)),
        ]
        #expect(!OverlayLayout.dockShown(on: main, primaryHeight: 982, windows: others, dockPIDs: dock))
        // Écran secondaire sous le principal : en coordonnées CoreGraphics (y vers le bas), il commence à y = 982.
        let lower = NSRect(x: -200, y: -1080, width: 1920, height: 1080)
        let dockBelow = [window(pid: 640, layer: level, CGRect(x: -200, y: 982, width: 1920, height: 1080))]
        #expect(OverlayLayout.dockShown(on: lower, primaryHeight: 982, windows: dockBelow, dockPIDs: dock))
        #expect(!OverlayLayout.dockShown(on: main, primaryHeight: 982, windows: dockBelow, dockPIDs: dock))
    }

    @Test func overlayMorphsBetweenStatesOnceShownButIsBornInItsState() async throws {
        _ = NSApplication.shared
        let f = try Fixture()
        defer { f.dispose() }
        let overlay = f.model.overlay
        overlay.displaysPanel = false
        overlay.install(model: f.model)
        let coordinator = f.model.coordinator
        // Sonde : la transaction de chaque changement de mode, telle que la vue la reçoit.
        let log = TransactionLog()
        let probe = NSHostingView(rootView: ModeProbe(state: overlay.state, log: log))
        probe.frame = NSRect(x: 0, y: 0, width: 40, height: 20)
        func settle() async throws {
            // La vue hôte et l'observation de la phase avancent pendant que le test attend, comme dans l'app.
            try await Task.sleep(nanoseconds: 40_000_000)
            probe.layoutSubtreeIfNeeded()
        }
        try await settle()
        // Dictée précédente terminée en mains libres : la nouvelle bulle naît directement en maintien.
        overlay.state.mode = .handsFree
        try await settle()
        log.entries.removeAll()
        coordinator.phase = .starting
        overlay.show()
        try await settle()
        #expect(log.entries.last?.mode == .listening)
        #expect(log.entries.last?.disablesAnimations == true)
        // Chemin du coordinateur : phase puis show(), bulle déjà affichée → ressort, jamais de saut.
        let reachedByShow: [DictationPhase] = [
            .listening(.toggle),
            .finishing,
            .failure("Transcription impossible : l'audio est gardé dans l'historique"),
        ]
        for phase in reachedByShow {
            coordinator.phase = phase
            overlay.show()
            try await settle()
            let entry = try #require(log.entries.last)
            #expect(entry.mode == OverlayMode(phase))
            #expect(!entry.disablesAnimations)
            #expect(entry.animated)
        }
        // Sans show() (finalisation déclenchée par l'observation de la phase) : même ressort.
        coordinator.phase = .listening(.pushToTalk)
        try await settle()
        #expect(log.entries.last?.mode == .listening)
        #expect(log.entries.last?.animated == true)
        coordinator.phase = .idle
        overlay.hide()
        #expect(!overlay.isMonitoringMouse)
    }

    @Test func overlayHitTestConvertsScreenPointsIntoThePanel() {
        // Panneau en coordonnées écran (origine en bas à gauche), pilule en coordonnées SwiftUI (en haut à gauche).
        let panel = NSRect(x: 476, y: 68, width: 560, height: 84)
        let pill = CGRect(x: 203, y: 44, width: 154, height: 30)
        // Centre de la pilule : x = 476 + 280, y = 152 - 59.
        #expect(OverlayLayout.pill(pill, in: panel, contains: NSPoint(x: 756, y: 93)))
        // Coins intérieurs.
        #expect(OverlayLayout.pill(pill, in: panel, contains: NSPoint(x: 476 + 204, y: 152 - 45)))
        #expect(OverlayLayout.pill(pill, in: panel, contains: NSPoint(x: 476 + 356, y: 152 - 73)))
        // Zone transparente du panneau, au-dessus et sur les côtés : la souris passe à travers.
        #expect(!OverlayLayout.pill(pill, in: panel, contains: NSPoint(x: 756, y: 152 - 20)))
        #expect(!OverlayLayout.pill(pill, in: panel, contains: NSPoint(x: 476 + 100, y: 93)))
        #expect(!OverlayLayout.pill(pill, in: panel, contains: NSPoint(x: 476 + 400, y: 93)))
        // Sous la pilule (marge d'ombre) et hors du panneau.
        #expect(!OverlayLayout.pill(pill, in: panel, contains: NSPoint(x: 756, y: 70)))
        #expect(!OverlayLayout.pill(pill, in: panel, contains: NSPoint(x: 756, y: 20)))
        // Pilule absente (pas encore mesurée ou retirée) : rien ne capte la souris.
        #expect(!OverlayLayout.pill(.zero, in: panel, contains: NSPoint(x: 476, y: 152)))
        // Écran à gauche du principal : coordonnées négatives.
        let left = NSRect(x: -1200, y: 300, width: 560, height: 84)
        #expect(OverlayLayout.pill(pill, in: left, contains: NSPoint(x: -1200 + 280, y: 384 - 59)))
        #expect(!OverlayLayout.pill(pill, in: left, contains: NSPoint(x: 756, y: 93)))
    }

    @Test func overlayPanelNeverTakesFocusAndKeepsOneSize() throws {
        _ = NSApplication.shared
        let f = try Fixture()
        defer { f.dispose() }
        f.model.overlay.install(model: f.model)
        let panel = try #require(f.model.overlay.panel)
        #expect(panel.styleMask.contains(.nonactivatingPanel))
        #expect(panel.becomesKeyOnlyIfNeeded)
        #expect(!panel.canBecomeKey)
        #expect(!panel.canBecomeMain)
        #expect(panel.ignoresMouseEvents)
        #expect(panel.frame.size == OverlayLayout.panelSize)
        #expect(!panel.isVisible)
        #expect(!f.model.overlay.isMonitoringMouse)
    }

    @Test func legacySettingsKeepTheirValuesWhenNewKeysAppear() throws {
        let legacy = #"{"provider":"openai","keyCode":63,"modifierFlags":8388608,"cleanupEnabled":false}"#
        let settings = try JSONDecoder().decode(AppSettings.self, from: Data(legacy.utf8))
        #expect(settings.provider == .openAI)
        #expect(settings.keyCode == 63)
        #expect(settings.cleanupEnabled == false)
        #expect(settings.soundsEnabled)
        #expect(settings.temporaryHours == AppSettings().temporaryHours)
    }

    @Test func missingStoredKeyDoesNotOpenMicrophoneOrUseDraft() async throws {
        let f = try Fixture { $0.loadKey = { _ in nil } }
        defer { f.dispose() }
        f.model.newKeyDraft = "unsaved-fixture"
        await f.model.coordinator.begin(.pushToTalk)
        #expect(f.audio.starts == 0)
        #expect(f.microphoneRequests == 0)
        #expect(f.model.settings.settingsPane == .engines)
    }

    @Test func apiFailurePreservesAudioAndAllowsAnotherDictation() async throws {
        let f = try Fixture { $0.transcribe = { _, _ in throw URLError(.notConnectedToInternet) } }
        defer { f.dispose() }
        await f.model.coordinator.begin(.pushToTalk)
        await f.model.coordinator.end()
        let record = try #require(f.model.history.first)
        #expect(record.insertionStatus == InsertionStatus.transcriptionFailed.rawValue)
        #expect(record.finalText.isEmpty)
        let path = try #require(record.audioPath)
        #expect(FileManager.default.fileExists(atPath: path))
        #expect(f.inserted == 0)
        f.model.coordinator.cancel()
        #expect(f.model.coordinator.phase == .idle)
        #expect(FileManager.default.fileExists(atPath: path))
        await f.model.coordinator.begin(.toggle)
        #expect(f.model.coordinator.isListening)
        #expect(f.audio.starts == 2)
    }

    @Test func insertionFailureCanRestartWithoutDeletingPreviousAudio() async throws {
        let f = try Fixture { $0.insert = { _, _, _, _ in .failed } }
        defer { f.dispose() }
        await f.model.coordinator.begin(.pushToTalk)
        await f.model.coordinator.end()
        let path = try #require(f.model.history.first?.audioPath)
        await f.model.coordinator.begin(.toggle)
        #expect(f.model.coordinator.isListening)
        #expect(FileManager.default.fileExists(atPath: path))
    }

    @Test func editingTheKeyDuringVerificationNeverSavesTheOldValue() async throws {
        let started = AsyncResult<Void>()
        let response = AsyncResult<Int>()
        var saved: [String] = []
        let f = try Fixture {
            $0.validateKey = { _ in started.resolve(.success(())); return try await response.value() }
            $0.saveKey = { account, _ in saved.append(account); return true }
        }
        defer { f.dispose() }
        f.model.newKeyAccount = "openai"
        f.model.newKeyDraft = "fixture-secret"
        let task = Task { await f.model.addKey() }
        try await started.value()
        f.model.newKeyDraft = "fixture-secret-edited"
        response.resolve(.success(200))
        #expect(await !task.value)
        #expect(saved.isEmpty)
        #expect(f.model.newKeyDraft == "fixture-secret-edited")
        #expect(!f.model.addingKey)
    }

    @Test func refusedOrUnverifiedKeysAreNeverSaved() async throws {
        var saved = 0
        var status = 401
        var offline = false
        let f = try Fixture {
            $0.validateKey = { _ in if offline { throw URLError(.notConnectedToInternet) }; return status }
            $0.saveKey = { _, _ in saved += 1; return true }
        }
        defer { f.dispose() }
        f.model.newKeyAccount = "openai"
        f.model.newKeyDraft = "fixture-secret"
        #expect(await !f.model.addKey())
        #expect(f.model.keysMessage == "Clé refusée par OpenAI (HTTP 401).")
        status = 500
        #expect(await !f.model.addKey())
        #expect(f.model.keysMessage?.contains("HTTP 500") == true)
        offline = true
        #expect(await !f.model.addKey())
        #expect(f.model.keysMessage?.hasPrefix("Réseau indisponible") == true)
        #expect(saved == 0)
        #expect(f.model.newKeyDraft == "fixture-secret")
    }

    /// Relance après une mise à jour : la bulle le dit, aucune fenêtre ne s'ouvre.
    @Test func theRelaunchedVersionOnlySpeaksThroughTheBubble() throws {
        let f = try Fixture()
        defer { f.dispose() }
        var opened: [Destination] = []
        f.model.onOpen = { opened.append($0) }
        f.model.announceUpdated(installed: "1.0.1")
        #expect(f.model.coordinator.notice == "Wispad 1.0.1 est installé")
        #expect(opened.isEmpty && f.model.updateSheet == nil)
    }

    @Test func missingKeyRereadsTheVaultOnceBeforeGivingUp() async throws {
        var refreshes = 0
        var vault: [String: String] = [:]
        let f = try Fixture {
            $0.loadKey = { vault[$0] }
            $0.refreshKeys = { refreshes += 1; vault["xai"] = "fixture-from-vault"; return true }
        }
        defer { f.dispose() }
        await f.model.coordinator.begin(.pushToTalk)
        #expect(refreshes == 1)
        #expect(f.model.coordinator.isListening)
    }

    @Test func unreachableVaultIsReported() async throws {
        let f = try Fixture {
            $0.keyStore = .vault
            $0.loadKey = { _ in nil }
            $0.refreshKeys = { false }
        }
        defer { f.dispose() }
        await f.model.coordinator.begin(.pushToTalk)
        #expect(f.audio.starts == 0)
        #expect(f.model.statusBanner?.contains("injoignable") == true)
    }

    /// 31 octobre (0.7.4) : juste après une mise à jour, le coffre lu par SSH sur le réseau local est resté muet
    /// une vingtaine de secondes. Le premier appui disait « coffre injoignable », les suivants ouvraient le micro
    /// 13 à 18 s plus tard. Pendant la toute première lecture, le micro écoute sans attendre les clés.
    @Test func keysStillArrivingAtLaunchDoNotHoldTheMicrophone() async throws {
        let gate = AsyncResult<Bool>()
        var vault: [String: String] = [:]
        let f = try Fixture {
            $0.keyStore = .vault
            $0.loadKey = { vault[$0] }
            $0.refreshKeys = { let answered = (try? await gate.value()) ?? false; vault["xai"] = "fixture-from-vault"; return answered }
        }
        defer {
            gate.resolve(.success(true))
            f.dispose()
        }
        let launch = Task { await f.model.refreshKeys() }
        #expect(await waitFor { f.model.keysArriving })
        let coordinator = f.model.coordinator
        coordinator.enqueue { await coordinator.begin(.pushToTalk) }
        #expect(await waitFor { coordinator.isListening && f.audio.starts == 1 })
        #expect(f.model.statusBanner == nil)
        gate.resolve(.success(true))
        await launch.value
        await coordinator.end()
        #expect(await waitFor { f.inserted == 1 })
        #expect(f.model.statusBanner == nil)
    }

    /// Écoute finie avant l'arrivée des clés : le fichier est transcrit dès qu'elles arrivent.
    @Test func dictationReleasedBeforeTheKeysIsTranscribedWhenTheyArrive() async throws {
        let gate = AsyncResult<Bool>()
        var vault: [String: String] = [:]
        let f = try Fixture {
            $0.keyStore = .vault
            $0.loadKey = { vault[$0] }
            $0.refreshKeys = { let answered = (try? await gate.value()) ?? false; vault["xai"] = "fixture-from-vault"; return answered }
        }
        defer {
            gate.resolve(.success(true))
            f.dispose()
        }
        let launch = Task { await f.model.refreshKeys() }
        #expect(await waitFor { f.model.keysArriving })
        let coordinator = f.model.coordinator
        coordinator.enqueue { await coordinator.begin(.pushToTalk) }
        #expect(await waitFor { coordinator.isListening })
        coordinator.enqueue { await coordinator.end() }
        #expect(await waitFor { !coordinator.isListening })
        #expect(f.inserted == 0 && f.transcriptions == 0)
        gate.resolve(.success(true))
        await launch.value
        #expect(await waitFor { f.inserted == 1 })
        #expect(f.transcriptions == 1)
    }

    /// Clés jamais arrivées : la dictée s'arrête, le dit, et rien n'est envoyé ni collé.
    @Test func keysThatNeverArriveStopTheDictation() async throws {
        let gate = AsyncResult<Bool>()
        let f = try Fixture {
            $0.keyStore = .vault
            $0.loadKey = { _ in nil }
            $0.refreshKeys = { (try? await gate.value()) ?? false }
        }
        defer {
            gate.resolve(.success(false))
            f.dispose()
        }
        let launch = Task { await f.model.refreshKeys() }
        #expect(await waitFor { f.model.keysArriving })
        let coordinator = f.model.coordinator
        coordinator.enqueue { await coordinator.begin(.pushToTalk) }
        #expect(await waitFor { coordinator.isListening })
        gate.resolve(.success(false))
        await launch.value
        #expect(await waitFor { f.model.statusBanner?.contains("injoignable") == true })
        #expect(await waitFor { !coordinator.isListening && !f.audio.isRunning })
        #expect(f.inserted == 0 && f.transcriptions == 0)
    }

    @Test func vaultThatNeverAnswersDoesNotHoldTheShortcut() async throws {
        let never = AsyncResult<Bool>()
        var refreshes = 0
        let f = try Fixture {
            $0.keyStore = .vault
            $0.loadKey = { _ in nil }
            $0.refreshKeys = { refreshes += 1; return (try? await never.value()) ?? false }
        }
        defer {
            never.resolve(.success(false))
            f.dispose()
        }
        f.model.keyRefreshLimit = 0.05
        // Clés déjà lues une fois depuis le lancement : le coffre a cessé de répondre depuis.
        f.model.keysLoadedAt = Date()
        let coordinator = f.model.coordinator
        coordinator.enqueue { await coordinator.begin(.pushToTalk) }
        // Le coffre ne répond pas : la dictée le dit au lieu de l'attendre sans fin, sans ouvrir le micro.
        let told = await waitFor { f.model.statusBanner?.contains("injoignable") == true }
        #expect(told)
        #expect(f.microphoneRequests == 0 && f.audio.starts == 0)
        #expect(f.model.settings.settingsPane == .engines)
        // Le raccourci reste libre : l'appui suivant répond aussi, sans relancer une lecture du coffre.
        f.model.statusBanner = nil
        coordinator.enqueue { await coordinator.begin(.pushToTalk) }
        let again = await waitFor { f.model.statusBanner?.contains("injoignable") == true }
        #expect(again)
        #expect(refreshes == 1)
    }

    @Test func storeFailureKeepsDraftAndReportsFailure() async throws {
        let f = try Fixture {
            $0.validateKey = { _ in 200 }
            $0.saveKey = { _, _ in false }
        }
        defer { f.dispose() }
        f.model.newKeyAccount = "openai"
        f.model.newKeyDraft = "fixture-secret"
        #expect(await !f.model.addKey())
        #expect(f.model.newKeyDraft == "fixture-secret")
        #expect(f.model.keysMessage?.contains("Impossible") == true)
    }

    @Test func vaultKeysCannotBeDeletedFromTheApp() async throws {
        var deletions = 0
        let f = try Fixture {
            $0.keyStore = .vault
            $0.deleteKey = { _ in deletions += 1; return true }
        }
        defer { f.dispose() }
        await f.model.removeKey("xai")
        #expect(deletions == 0)
        #expect(f.model.keysMessage == "Impossible de retirer la clé.")
    }

    /// Clé collée : son fournisseur est reconnu à sa forme, elle est vérifiée chez lui seul, puis enregistrée active.
    @Test func addedKeyFindsItsProviderAndIsCheckedThereOnly() async throws {
        var checked: [String] = []
        var stored: [String: String] = [:]
        let f = try Fixture {
            $0.loadKey = { stored[$0] }
            $0.validateKey = { request in checked.append(request.url!.absoluteString); return 200 }
            $0.saveKey = { account, value in stored[account] = value; return true }
        }
        defer { f.dispose() }
        let deepSeek = "sk-" + String(repeating: "0f", count: 16)
        f.model.setKeyEnabled("deepseek", false)
        f.model.newKeyDraft = "  Bearer \(deepSeek) "
        #expect(await f.model.addKey())
        #expect(checked == ["https://api.deepseek.com/models"])
        #expect(stored == ["deepseek": deepSeek])
        // Une clé ajoutée est active, même si ce compte avait été coupé.
        #expect(f.model.isKeyEnabled("deepseek"))
        #expect(f.model.hasKey(account: "deepseek"))
        #expect(f.model.newKeyDraft.isEmpty)
        #expect(f.model.keysMessage?.hasPrefix("Clé DeepSeek ajoutée") == true)
        #expect(f.model.maskedKey("deepseek") == "sk-••••0f0f")
    }

    /// Clé xAI refusée comme clé d'API : essayée comme clé de gestion, toujours chez xAI.
    @Test func xaiKeyIsTriedAsAManagementKeyAtXAIOnly() async throws {
        var checked: [String] = []
        var saved: [String] = []
        let f = try Fixture {
            $0.validateKey = { request in
                let url = request.url!.absoluteString
                checked.append(url)
                return url.contains("management-api.x.ai") ? 200 : 401
            }
            $0.saveKey = { account, _ in saved.append(account); return true }
        }
        defer { f.dispose() }
        f.model.newKeyDraft = "xai-" + String(repeating: "m", count: 60)
        #expect(await f.model.addKey())
        #expect(checked == ["https://api.x.ai/v1/models", "https://management-api.x.ai/auth/management-keys/validation"])
        #expect(saved == ["xai-management"])
        #expect(f.model.keysMessage?.hasPrefix("Clé xAI (gestion) ajoutée") == true)
    }

    /// Clé refusée, service non pris en charge ou forme inconnue sans choix : rien n'est envoyé ailleurs ni enregistré.
    @Test func unrecognizedOrRefusedKeysAreNeverSavedOrSentElsewhere() async throws {
        var checked: [String] = []
        var saved: [String] = []
        var status = 401
        let f = try Fixture {
            $0.validateKey = { request in checked.append(request.url!.absoluteString); return status }
            $0.saveKey = { account, _ in saved.append(account); return true }
        }
        defer { f.dispose() }
        f.model.newKeyDraft = "sk-proj-" + String(repeating: "r", count: 60)
        #expect(await !f.model.addKey())
        #expect(f.model.keysMessage == "Clé refusée par OpenAI (HTTP 401).")
        #expect(checked == ["https://api.openai.com/v1/models"])

        checked = []
        f.model.newKeyDraft = "sk-ant-" + String(repeating: "a", count: 60)
        #expect(await !f.model.addKey())
        #expect(f.model.keysMessage == "Clé refusée par Anthropic (HTTP 401).")
        #expect(checked == ["https://api.anthropic.com/v1/models"])

        checked = []
        f.model.newKeyDraft = "AIza" + String(repeating: "a", count: 35)
        #expect(await !f.model.addKey())
        #expect(f.model.keysMessage == "Clé Google : Wispad ne s'en sert pas.")

        f.model.newKeyDraft = "ts" + String(repeating: "t", count: 40)
        #expect(await !f.model.addKey())
        #expect(f.model.keysMessage == "Fournisseur non reconnu : choisis-le dans la liste.")
        #expect(checked.isEmpty)
        #expect(saved.isEmpty)

        // Fournisseur choisi à la main : vérifiée chez lui seul.
        status = 200
        f.model.newKeyAccount = "groq"
        #expect(await f.model.addKey())
        #expect(checked == ["https://api.groq.com/openai/v1/models"])
        #expect(saved == ["groq"])
        #expect(f.model.newKeyAccount == nil)
    }

    /// Clé coupée : gardée et affichée masquée, mais aucun appel ne s'en sert ; la dictée le dit sans relire le coffre.
    @Test func disabledKeyIsKeptButNeverUsed() async throws {
        var refreshes = 0
        let f = try Fixture { $0.refreshKeys = { refreshes += 1; return true } }
        defer { f.dispose() }
        f.model.setKeyEnabled("deepseek", false)
        #expect(f.model.hasStoredKey(account: "deepseek"))
        #expect(!f.model.hasKey(account: "deepseek"))
        let request = f.model.speechRequest(context: nil)
        #expect(request.cleanupKey == nil)
        #expect(request.apiKey == "fixture-xai")
        #expect(TextCleaner.services(request).first?.provider == "OpenAI")

        f.model.setKeyEnabled("xai", false)
        #expect(f.model.voiceFallback(for: f.model.speechRequest(context: nil)) != nil)
        await f.model.coordinator.begin(.pushToTalk)
        #expect(f.audio.starts == 0)
        #expect(refreshes == 0)
        #expect(f.model.statusBanner == "Ta clé xAI est coupée dans Réglages › Moteurs.")
        #expect(f.model.settings.settingsPane == .engines)

        f.model.setKeyEnabled("xai", true)
        #expect(f.model.speechRequest(context: nil).apiKey == "fixture-xai")
    }

    /// Modèle de correction choisi dans Moteurs : il part avec la clé de son fournisseur ; clé coupée, la
    /// correction redevient automatique.
    @Test func chosenCleanupModelTravelsWithItsKey() throws {
        let f = try Fixture()
        defer { f.dispose() }
        #expect(f.model.speechRequest(context: nil).chosenCleanupKey == nil)
        f.model.settings.cleanupChoice = .grok
        let request = f.model.speechRequest(context: nil)
        #expect(request.cleanupChoice == .grok)
        #expect(request.chosenCleanupKey == "fixture-xai")
        #expect(TextCleaner.plan(request).steps.first == "xAI grok-4.7")
        #expect(TextCleaner.services(f.model.speechRequest(context: nil)).first?.provider == "xAI")

        f.model.settings.cleanupChoice = .openAILuna
        #expect(f.model.speechRequest(context: nil).chosenCleanupKey == "fixture-openai")
        f.model.setKeyEnabled("openai", false)
        #expect(f.model.speechRequest(context: nil).chosenCleanupKey == nil)
        #expect(TextCleaner.services(f.model.speechRequest(context: nil)).first?.provider == "DeepSeek")
    }

    /// Relais pas encore choisis : à la lecture des clés, le plus rapide des services possibles devient le choix enregistré.
    /// Ensuite, une clé coupée ne le remplace plus : le relais manque, et seul un choix à la main le change.
    @Test func relaysAreSettledOnceThenOnlyChangedByHand() async throws {
        let f = try Fixture()
        defer { f.dispose() }
        await f.model.refreshKeys()
        #expect(f.model.settings.voiceRelay == "gpt-live-transcribe")
        #expect(f.model.settings.cleanupRelay == .claudeHaiku)

        f.model.setKeyEnabled("openai", false)
        f.model.setKeyEnabled("anthropic", false)
        await f.model.refreshKeys()
        #expect(f.model.settings.cleanupRelay == .claudeHaiku)
        #expect(TextCleaner.plan(f.model.speechRequest(context: nil)).steps == ["DeepSeek deepseek-flash"])
        #expect(f.model.voiceFallback(for: f.model.speechRequest(context: nil)) == nil)

        f.model.settings.cleanupRelay = .grok
        #expect(TextCleaner.plan(f.model.speechRequest(context: nil)).steps == ["DeepSeek deepseek-flash", "xAI grok-4.7"])

        f.model.settings.voiceRelay = AppSettings.voiceRelayOff
        f.model.setKeyEnabled("openai", true)
        #expect(f.model.settings.voiceRelay == AppSettings.voiceRelayOff)
        #expect(f.model.voiceFallback(for: f.model.speechRequest(context: nil)) == nil)
    }

    /// Une clé gratuite corrige seule ; à côté d'une autre clé, elle devient le relais.
    @Test func aFreeKeyCorrectsAloneThenServesAsRelay() async throws {
        var stored = [CleanupModel.groqAccount: "fixture-groq"]
        let f = try Fixture { $0.loadKey = { stored[$0] } }
        defer { f.dispose() }
        await f.model.refreshKeys()
        #expect(TextCleaner.plan(f.model.speechRequest(context: nil)).steps == ["Groq \(CleanupModel.groqOSS)"])
        stored[ProviderID.xai.rawValue] = "fixture-xai"
        await f.model.refreshKeys()
        #expect(f.model.settings.cleanupRelay == .groqOSS)
        #expect(TextCleaner.services(f.model.speechRequest(context: nil)).map(\.provider) == ["xAI", "Groq"])
    }

    /// Changer de fournisseur de voix pour celui du relais : l'ancien principal devient le relais.
    @Test func switchingToTheRelayProviderSwapsTheRelay() async throws {
        let f = try Fixture()
        defer { f.dispose() }
        await f.model.refreshKeys()
        f.model.settings.xaiModel = "grok-voice-transcribe-1.0"
        f.model.selectProvider(.openAI)
        #expect(f.model.settings.voiceRelay == "grok-voice-transcribe-1.0")
        let fallback = f.model.voiceFallback(for: f.model.speechRequest(context: nil))
        #expect(fallback?.provider == .xai)
        #expect(fallback?.liveModel == "grok-voice-transcribe-1.0")
    }

    /// Supprimer une clé coupée ne la laisse pas coupée : une prochaine clé de ce compte sert tout de suite.
    @Test func deletingAKeyForgetsThatItWasDisabled() async throws {
        var deleted: [String] = []
        let f = try Fixture {
            $0.keyStore = .file
            $0.deleteKey = { account in deleted.append(account); return true }
        }
        defer { f.dispose() }
        f.model.setKeyEnabled("openai", false)
        await f.model.removeKey("openai")
        #expect(deleted == ["openai"])
        #expect(f.model.isKeyEnabled("openai"))
        #expect(f.model.keysMessage == "Clé OpenAI supprimée de ce Mac.")
    }

    @Test func customersAreToldToAddTheirKey() async throws {
        let f = try Fixture {
            $0.keyStore = .file
            $0.loadKey = { _ in nil }
        }
        defer { f.dispose() }
        await f.model.coordinator.begin(.pushToTalk)
        #expect(f.audio.starts == 0)
        #expect(f.model.statusBanner == "Ajoute ta clé xAI dans Réglages › Moteurs.")
    }

    @Test func dictationKeepsOriginalProviderAndKeyThroughFinalization() async throws {
        var requests: [SpeechRequest] = []
        let f = try Fixture {
            $0.transcribe = { _, request in requests.append(request); return "Phrase." }
            $0.clean = { text, _, request, _ in requests.append(request); return CleanupOutcome(text: text) }
        }
        defer { f.dispose() }
        await f.model.coordinator.begin(.toggle)
        f.model.selectProvider(.openAI)
        await f.model.coordinator.end()
        #expect(requests.count == 2)
        #expect(requests.allSatisfy { $0.provider == .xai && $0.apiKey == "fixture-xai" })
        #expect(f.model.history.first?.provider == "xai")
    }

    @Test func cancellingPendingPermissionNeverStartsCapture() async throws {
        let started = AsyncResult<Void>()
        let permission = AsyncResult<Bool>()
        let f = try Fixture {
            $0.requestMicrophone = { started.resolve(.success(())); return (try? await permission.value()) ?? false }
        }
        defer { f.dispose() }
        let begin = Task { await f.model.coordinator.begin(.toggle) }
        try await started.value()
        f.model.coordinator.cancel()
        permission.resolve(.success(true))
        await begin.value
        #expect(f.audio.starts == 0)
        #expect(f.model.coordinator.phase == .idle)
    }

    @Test func cancellingTranscriptionDoesNotInsertOrResurrectFailure() async throws {
        let started = AsyncResult<Void>()
        let response = AsyncResult<String>()
        let f = try Fixture {
            $0.transcribe = { _, _ in started.resolve(.success(())); return try await response.value() }
        }
        defer { f.dispose() }
        await f.model.coordinator.begin(.toggle)
        let path = try #require(f.audio.url?.path)
        let end = Task { await f.model.coordinator.end() }
        try await started.value()
        f.model.coordinator.cancel()
        response.resolve(.success("Phrase tardive."))
        await end.value
        #expect(f.inserted == 0)
        #expect(f.model.history.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: path))
        #expect(f.model.coordinator.phase == .idle)
    }

    @Test func retryUpdatesHistoryWithoutPastingIntoTheApp() async throws {
        let f = try Fixture()
        defer { f.dispose() }
        let audio = f.directory.appendingPathComponent("retry.wav")
        try Data([0, 0]).write(to: audio)
        let record = DictationRecord(finalText: "", rawText: "", durationSeconds: 1, wordCount: 0, provider: "xai", model: "fixture", insertionStatus: InsertionStatus.transcriptionFailed.rawValue, audioPath: audio.path)
        try f.model.store.insert(record)
        f.model.reload()
        await f.model.coordinator.retranscribe(record)
        #expect(f.model.history.first?.finalText == "Phrase de test.")
        #expect(f.model.history.first?.insertionStatus == InsertionStatus.pending.rawValue)
        #expect(f.inserted == 0)
        #expect(f.model.coordinator.phase == .idle)
    }

    @Test func successfulInsertionStoresTextAndHonorsImmediateAudioDeletion() async throws {
        let f = try Fixture()
        defer { f.dispose() }
        f.model.settings.retention = .deleteOnSuccess
        await f.model.coordinator.begin(.pushToTalk)
        let path = try #require(f.audio.url?.path)
        await f.model.coordinator.end()
        #expect(f.inserted == 1)
        #expect(f.model.history.first?.finalText == "Phrase de test.")
        #expect(f.model.history.first?.insertionStatus == InsertionStatus.inserted.rawValue)
        #expect(f.model.history.first?.audioPath == nil)
        #expect(!FileManager.default.fileExists(atPath: path))
        #expect(f.model.coordinator.phase == .idle)
    }

    @Test func cancellingDuringInsertionKeepsSavedTextAndAudio() async throws {
        let started = AsyncResult<Void>()
        let proceed = AsyncResult<Void>()
        var wrote = false
        let f = try Fixture {
            $0.insert = { _, _, allowed, _ in
                started.resolve(.success(()))
                try? await proceed.value()
                guard allowed() else { return .cancelled }
                wrote = true
                return .inserted
            }
        }
        defer { f.dispose() }
        await f.model.coordinator.begin(.toggle)
        let end = Task { await f.model.coordinator.end() }
        try await started.value()
        f.model.coordinator.cancel()
        proceed.resolve(.success(()))
        await end.value
        #expect(!wrote)
        let record = try #require(f.model.history.first)
        #expect(record.finalText == "Phrase de test.")
        #expect(record.insertionStatus == InsertionStatus.cancelled.rawValue)
        #expect(FileManager.default.fileExists(atPath: try #require(record.audioPath)))
        #expect(f.model.coordinator.phase == .idle)
    }

    @Test func retryCancellationKeepsOriginalRecordingAndBlocksOverlappingCapture() async throws {
        let started = AsyncResult<Void>()
        let result = AsyncResult<String>()
        let f = try Fixture {
            $0.transcribe = { _, _ in started.resolve(.success(())); return try await result.value() }
        }
        defer { f.dispose() }
        let audio = f.directory.appendingPathComponent("retry.wav")
        try Data([0, 0]).write(to: audio)
        let record = DictationRecord(finalText: "original", rawText: "original", durationSeconds: 1, wordCount: 1, provider: "xai", model: "fixture", insertionStatus: InsertionStatus.failed.rawValue, audioPath: audio.path)
        try f.model.store.insert(record)
        f.model.reload()
        let retry = Task { await f.model.coordinator.retranscribe(record) }
        try await started.value()
        await f.model.coordinator.begin(.toggle)
        #expect(f.audio.starts == 0)
        f.model.coordinator.cancel()
        result.resolve(.success("late"))
        await retry.value
        #expect(f.model.history.first?.finalText == "original")
        #expect(FileManager.default.fileExists(atPath: audio.path))
        #expect(f.model.coordinator.phase == .idle)
    }

    @Test func deniedMicrophoneReturnsToIdleWithoutRecording() async throws {
        let f = try Fixture { $0.requestMicrophone = { false } }
        defer { f.dispose() }
        await f.model.coordinator.begin(.pushToTalk)
        #expect(f.audio.starts == 0)
        #expect(f.model.coordinator.phase == .idle)
        #expect(f.model.settings.settingsPane == .permissions)
    }

    @Test func newDictationStartsWhileThePreviousOneIsStillFinishing() async throws {
        let gate = AsyncResult<Void>()
        var calls = 0
        let f = try Fixture {
            $0.makeCapture = { FakeAudio() }
            $0.transcribe = { _, _ in
                calls += 1
                if calls == 1 {
                    try? await gate.value()
                    return "Première phrase."
                }
                return "Deuxième phrase."
            }
        }
        defer { f.dispose() }
        f.model.overlay.displaysPanel = false
        let coordinator = f.model.coordinator
        await coordinator.begin(.pushToTalk)
        let first = try #require(coordinator.endCapture())
        // La première dictée se termine encore : la suivante commence tout de suite.
        await coordinator.begin(.pushToTalk)
        #expect(coordinator.isListening)
        #expect(coordinator.finishingCount == 1)
        let second = try #require(coordinator.endCapture())
        #expect(coordinator.phase == .finishing)
        // La seconde est prête avant la première, mais attend son tour pour être collée.
        try await Task.sleep(nanoseconds: 100_000_000)
        #expect(f.insertedTexts.isEmpty)
        gate.resolve(.success(()))
        await first.value
        await second.value
        #expect(f.insertedTexts == ["Première phrase.", "Deuxième phrase."])
        #expect(f.model.history.map(\.finalText) == ["Deuxième phrase.", "Première phrase."])
        #expect(coordinator.phase == .idle)
    }

    /// Raccourci repris aussitôt pour une dictée plus longue que l'attente des touches tenues : avec fn, le premier texte
    /// se colle pendant qu'on parle ; avec ⌥ Espace, il attend, sans carte ni copie, et passe avant le second.
    @Test(arguments: [true, false])
    func holdingTheShortcutAgainNeverLosesThePreviousText(function: Bool) async throws {
        var down = false
        var pasted: [String] = []
        var copied: [String] = []
        var texts = ["Première phrase.", "Deuxième phrase."]
        let f = try Fixture {
            $0.makeCapture = { FakeAudio() }
            $0.transcribe = { _, _ in texts.removeFirst() }
            $0.copyText = { copied.append($0) }
            $0.insert = { text, context, _, _ in
                let held = await TextInserter.waitForModifierRelease(
                    limit: 0.1, flags: { !down ? [] : function ? .maskSecondaryFn : .maskAlternate },
                    shortcut: { DictationShortcut(keyCode: function ? ChordMatcher.functionKeyCode : 49, isHeld: down) })
                context.heldModifiers = held
                guard held == 0 else { return .failed }
                pasted.append(text)
                return .inserted
            }
        }
        defer { f.dispose() }
        f.model.overlay.displaysPanel = false
        let coordinator = f.model.coordinator
        await coordinator.begin(.pushToTalk)
        let first = try #require(coordinator.endCapture())
        down = true
        await coordinator.begin(.pushToTalk)
        if function { await first.value } else { try await Task.sleep(nanoseconds: 400_000_000) }
        #expect(coordinator.isListening)
        #expect(pasted == (function ? ["Première phrase."] : []))
        #expect(coordinator.failureText == nil)
        down = false
        let second = try #require(coordinator.endCapture())
        await first.value
        await second.value
        #expect(pasted == ["Première phrase.", "Deuxième phrase."])
        #expect(copied.isEmpty)
        #expect(coordinator.phase == .idle)
    }

    /// Le champ où écrire se lit dès l'arrêt, pendant la correction : le texte prêt n'attend plus ces questions à l'app.
    @Test func theFieldIsReadWhileTheTextIsBeingCorrected() async throws {
        let board = NSPasteboard(name: .init("wispad-lecture-" + UUID().uuidString))
        defer { board.releaseGlobally() }
        let corrected = AsyncResult<Void>()
        var reads = 0
        var system = InsertionSystem()
        system.trusted = { true }
        system.frontmostPID = { 4242 }
        system.keyboardPID = { nil }
        system.bundleID = { _ in "test.editeur" }
        system.clipboard = ClipboardKeeper(board)
        system.read = { _ in reads += 1; return InsertionField(role: "AXTextArea", hasTextCursor: true) }
        let f = try Fixture {
            $0.captureContext = {
                let context = DictationContext()
                context.pid = 4242
                context.preparation = InsertionPreparation(system: system)
                return (context, Task { nil })
            }
            $0.clean = { text, _, _, _ in
                try? await corrected.value()
                return CleanupOutcome(text: text)
            }
        }
        defer { corrected.resolve(.success(())); f.dispose() }
        f.model.overlay.displaysPanel = false
        await f.model.coordinator.begin(.pushToTalk)
        #expect(reads == 0)
        let task = try #require(f.model.coordinator.endCapture())
        #expect(await waitFor { reads == 1 })
        #expect(f.inserted == 0)
        corrected.resolve(.success(()))
        await task.value
        #expect(f.inserted == 1)
    }

    @Test(arguments: [InsertionStatus.inserted, .pasteSent, .noTarget, .failed])
    func sentPasteHidesLoadingBeforeConfirmationAndKeepsFailureRecovery(status: InsertionStatus) async throws {
        let sent = AsyncResult<Void>()
        let confirm = AsyncResult<Void>()
        let f = try Fixture {
            $0.insert = { _, _, _, didSend in
                didSend()
                sent.resolve(.success(()))
                try? await confirm.value()
                return status
            }
        }
        defer { confirm.resolve(.success(())); f.dispose() }
        f.model.overlay.displaysPanel = false
        f.model.overlay.install(model: f.model)
        await f.model.coordinator.begin(.toggle)
        let task = try #require(f.model.coordinator.endCapture())
        try await sent.value()
        // Le presse-papiers reste réservé, mais le spectre ne fait plus patienter l'utilisateur.
        #expect(f.model.coordinator.finishingCount == 1)
        #expect(!f.model.overlay.state.presented)
        #expect(f.watches.isEmpty)
        // Échap ne transforme pas un texte déjà envoyé en dictée annulée.
        f.model.coordinator.cancel()
        try await Task.sleep(nanoseconds: 60_000_000)
        confirm.resolve(.success(()))
        await task.value
        if status.delivered {
            // Champ illisible : collage envoyé sans carte ; l'apprentissage attend un texte vu dans le champ.
            #expect(f.model.coordinator.phase == .idle)
            #expect(f.watches.count == (status == .inserted ? 1 : 0))
        } else {
            #expect(f.model.coordinator.failureText == "Phrase de test.")
            #expect(f.model.overlay.state.presented)
        }
        let trace = try #require(try f.model.store.recentTraces(limit: 1).first)
        #expect(try #require(trace.timings.confirmationMs) >= 50)
        #expect(try #require(trace.timings.pasteSentAfterReleaseMs) < #require(trace.timings.afterReleaseMs))
    }

    @Test func aSentPasteDoesNotHideTheNextDictationOrReleaseTheClipboardEarly() async throws {
        let sent = AsyncResult<Void>()
        let confirm = AsyncResult<Void>()
        var insertions = 0
        let f = try Fixture {
            $0.makeCapture = { FakeAudio() }
            $0.insert = { _, _, _, didSend in
                insertions += 1
                didSend()
                if insertions == 1 {
                    sent.resolve(.success(()))
                    try? await confirm.value()
                }
                return .pasteSent
            }
        }
        defer { confirm.resolve(.success(())); f.dispose() }
        f.model.overlay.displaysPanel = false
        f.model.overlay.install(model: f.model)
        await f.model.coordinator.begin(.toggle)
        let first = try #require(f.model.coordinator.endCapture())
        try await sent.value()
        await f.model.coordinator.begin(.toggle)
        #expect(f.model.coordinator.isListening)
        #expect(f.model.overlay.state.presented)
        let second = try #require(f.model.coordinator.endCapture())
        try await Task.sleep(nanoseconds: 60_000_000)
        #expect(insertions == 1)
        #expect(f.model.overlay.state.presented)
        confirm.resolve(.success(()))
        await first.value
        await second.value
        #expect(insertions == 2)
        // Deux collages envoyés dans un champ illisible : aucune carte ne reste à l'écran.
        #expect(f.model.coordinator.phase == .idle)
        #expect(f.model.coordinator.failureText == nil)
    }

    /// Délai mural : sur une machine de CI chargée, un essai isolé a dépassé la seconde (1,5 s) sans que le micro
    /// attende le champ. Le meilleur de trois essais doit rester sous la seconde : une vraie attente du champ les
    /// ralentirait tous.
    @Test func slowAppContextDoesNotDelayTheMicrophone() async throws {
        var best = Double.infinity
        for _ in 0..<3 where best >= 1 {
            best = min(best, try await microphoneOpeningWithSlowAppContext())
        }
        #expect(best < 1)
    }

    /// Une dictée dont le champ actif tarde à se lire : délai d'ouverture du micro, en secondes.
    private func microphoneOpeningWithSlowAppContext() async throws -> Double {
        let field = AsyncResult<Void>()
        var nearby: String?
        let f = try Fixture {
            $0.captureContext = {
                let context = DictationContext()
                context.pid = 4242
                return (context, Task {
                    try? await field.value()
                    var snapshot = FieldSnapshot(element: AXUIElementCreateApplication(getpid()))
                    snapshot.nearbyText = "Texte autour du curseur."
                    return snapshot
                })
            }
            $0.clean = { text, request, _, _ in
                nearby = request.nearbyText
                return CleanupOutcome(text: text)
            }
        }
        defer { f.dispose() }
        let started = Date()
        let opened = OpenedAt()
        f.audio.onStarting = { opened.date = Date() }
        await f.model.coordinator.begin(.pushToTalk)
        // Le champ actif n'est toujours pas lu : le micro est pourtant ouvert et l'écoute a commencé.
        // On date l'ouverture du micro, pas le retour de begin() : il attend encore le champ
        // (150 ms au plus), et ce délai mural, fil principal occupé, dépasse parfois une seconde.
        let micOpened = try #require(opened.date).timeIntervalSince(started)
        #expect(f.audio.starts == 1)
        #expect(f.model.coordinator.isListening)
        field.resolve(.success(()))
        await f.model.coordinator.end()
        // Lu après coup, le champ sert quand même à la correction.
        #expect(nearby == "Texte autour du curseur.")
        #expect(f.inserted == 1)
        return micOpened
    }

    /// Échap de trop, pendant l'écoute ou la transcription : l'audio reste quelques minutes. Repris, il finit comme une dictée
    /// ordinaire : transcrit, corrigé, gardé dans l'historique et collé, une seule fois.
    @Test(arguments: [false, true])
    func aCancelledDictationCanBeRecovered(whileTranscribing: Bool) async throws {
        let gate = AsyncResult<Void>()
        var audioFound: [Bool] = []
        let f = try Fixture {
            $0.makeCapture = { FakeAudio() }
            $0.transcribe = { url, _ in
                audioFound.append(FileManager.default.fileExists(atPath: url.path))
                if whileTranscribing, audioFound.count == 1 { try await gate.value() }
                return "Phrase de test."
            }
        }
        defer { gate.resolve(.success(())); f.dispose() }
        f.model.overlay.displaysPanel = false
        let coordinator = f.model.coordinator
        #expect(!coordinator.canRecoverCancelledDictation)
        await coordinator.begin(.toggle)
        if whileTranscribing {
            let task = try #require(coordinator.endCapture())
            #expect(await waitFor { audioFound.count == 1 })
            coordinator.cancel()
            gate.resolve(.success(()))
            await task.value
        } else {
            coordinator.cancel()
        }
        #expect(coordinator.canRecoverCancelledDictation)
        #expect(f.inserted == 0 && f.model.history.isEmpty)
        #expect(await coordinator.recoverCancelledDictation())
        #expect(audioFound.last == true)
        #expect(f.insertedTexts == ["Phrase de test."])
        #expect(f.model.history.map(\.insertionStatus) == [InsertionStatus.inserted.rawValue])
        #expect(coordinator.phase == .idle)
        #expect(!coordinator.canRecoverCancelledDictation)
        #expect(await !coordinator.recoverCancelledDictation())
    }

    /// Une combinaison de touches ou un appui trop court ne se gardent pas, et n'effacent pas la dictée encore récupérable.
    /// Supprimer tout l'historique l'emporte aussi.
    @Test func onlyARealDictationReplacesTheRecoverableOne() async throws {
        var last: FakeAudio?
        let f = try Fixture { $0.makeCapture = { let audio = FakeAudio(); last = audio; return audio } }
        defer { f.dispose() }
        f.model.overlay.displaysPanel = false
        let coordinator = f.model.coordinator
        await coordinator.begin(.toggle)
        coordinator.cancel()
        let first = try #require(coordinator.cancelledAudio.kept).url
        await coordinator.begin(.pushToTalk)
        coordinator.abandonCapture()
        await coordinator.begin(.toggle)
        last?.duration = 0.1
        coordinator.cancel()
        #expect(coordinator.cancelledAudio.kept?.url == first)
        await coordinator.begin(.toggle)
        coordinator.cancel()
        let second = try #require(coordinator.cancelledAudio.kept).url
        #expect(second != first && !FileManager.default.fileExists(atPath: first.path))
        f.model.deleteAllHistory()
        #expect(!coordinator.canRecoverCancelledDictation && !FileManager.default.fileExists(atPath: second.path))
    }

    /// L'audio annulé ne s'attarde pas : effacé au bout du délai, et au lancement suivant si Wispad s'est fermé avant.
    @Test func theCancelledAudioGoesAwayByItself() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("wispad-annulee-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let source = directory.appendingPathComponent("essai.wav")
        try Data(repeating: 0, count: 128).write(to: source)
        let brief = CancelledAudio(lifetime: 0.05)
        brief.keep(source, duration: 2)
        let expired = try #require(brief.kept).url
        #expect(FileManager.default.fileExists(atPath: expired.path))
        #expect(await waitFor { brief.kept == nil })
        #expect(!FileManager.default.fileExists(atPath: expired.path))
        let closed = CancelledAudio()
        closed.keep(source, duration: 2)
        let left = try #require(closed.kept).url
        CancelledAudio().forget(in: directory)
        #expect(!FileManager.default.fileExists(atPath: left.path))
        #expect(FileManager.default.fileExists(atPath: source.path))
    }

    /// Base locale en panne : le texte se colle quand même, et la bulle dit qu'il manque à l'historique. Sans champ où aller,
    /// la carte porte le seul exemplaire du texte. Annulée pendant le collage, elle ne laisse rien derrière elle.
    @Test(arguments: [InsertionStatus.inserted, .noTarget, .cancelled])
    func aFailingHistoryNeverHoldsTheText(status: InsertionStatus) async throws {
        var pasted: [String] = []
        var escape: () -> Void = {}
        let f = try Fixture {
            $0.insert = { text, _, _, _ in
                pasted.append(text)
                if status == .cancelled { escape() }
                return status
            }
        }
        defer { f.dispose() }
        f.model.overlay.displaysPanel = false
        var database: OpaquePointer?
        try #require(sqlite3_open(f.directory.appendingPathComponent(AppIdentity.databaseName).path, &database) == SQLITE_OK)
        defer { sqlite3_close(database) }
        try #require(sqlite3_exec(database, "CREATE TRIGGER refus BEFORE INSERT ON dictations BEGIN SELECT RAISE(FAIL, 'essai'); END;",
                                  nil, nil, nil) == SQLITE_OK)
        let coordinator = f.model.coordinator
        escape = { coordinator.cancel() }
        await coordinator.begin(.toggle)
        await coordinator.end()
        #expect(pasted == ["Phrase de test."])
        #expect(f.model.history.isEmpty && (f.model.statusBanner != nil) == (status != .cancelled))
        #expect(coordinator.failureText == (status == .noTarget ? "Phrase de test." : nil))
        #expect((coordinator.notice != nil) == status.delivered)
        let audio = try #require(f.audio.url)
        #expect(FileManager.default.fileExists(atPath: audio.path) == (status == .noTarget))
    }

    @Test func escapeWhileListeningLeavesThePreviousDictationFinishing() async throws {
        let gate = AsyncResult<Void>()
        let f = try Fixture {
            $0.makeCapture = { FakeAudio() }
            $0.transcribe = { _, _ in
                try? await gate.value()
                return "Phrase de test."
            }
        }
        defer { f.dispose() }
        f.model.overlay.displaysPanel = false
        let coordinator = f.model.coordinator
        await coordinator.begin(.pushToTalk)
        let first = try #require(coordinator.endCapture())
        await coordinator.begin(.toggle)
        coordinator.cancel()
        // Seule la dictée qui écoutait est abandonnée.
        #expect(coordinator.phase == .finishing)
        #expect(f.cues == [.start, .stop, .start, .cancel])
        gate.resolve(.success(()))
        await first.value
        #expect(f.insertedTexts == ["Phrase de test."])
        #expect(coordinator.phase == .idle)
    }

    @Test func failureDuringTheNextDictationWaitsForTheMicrophoneToBeFree() async throws {
        let gate = AsyncResult<Void>()
        let f = try Fixture {
            $0.makeCapture = { FakeAudio() }
            $0.transcribe = { _, _ in
                try? await gate.value()
                return "Phrase de test."
            }
            $0.insert = { _, _, _, _ in .noTarget }
        }
        defer { f.dispose() }
        f.model.overlay.displaysPanel = false
        let coordinator = f.model.coordinator
        await coordinator.begin(.pushToTalk)
        let first = try #require(coordinator.endCapture())
        await coordinator.begin(.toggle)
        gate.resolve(.success(()))
        await first.value
        // La bulle reste à l'écoute ; le message attend la fin de cette dictée.
        #expect(coordinator.phase == .listening(.toggle))
        #expect(coordinator.failureText == nil)
        coordinator.cancel()
        #expect(coordinator.phase == .failure("Pas de champ où écrire : le texte est prêt"))
        #expect(coordinator.failureText == "Phrase de test.")
    }

    @Test func cancellingEverythingStopsAllFinishingDictations() async throws {
        let gate = AsyncResult<Void>()
        let f = try Fixture {
            $0.makeCapture = { FakeAudio() }
            $0.transcribe = { _, _ in
                try? await gate.value()
                return "Phrase de test."
            }
        }
        defer { f.dispose() }
        let coordinator = f.model.coordinator
        await coordinator.begin(.pushToTalk)
        let first = try #require(coordinator.endCapture())
        await coordinator.begin(.pushToTalk)
        let second = try #require(coordinator.endCapture())
        coordinator.cancel()
        gate.resolve(.success(()))
        await first.value
        await second.value
        #expect(f.inserted == 0)
        #expect(f.model.history.isEmpty)
        #expect(coordinator.phase == .idle)
    }

    @Test func theStatusMenuFollowsTheDictationAndItsRelays() async throws {
        let f = try Fixture()
        defer { f.dispose() }
        f.model.overlay.displaysPanel = false
        func items() -> [NSMenuItem] { StatusMenu.items(model: f.model, target: nil) }
        func titles() -> [String] { items().map(\.title) }
        // Chaque entrée active appelle une méthode qui existe vraiment.
        for item in items() + items().compactMap(\.submenu).flatMap(\.items) {
            guard let action = item.action, !item.hasSubmenu else { continue }
            #expect(StatusItem.instancesRespond(to: action), "\(item.title) : \(action)")
        }
        #expect(titles().contains("Dicter") && titles().contains("Réglages…"))
        #expect(!titles().contains { $0.contains("en pause") })
        // Pendant l'écoute : terminer ou annuler.
        await f.model.coordinator.begin(.toggle)
        #expect(titles().contains("Terminer la dictée") && titles().contains("Annuler la dictée") && !titles().contains("Dicter"))
        f.model.coordinator.cancel()
        // Service en pause : le relais est dit, et on peut réessayer tout de suite.
        f.model.health.record(ServiceHealth.correction(.deepSeekCleanup), succeeded: false)
        f.model.health.record(ServiceHealth.correction(.deepSeekCleanup), succeeded: false)
        #expect(titles().contains("DeepSeek en pause : GPT-5.4 mini prend le relais"))
        #expect(titles().contains("Réessayer les services maintenant"))
        // Mot appris à tort : retiré d'un clic depuis le menu.
        f.model.learn(learnedTerms(["Seedance"]))
        let remove = try #require(items().first { $0.title == "Retirer « Seedance » du dictionnaire" })
        #expect(remove.representedObject as? String == "Seedance")
        f.model.removeTerm(named: "Seedance")
        #expect(f.model.dictionary.isEmpty)
        #expect(!titles().contains { $0.hasPrefix("Retirer") })
    }

    @Test func macSoundComesBackBeforeTheEndOrCancelCue() async throws {
        var order: [String] = []
        let f = try Fixture {
            $0.muteOutput = { _, _ in order.append("mute") }
            $0.restoreOutput = { order.append("restore") }
            $0.playCue = { cue, _ in order.append("\(cue)") }
        }
        defer { f.dispose() }
        await f.model.coordinator.begin(.toggle)
        #expect(await waitFor { order.contains("mute") })
        await f.model.coordinator.end()
        #expect(order == ["start", "mute", "restore", "stop"])
        order.removeAll()
        await f.model.coordinator.begin(.toggle)
        #expect(await waitFor { order.contains("mute") })
        f.model.coordinator.cancel()
        #expect(order == ["start", "mute", "restore", "cancel"])
    }

    /// Fin de mot encore enregistrée après le relâchement : le son du Mac ne revient qu'une fois le micro fermé, sinon
    /// il est transcrit avec la dictée.
    @Test func macSoundStaysOffWhileTheVoiceTailIsRecorded() async throws {
        var order: [String] = []
        let f = try Fixture {
            $0.muteOutput = { _, _ in order.append("mute") }
            $0.restoreOutput = { order.append("restore") }
            $0.playCue = { cue, _ in order.append("\(cue)") }
        }
        defer { f.dispose() }
        f.model.overlay.displaysPanel = false
        f.audio.needsVoiceTail = true
        await f.model.coordinator.begin(.toggle)
        #expect(await waitFor { order.contains("mute") })
        let ending = f.model.coordinator.endCapture()
        #expect(await waitFor { f.audio.tails == 1 })
        #expect(f.audio.isRunning && order == ["start", "mute"])
        f.audio.tailRelease.resolve(.success(()))
        await ending?.value
        #expect(order == ["start", "mute", "restore", "stop"])
    }

    @Test func relayAnnouncementBelongsToTheDictationThatUsedTheRelay() async throws {
        let failed = UsageEvent(api: .deepSeekCleanup, model: CleanupModel.deepSeek, costUSD: 0, succeeded: false)
        let relayed = UsageEvent(api: .openAICleanup, model: CleanupModel.openAIFallback, costUSD: 0.0003)
        let fine = UsageEvent(api: .deepSeekCleanup, model: CleanupModel.deepSeek, costUSD: 0.00005)
        var relayNext = true
        var pasteNext: InsertionStatus = .noTarget
        let f = try Fixture {
            $0.clean = { text, _, _, _ in
                defer { relayNext = false }
                return relayNext
                    ? CleanupOutcome(text: text, usage: relayed, failedUsages: [failed], fallback: "OpenAI")
                    : CleanupOutcome(text: text, usage: fine)
            }
            $0.insert = { _, _, _, _ in pasteNext }
        }
        defer { f.dispose() }
        f.model.overlay.displaysPanel = false
        let coordinator = f.model.coordinator
        // Dictée relayée mais pas collée : rien n'est annoncé…
        await coordinator.begin(.pushToTalk)
        await coordinator.end()
        coordinator.dismissFailure()
        #expect(coordinator.notice == nil)
        // … et la dictée suivante, corrigée normalement par DeepSeek, n'hérite pas du message.
        pasteNext = .inserted
        await coordinator.begin(.pushToTalk)
        await coordinator.end()
        #expect(coordinator.notice == nil)
        // La prochaine bascule, elle, est bien annoncée.
        relayNext = true
        await coordinator.begin(.pushToTalk)
        await coordinator.end()
        #expect(coordinator.notice == "DeepSeek ne répond pas : OpenAI prend le relais.")
    }

    @Test func retryWaitsForTheDictationThatIsFinishing() async throws {
        let gate = AsyncResult<Void>()
        var calls = 0
        let f = try Fixture {
            $0.transcribe = { _, _ in
                calls += 1
                if calls == 1 { try? await gate.value() }
                return "Phrase de test."
            }
        }
        defer { f.dispose() }
        let audio = f.directory.appendingPathComponent("retry.wav")
        try Data([0, 0]).write(to: audio)
        let record = DictationRecord(finalText: "", rawText: "", durationSeconds: 1, wordCount: 0, provider: "xai", model: "fixture", insertionStatus: InsertionStatus.transcriptionFailed.rawValue, audioPath: audio.path)
        try f.model.store.insert(record)
        f.model.reloadHistory()
        await f.model.coordinator.begin(.pushToTalk)
        let finishing = try #require(f.model.coordinator.endCapture())
        let retry = Task { await f.model.coordinator.retranscribe(record) }
        try await Task.sleep(nanoseconds: 50_000_000)
        gate.resolve(.success(()))
        await finishing.value
        await retry.value
        #expect(f.model.history.first { $0.id == record.id }?.finalText == "Phrase de test.")
        #expect(f.model.coordinator.phase == .idle)
    }

    @Test func latencyLineHoldsTimingsButNoText() {
        let marks = LatencyMarks(pressed: 1_000)
        marks.bubble = 1_182
        marks.microphone = 1_240
        marks.stream = 1_512
        marks.released = 3_000
        marks.pasted = 4_430
        let line = LatencyLog.line(marks, mode: .pushToTalk, status: "inserted", date: Date(timeIntervalSince1970: 0))
        #expect(line.contains("appui→bulle 182 ms"))
        #expect(line.contains("appui→micro 240 ms"))
        #expect(line.contains("appui→flux 512 ms"))
        #expect(line.contains("fin→collé 1430 ms"))
        #expect(line.hasSuffix("inserted"))
        // Depuis le menu : pas d'appui, le reste compte depuis la bulle.
        let menu = LatencyMarks(pressed: nil)
        menu.bubble = 10
        menu.microphone = 60
        #expect(LatencyLog.line(menu, mode: .toggle, status: "inserted").contains("appui→bulle —"))
        #expect(LatencyLog.line(menu, mode: .toggle, status: "inserted").contains("appui→micro 50 ms"))
    }

    @Test func pasteboardRestoresLargePayloadAndDoesNotOverwriteNewCopy() async throws {
        let board = NSPasteboard(name: NSPasteboard.Name("wispad-test-" + UUID().uuidString))
        defer { board.releaseGlobally() }
        let payload = Data(repeating: 42, count: 2_100_000)
        board.setData(payload, forType: .png)
        let keeper = ClipboardKeeper(board)
        await keeper.save()
        let first = try #require(keeper.lend("dictation"))
        first.restoreIfUnchanged()
        #expect(board.data(forType: .png) == payload)
        let second = try #require(keeper.lend("dictation"))
        board.clearContents()
        board.setString("new user copy", forType: .string)
        second.restoreIfUnchanged()
        #expect(board.string(forType: .string) == "new user copy")
    }
}

/// Copies automatiques relevées par un test.
private final class CopyBox: @unchecked Sendable {
    var texts: [String] = []
}

@MainActor
struct InsertionFailureTests {
    /// Rien n'est copié d'office : ce que l'utilisateur avait dans son presse-papiers y reste. Le texte est dans la carte
    /// et dans l'historique, et « Copier » le copie.
    @Test func aFailedPasteKeepsTheUserClipboardAndOffersTheButton() async throws {
        let box = CopyBox()
        let f = try Fixture {
            $0.insert = { _, _, _, _ in .failed }
            $0.copyText = { box.texts.append($0) }
        }
        defer { f.dispose() }
        f.model.overlay.displaysPanel = false
        await f.model.coordinator.begin(.pushToTalk)
        await f.model.coordinator.end()
        #expect(box.texts.isEmpty)
        #expect(f.model.coordinator.phase == .failure("Le texte n'est pas arrivé dans le champ"))
        #expect(f.model.coordinator.failureText == "Phrase de test.")
        #expect(f.model.history.first?.finalText == "Phrase de test.")
        f.model.coordinator.copyReadyText()
        #expect(box.texts == ["Phrase de test."])
    }

    @Test func aSecureFieldIsNotCopied() async throws {
        let box = CopyBox()
        let f = try Fixture {
            $0.insert = { _, _, _, _ in .refusedSecure }
            $0.copyText = { box.texts.append($0) }
        }
        defer { f.dispose() }
        f.model.overlay.displaysPanel = false
        await f.model.coordinator.begin(.pushToTalk)
        await f.model.coordinator.end()
        #expect(box.texts.isEmpty)
        // Rien n'est copié d'office, mais la bulle propose toujours Copier.
        #expect(f.model.coordinator.phase == .failure("Champ sécurisé : le texte est prêt"))
        #expect(f.model.coordinator.failureDetail == "Champ sécurisé")
        #expect(f.model.coordinator.failureText == "Phrase de test.")
    }

    @Test func copyConfirmsCopiedThenTheBubbleLeaves() async throws {
        let box = CopyBox()
        let f = try Fixture {
            $0.insert = { _, _, _, _ in .noTarget }
            $0.copyText = { box.texts.append($0) }
        }
        defer { f.dispose() }
        f.model.overlay.displaysPanel = false
        let coordinator = f.model.coordinator
        await coordinator.begin(.pushToTalk)
        await coordinator.end()
        coordinator.copyReadyText()
        #expect(box.texts == ["Phrase de test."])
        #expect(coordinator.phase == .failure("Copié"))
        #expect(coordinator.failureCopied)
        #expect(coordinator.failureText == nil)
        #expect(DictationCoordinator.copiedSeconds < DictationCoordinator.failureSeconds)
        let deadline = Date().addingTimeInterval(DictationCoordinator.copiedSeconds + 1.5)
        while coordinator.phase != .idle, Date() < deadline {
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        #expect(coordinator.phase == .idle)
        #expect(!coordinator.failureCopied)
    }

    @Test func escapeOrTheCrossClosesTheReadyText() async throws {
        let f = try Fixture { $0.insert = { _, _, _, _ in .noTarget } }
        defer { f.dispose() }
        f.model.overlay.displaysPanel = false
        let coordinator = f.model.coordinator
        await coordinator.begin(.pushToTalk)
        await coordinator.end()
        #expect(coordinator.failureText != nil)
        // Échap (ou ✕) : la bulle part, le texte reste dans l'historique.
        coordinator.cancel()
        #expect(coordinator.phase == .idle)
        #expect(coordinator.failureText == nil)
        #expect(f.model.history.first?.finalText == "Phrase de test.")
    }

    @Test func hoveringHoldsTheReadyTextAndTheCrossClosesIt() async throws {
        let f = try Fixture { $0.insert = { _, _, _, _ in .noTarget } }
        defer { f.dispose() }
        f.model.overlay.displaysPanel = false
        let coordinator = f.model.coordinator
        await coordinator.begin(.pushToTalk)
        await coordinator.end()
        #expect(coordinator.phase == .failure(DictationCoordinator.readyMessage(for: .noTarget)))
        #expect(coordinator.failureTimer.countdown?.isPaused == false)
        coordinator.holdMessages(true)
        #expect(coordinator.failureTimer.countdown?.isPaused == true)
        coordinator.holdMessages(false)
        #expect(coordinator.failureTimer.countdown?.isPaused == false)
        coordinator.closeMessage()
        #expect(coordinator.phase == .idle)
        #expect(coordinator.failureText == nil)
        #expect(coordinator.failureTimer.countdown == nil)
        #expect(f.model.history.first?.finalText == "Phrase de test.")
    }

    @Test func readyTextWithReadableButtonsFitsInsideThePanel() async throws {
        let f = try Fixture { $0.insert = { _, _, _, _ in .noTarget } }
        defer { f.dispose() }
        f.model.overlay.displaysPanel = false
        await f.model.coordinator.begin(.pushToTalk)
        await f.model.coordinator.end()
        let renderer = ImageRenderer(content: BubbleContent(mode: .failure(DictationCoordinator.readyMessage(for: .noTarget)))
            .environment(f.model)
            .environment(\.colorScheme, .dark))
        renderer.scale = 2
        let image = try #require(renderer.nsImage)
        #expect(image.size.height > BubbleMetrics().height)
        #expect(image.size.height <= OverlayLayout.panelSize.height - 20)
        #expect(image.size.width <= OverlayLayout.panelSize.width - 40)
    }
}

/// Le dernier paquet de voix doit atteindre le flux et le fichier avant leur finalisation.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(1)))
struct VoiceTailCoordinatorTests {
    @Test func theLastSyllableArrivesBeforeTranscriptionStarts() async throws {
        var cleanCalls = 0
        var fileCalls = 0
        let complete = "Le lac est bleu."
        let f = try Fixture {
            $0.skipsModelWhenReady = false
            $0.transcribe = { _, _ in fileCalls += 1; return complete }
            $0.clean = { text, _, _, _ in cleanCalls += 1; return CleanupOutcome(text: text) }
        }
        defer { f.dispose() }
        f.model.overlay.displaysPanel = false
        f.audio.needsVoiceTail = true
        f.stream.text = "Le lac est"
        await f.model.coordinator.begin(.toggle)
        let ending = f.model.coordinator.endCapture()
        #expect(await waitFor { f.audio.tails == 1 })
        #expect(f.audio.isRunning && f.audio.stops == 0)
        #expect(fileCalls == 0 && f.inserted == 0 && cleanCalls == 0)
        #expect(f.model.coordinator.phase == .finishing)
        f.stream.text = complete
        f.audio.tailRelease.resolve(.success(()))
        await ending?.value
        #expect(f.audio.stops == 1)
        #expect(f.insertedTexts == [complete])
        #expect(cleanCalls == 1)
    }

    @Test func aSilentEndingDoesNotWaitForAnyTail() async throws {
        let f = try Fixture(); defer { f.dispose() }
        f.model.overlay.displaysPanel = false
        await f.model.coordinator.begin(.toggle)
        await f.model.coordinator.end()
        #expect(f.audio.tails == 0 && f.audio.stops == 1 && f.inserted == 1)
    }

    @Test func cancellingTheTailCannotStopTheNextRecording() async throws {
        let f = try Fixture(); defer { f.dispose() }
        f.model.overlay.displaysPanel = false
        f.audio.needsVoiceTail = true
        await f.model.coordinator.begin(.toggle)
        let ending = f.model.coordinator.endCapture()
        #expect(await waitFor { f.audio.tails == 1 })
        f.model.coordinator.cancel()
        #expect(f.audio.stops == 1 && f.inserted == 0)
        f.audio.needsVoiceTail = false
        await f.model.coordinator.begin(.toggle)
        f.audio.tailRelease.resolve(.success(()))
        await ending?.value
        #expect(f.audio.isRunning && f.audio.stops == 1)
        #expect(f.model.coordinator.isListening)
    }

    @Test func aNewDictationWaitsOnlyForTheTailNotThePreviousText() async throws {
        let correction = AsyncResult<Void>()
        let f = try Fixture {
            $0.clean = { text, _, _, _ in
                try? await correction.value()
                return CleanupOutcome(text: text)
            }
        }
        defer { correction.resolve(.success(())); f.dispose() }
        f.model.overlay.displaysPanel = false
        f.audio.needsVoiceTail = true
        await f.model.coordinator.begin(.toggle)
        let ending = f.model.coordinator.endCapture()
        #expect(await waitFor { f.audio.tails == 1 })
        let next = Task { await f.model.coordinator.begin(.toggle) }
        f.audio.needsVoiceTail = false
        #expect(await waitFor { f.audio.starts == 2 })
        await next.value
        #expect(f.audio.starts == 2 && f.audio.stops == 1)
        #expect(f.model.coordinator.isListening)
        #expect(f.inserted == 0)
        correction.resolve(.success(()))
        await ending?.value
        #expect(f.insertedTexts == ["Phrase de test."])
    }
}

/// La destination peut être choisie après le début de l'écoute : l'historique et l'apprentissage la suivent.
@MainActor
struct ChosenDictationDestinationTests {
    @Test(arguments: [true, false])
    func historyAndLearningUseTheChosenDestination(knownApp: Bool) async throws {
        let origin = DictationContext()
        origin.pid = 4_242
        origin.appName = "Navigateur fictif"
        origin.bundleID = "com.example.fictif.navigateur"
        let app = knownApp ? "Éditeur fictif" : nil
        let bundle = knownApp ? "com.example.fictif.editeur" : nil
        var corrections = 0
        let f = try Fixture {
            $0.captureContext = { (origin, Task { nil }) }
            $0.clean = { text, _, _, _ in corrections += 1; return CleanupOutcome(text: text) }
            $0.insert = { _, context, allowed, sent in
                guard allowed() else { return .cancelled }
                context.pid = 5_151
                context.appName = app
                context.bundleID = bundle
                sent()
                return .inserted
            }
        }
        defer { f.dispose() }
        f.model.overlay.displaysPanel = false
        await f.model.coordinator.begin(.toggle)
        await f.model.coordinator.end()
        let record = try #require(f.model.history.first)
        #expect(record.finalText == "Phrase de test.")
        #expect(record.insertionStatus == InsertionStatus.inserted.rawValue)
        #expect(record.targetApp == app)
        #expect(record.targetBundle == bundle)
        #expect(record.usageCategory == UsageClassifier.classify(bundleIdentifier: bundle, appName: app).rawValue)
        #expect(f.watches.first?.1 == 5_151)
        #expect(corrections == 1)
    }
}

/// « Coller la dernière dictée » : même collage qu'une dictée, même message sans champ.
@MainActor
struct PasteLastDictationTests {
    @Test func theShortcutPastesTheUndeliveredDictationAndUpdatesItsStatus() async throws {
        let box = CopyBox()
        var next: InsertionStatus = .noTarget
        var pasted: [String] = []
        var targets: [pid_t?] = []
        let f = try Fixture {
            $0.copyText = { box.texts.append($0) }
            $0.insert = { text, context, _, _ in
                pasted.append(text)
                targets.append(context.pid)
                return next
            }
        }
        defer { f.dispose() }
        f.model.overlay.displaysPanel = false
        let coordinator = f.model.coordinator
        await coordinator.begin(.pushToTalk)
        await coordinator.end()
        #expect(f.model.history.first?.insertionStatus == InsertionStatus.noTarget.rawValue)
        // Un champ est maintenant actif : le raccourci colle le texte au curseur de l'app au premier plan.
        next = .inserted
        await coordinator.pasteLastDictation()
        #expect(pasted == ["Phrase de test.", "Phrase de test."])
        #expect(targets == [4242, 5151])
        #expect(coordinator.phase == .idle)
        #expect(coordinator.failureText == nil)
        #expect(f.model.history.first?.insertionStatus == InsertionStatus.inserted.rawValue)
        #expect(f.model.history.first?.targetApp == "Éditeur de test")
        #expect(f.model.history.first?.targetBundle == "test.editeur")
        #expect(box.texts.isEmpty)
    }

    @Test func aSuccessfulPasteEndsLikeADictation() async throws {
        var next: InsertionStatus = .noTarget
        let f = try Fixture {
            $0.insert = { _, _, _, _ in next }
        }
        defer { f.dispose() }
        f.model.overlay.displaysPanel = false
        let coordinator = f.model.coordinator
        await coordinator.begin(.pushToTalk)
        await coordinator.end()
        #expect(f.watches.isEmpty)
        next = .inserted
        await coordinator.pasteLastDictation()
        // Même fin qu'une dictée insérée : bref « Collé » qui part seul, champ surveillé pour l'apprentissage.
        #expect(coordinator.notice == "Collé")
        #expect(!coordinator.noticeIsInfo && !coordinator.noticeIsRelay)
        #expect(coordinator.phase == .idle)
        let watch = try #require(f.watches.first)
        #expect(f.watches.count == 1)
        #expect(watch.0 == "Phrase de test.")
        #expect(watch.1 == 5151)
    }

    @Test func aPasteLearnsNothingWhenLearningIsOff() async throws {
        var next: InsertionStatus = .noTarget
        let f = try Fixture {
            $0.insert = { _, _, _, _ in next }
        }
        defer { f.dispose() }
        f.model.overlay.displaysPanel = false
        f.model.settings.learnCorrections = false
        let coordinator = f.model.coordinator
        await coordinator.begin(.pushToTalk)
        await coordinator.end()
        next = .pasteSent
        await coordinator.pasteLastDictation()
        // Collage envoyé sans confirmation possible : bref « Collé », sans apprentissage.
        #expect(coordinator.notice == "Collé")
        #expect(coordinator.failureText == nil)
        #expect(coordinator.phase == .idle)
        #expect(f.watches.isEmpty)
        #expect(f.model.history.first?.insertionStatus == InsertionStatus.pasteSent.rawValue)
    }

    @Test func withoutAFieldTheShortcutShowsTheSameMessage() async throws {
        let box = CopyBox()
        let f = try Fixture {
            $0.insert = { _, _, _, _ in .noTarget }
            $0.copyText = { box.texts.append($0) }
        }
        defer { f.dispose() }
        f.model.overlay.displaysPanel = false
        let coordinator = f.model.coordinator
        await coordinator.begin(.pushToTalk)
        await coordinator.end()
        coordinator.dismissFailure()
        await coordinator.pasteLastDictation()
        #expect(coordinator.phase == .failure("Pas de champ où écrire : le texte est prêt"))
        #expect(coordinator.failureText == "Phrase de test.")
        #expect(coordinator.notice == nil)
        #expect(f.watches.isEmpty)
        #expect(box.texts.isEmpty)
        #expect(f.model.history.first?.insertionStatus == InsertionStatus.noTarget.rawValue)
        #expect(f.model.history.first?.targetApp == nil)
    }

    @Test func aDeliveredDictationIsPastedAgainWithoutLosingItsStatus() async throws {
        var results: [InsertionStatus] = [.inserted, .noTarget]
        let f = try Fixture {
            $0.insert = { _, _, _, _ in results.isEmpty ? .inserted : results.removeFirst() }
        }
        defer { f.dispose() }
        f.model.overlay.displaysPanel = false
        let coordinator = f.model.coordinator
        await coordinator.begin(.pushToTalk)
        await coordinator.end()
        await coordinator.pasteLastDictation()
        // Le nouveau collage a échoué, mais la dictée avait bien été écrite la première fois.
        #expect(f.model.history.first?.insertionStatus == InsertionStatus.inserted.rawValue)
        #expect(coordinator.phase == .failure("Pas de champ où écrire : le texte est prêt"))
    }

    @Test func nothingToPasteSaysSoWithoutPasting() async throws {
        let f = try Fixture()
        defer { f.dispose() }
        f.model.overlay.displaysPanel = false
        await f.model.coordinator.pasteLastDictation()
        #expect(f.inserted == 0)
        #expect(f.model.coordinator.notice == "Aucune dictée à coller")
        #expect(f.model.coordinator.noticeIsInfo)
    }

    @Test func theShortcutIsIgnoredWhileListening() async throws {
        let f = try Fixture()
        defer { f.dispose() }
        f.model.overlay.displaysPanel = false
        let coordinator = f.model.coordinator
        await coordinator.begin(.pushToTalk)
        await coordinator.end()
        await coordinator.begin(.toggle)
        await coordinator.pasteLastDictation()
        #expect(f.inserted == 1)
        #expect(coordinator.phase == .listening(.toggle))
        coordinator.cancel()
    }

    @Test func thePasteButtonOfTheBubblePastesTheReadyText() async throws {
        var next: InsertionStatus = .noTarget
        let f = try Fixture {
            $0.insert = { _, _, _, _ in next }
        }
        defer { f.dispose() }
        f.model.overlay.displaysPanel = false
        let coordinator = f.model.coordinator
        await coordinator.begin(.pushToTalk)
        await coordinator.end()
        next = .pasteSent
        coordinator.pasteReadyText()
        let deadline = Date().addingTimeInterval(15)
        while f.model.history.first?.insertionStatus != InsertionStatus.pasteSent.rawValue, Date() < deadline {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        #expect(f.model.history.first?.insertionStatus == InsertionStatus.pasteSent.rawValue)
        #expect(coordinator.phase == .idle)
        #expect(coordinator.notice == "Collé")
    }
}

/// Enregistreurs des raccourcis dans Réglages, sans vrai clavier : les combinaisons arrivent comme du moniteur.
@MainActor
@Suite(.serialized)
struct PasteShortcutRecorderTests {
    private let ctrlOpt = ModifierMask.control | ModifierMask.option

    // MARK: - Raccourci de dictée

    @Test func theDictationShortcutTakesFunctionKeysRightModifiersAndCombinations() throws {
        let f = try Fixture()
        defer { f.dispose() }
        let option = LoneModifier.rightOption
        let accepted: [(Int, UInt64)] = [
            (ChordMatcher.functionKeyCode, ModifierMask.function), (option.keyCode, option.mask), (96, ModifierMask.function),
            (49, ModifierMask.option), (49, ModifierMask.function), (2, ModifierMask.control | ModifierMask.shift),
        ]
        for (keyCode, flags) in accepted {
            f.model.startRecordingShortcut()
            #expect(f.model.recordShortcut(keyCode: keyCode, flags: flags), "touche \(keyCode)")
            #expect(f.model.settings.keyCode == keyCode)
            #expect(f.model.settings.modifierFlags == flags)
            #expect(!f.model.isRecordingShortcut)
        }
    }

    /// Avant, la première touche tapée devenait le raccourci, Échap, Entrée ou une lettre comprises : elle était
    /// ensuite avalée dans tout le Mac.
    @Test func theDictationShortcutRefusesKeysPeopleType() throws {
        let f = try Fixture()
        defer { f.dispose() }
        let before = f.model.settings
        f.model.startRecordingShortcut()
        // Entrée, Espace, A, ⇧A, tabulation, ← (que macOS marque toujours de fn).
        for (keyCode, flags) in [(36, 0), (49, 0), (0, 0), (0, ModifierMask.shift), (48, 0), (123, ModifierMask.function)] as [(Int, UInt64)] {
            #expect(!f.model.recordShortcut(keyCode: keyCode, flags: flags))
            #expect(f.model.shortcutProblem == "Ajoute ⌃, ⌥ ou ⌘ : seule, cette touche écrirait un caractère.")
        }
        #expect(!f.model.recordShortcut(keyCode: 8, flags: ModifierMask.command))
        #expect(f.model.shortcutProblem == "⌘ C est déjà pris : copier.")
        #expect(!f.model.recordShortcut(keyCode: PasteShortcut.vKeyCode, flags: ctrlOpt))
        #expect(f.model.shortcutProblem == "⌃ ⌥ V est déjà le raccourci de « Coller la dernière dictée ».")
        #expect(f.model.isRecordingShortcut)
        #expect(f.model.settings == before)
        // Échap annule, sans rien changer.
        #expect(!f.model.recordShortcut(keyCode: HotkeyLogic.escapeKeyCode, flags: 0))
        #expect(!f.model.isRecordingShortcut)
        #expect(f.model.shortcutProblem == nil)
        #expect(f.model.settings == before)
    }

    /// L'enregistrement ne survit ni à Wispad mis au second plan, ni à la fenêtre quittée, ni à un autre écran.
    @Test func recordingStopsAsSoonAsWispadLosesTheKeyboard() async throws {
        let f = try Fixture()
        defer { f.dispose() }
        let before = f.model.settings
        let leaving: [(String, @MainActor () -> Void)] = [
            ("autre app", { NotificationCenter.default.post(name: NSApplication.didResignActiveNotification, object: nil) }),
            ("autre fenêtre", { NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: nil) }),
            ("autre écran", { f.model.open(.main(.dictations)) }),
        ]
        for (name, leave) in leaving {
            for paste in [false, true] {
                f.model.open(.settings(.dictation))
                if paste { f.model.startRecordingPasteShortcut() } else { f.model.startRecordingShortcut() }
                #expect(f.model.isRecordingShortcut == !paste && f.model.isRecordingPasteShortcut == paste)
                leave()
                #expect(await waitFor { !f.model.isRecordingShortcut && !f.model.isRecordingPasteShortcut }, "\(name)")
                // Une touche tapée ensuite ne devient rien.
                f.model.shortcutTyped(.init(keyCode: 11, flags: ctrlOpt))
            }
        }
        #expect(f.model.settings.keyCode == before.keyCode && f.model.settings.pasteLastShortcut == before.pasteLastShortcut)
    }

    /// fn arrive de l'écoute du clavier, qui l'avale : elle vaut pour la dictée et se refuse pour l'autre raccourci.
    @Test func functionTypedWhileRecordingGoesToTheRightShortcut() throws {
        let f = try Fixture()
        defer { f.dispose() }
        f.model.settings.keyCode = 49
        f.model.settings.modifierFlags = ModifierMask.option
        let function = ShortcutCapture.Typed(keyCode: ChordMatcher.functionKeyCode, flags: ModifierMask.function)
        f.model.startRecordingPasteShortcut()
        f.model.shortcutTyped(function)
        #expect(f.model.pasteShortcutProblem == "fn est réservée à la dictée : choisis une combinaison sans fn.")
        #expect(f.model.settings.keyCode == 49)
        f.model.startRecordingShortcut()
        #expect(!f.model.isRecordingPasteShortcut)
        f.model.shortcutTyped(function)
        #expect(f.model.settings.keyCode == ChordMatcher.functionKeyCode)
        #expect(!f.model.isRecordingShortcut)
    }

    // MARK: - « Coller la dernière dictée »

    @Test func aFreeCombinationIsSavedAndEndsTheRecording() throws {
        let f = try Fixture()
        defer { f.dispose() }
        f.model.isRecordingPasteShortcut = true
        #expect(f.model.recordPasteShortcut(keyCode: 11, flags: ctrlOpt))
        #expect(f.model.settings.pasteLastShortcut == PasteShortcut(keyCode: 11, modifiers: ctrlOpt))
        #expect(!f.model.isRecordingPasteShortcut)
        #expect(f.model.pasteShortcutProblem == nil)
    }

    @Test func aTakenCombinationIsRefusedWithAClearMessage() throws {
        let f = try Fixture { $0.systemShortcuts = { [PasteShortcut(keyCode: 11, modifiers: ModifierMask.control | ModifierMask.option)] } }
        defer { f.dispose() }
        f.model.isRecordingPasteShortcut = true
        #expect(!f.model.recordPasteShortcut(keyCode: 9, flags: ModifierMask.command | ModifierMask.shift))
        #expect(f.model.pasteShortcutProblem == "⇧ ⌘ V est déjà pris : coller sans mise en forme.")
        #expect(!f.model.recordPasteShortcut(keyCode: 11, flags: ctrlOpt))
        #expect(f.model.pasteShortcutProblem == "⌃ ⌥ B est déjà pris par macOS (Réglages Système › Clavier › Raccourcis).")
        #expect(!f.model.recordPasteShortcut(keyCode: 9, flags: ctrlOpt | ModifierMask.function))
        #expect(f.model.pasteShortcutProblem == "fn est réservée à la dictée : choisis une combinaison sans fn.")
        // Toujours en enregistrement, avec le raccourci d'avant.
        #expect(f.model.isRecordingPasteShortcut)
        #expect(f.model.settings.pasteLastShortcut == .standard)
    }

    @Test func escapeCancelsAndResetOrDisableKeepTheChoice() throws {
        let f = try Fixture()
        defer { f.dispose() }
        f.model.isRecordingPasteShortcut = true
        #expect(!f.model.recordPasteShortcut(keyCode: HotkeyLogic.escapeKeyCode, flags: 0))
        #expect(!f.model.isRecordingPasteShortcut)
        #expect(f.model.settings.pasteLastShortcut == .standard)
        f.model.settings.pasteLastShortcut = PasteShortcut(keyCode: 11, modifiers: ctrlOpt)
        f.model.setPasteShortcutEnabled(false)
        #expect(f.model.settings.pasteLastShortcut == PasteShortcut(keyCode: 11, modifiers: ctrlOpt, enabled: false))
        f.model.resetPasteShortcut()
        #expect(f.model.settings.pasteLastShortcut == .standard)
    }
}
