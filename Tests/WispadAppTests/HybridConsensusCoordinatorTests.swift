import Foundation
import Observation
import Testing
@testable import WispadApp
@testable import WispadCore

private final class HybridAudio: AudioRecording, @unchecked Sendable {
    var onPCM: (@Sendable (Data) -> Void)?
    var onPCMWithRMS: (@Sendable (Data, Double) -> Void)?
    var supportsPCMWithRMS: Bool { true }
    let bands = Array(repeating: Float(0), count: SpectrumAnalyzer.bandCount)
    var duration = 2.0
    private var url: URL?

    func start(directory: URL) async throws -> URL {
        let url = directory.appendingPathComponent(UUID().uuidString + ".wav")
        try Data(repeating: 0, count: 128).write(to: url)
        self.url = url
        onPCMWithRMS?(Data(repeating: 0, count: 1_024), 0.25)
        return url
    }

    func stop() -> (url: URL?, duration: Double) { (url, duration) }
}

private final class HybridStream: SpeechStreaming, @unchecked Sendable {
    var onPartial: (@Sendable (String) -> Void)?
    var text = ""
    var fail = false
    var endingFinalized = true
    var coveredSeconds: Double?
    func start() async throws {}
    func send(_ data: Data) {}
    func finish() async throws -> StreamFinish {
        if fail { throw URLError(.networkConnectionLost) }
        return StreamFinish(text: text, endingFinalized: endingFinalized, coveredSeconds: coveredSeconds)
    }
    func cancel() {}
}

private final class HybridLocalHearing: LocalHearingSession, @unchecked Sendable {
    let heard: String
    private let lock = NSLock()
    private(set) var fedRMSValues: [Double?] = []
    private(set) var finished = false
    private(set) var stopped = false

    init(_ heard: String) {
        self.heard = heard
    }

    func feed(_ pcm: Data) {
        lock.withLock { fedRMSValues.append(nil) }
    }

    func feed(_ pcm: Data, rms: Double?) {
        lock.withLock { fedRMSValues.append(rms) }
    }

    var text: String { heard }
    func finish() { lock.withLock { finished = true } }
    func finalText(within limit: Double) async -> String { heard }
    func stop() { lock.withLock { stopped = true } }
}

@MainActor
private final class HybridFixture {
    let directory: URL
    let audio = HybridAudio()
    let stream = HybridStream()
    var localHearing: HybridLocalHearing?
    var fileText = ""
    var fileFails = false
    var fileCalls = 0
    var prewarmCalls = 0
    var cleanRequests: [CorrectionRequest] = []
    var inserted: [String] = []
    var model: AppModel!

    init(verifyWithFile: Bool = true, includeRelay: Bool = true) throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("wispad-hybrid-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var dependencies = AppDependencies()
        dependencies.copyText = { _ in }
        dependencies.loadKey = { account in
            if !includeRelay, account == ProviderID.openAI.rawValue { return nil }
            return "fixture-" + account
        }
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
        dependencies.makeLocalHearing = { [weak self] _ in self?.localHearing }
        dependencies.makeSession = { [stream] _ in stream }
        dependencies.prewarm = { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.prewarmCalls += 1
            }
        }
        dependencies.transcribe = { [weak self] _, _ in
            guard let self else { return "" }
            self.fileCalls += 1
            if self.fileFails { throw URLError(.timedOut) }
            return self.fileText
        }
        dependencies.clean = { [weak self] text, request, _, enabled in
            self?.cleanRequests.append(request)
            guard enabled else { return CleanupOutcome(text: text) }
            let usage = UsageEvent(api: .deepSeekCleanup, model: CleanupModel.deepSeek, costUSD: 0.00001)
            return CleanupOutcome(text: text, usage: usage)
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
        var settings = AppSettings()
        settings.learnCorrections = false
        settings.soundsEnabled = false
        settings.muteWhileDictating = false
        settings.structureDictation = false
        settings.verifyWithFile = verifyWithFile
        model = try AppModel(supportDirectory: directory, settings: settings, dependencies: dependencies)
        model.overlay.displaysPanel = false
    }

    func trace() throws -> DictationTrace {
        try #require(try model.store.recentTraces(limit: 1).first)
    }

    func dispose() {
        model.coordinator.cancel()
        try? FileManager.default.removeItem(at: directory)
    }
}

@MainActor
@Suite(.serialized)
struct HybridConsensusCoordinatorTests {
    @Test func hybridConsensusSkipsBatchWhenStreamAndLocalAgree() async throws {
        let f = try HybridFixture()
        defer { f.dispose() }
        let spoken = "Voici un message clair pour tester le consensus."
        let local = HybridLocalHearing(spoken)
        f.localHearing = local
        f.stream.text = spoken
        f.fileText = spoken

        await f.model.coordinator.begin(.pushToTalk)
        try await Task.sleep(for: .milliseconds(20))
        await f.model.coordinator.end()

        let trace = try f.trace()
        #expect(f.fileCalls == 0)
        #expect(trace.transcriptSource == .stream)
        #expect(trace.transcriptChoice == .consensus)
        #expect(trace.fileLatencyMs == nil)
        #expect(f.inserted == [spoken])
        #expect(f.prewarmCalls == 1)
        #expect(local.fedRMSValues == [0.25])
    }

    @Test func hybridConsensusLaunchesBatchWhenLocalDivergesOrStreamUnfinalized() async throws {
        let diverged = try HybridFixture()
        defer { diverged.dispose() }
        diverged.localHearing = HybridLocalHearing("Ferme le placard vert demain matin.")
        diverged.stream.text = "Ouvre le dossier rapide de chantier ce soir."
        diverged.fileText = diverged.stream.text

        await diverged.model.coordinator.begin(.pushToTalk)
        await diverged.model.coordinator.end()
        #expect(diverged.fileCalls == 1)
        #expect(try diverged.trace().transcriptChoice == .equivalent)

        let unfinalized = try HybridFixture()
        defer { unfinalized.dispose() }
        let phrase = "Voici une dictée complète dont la fin reste incertaine."
        unfinalized.localHearing = HybridLocalHearing(phrase)
        unfinalized.stream.text = phrase
        unfinalized.stream.endingFinalized = false
        unfinalized.fileText = phrase

        await unfinalized.model.coordinator.begin(.pushToTalk)
        await unfinalized.model.coordinator.end()
        let trace = try unfinalized.trace()
        #expect(unfinalized.fileCalls == 1)
        #expect(trace.streamFallback == .unfinalized)
    }

    @Test func emptyCloudTranscriptsAreRescuedByLocalHearing() async throws {
        let emptyCloud = try HybridFixture()
        defer { emptyCloud.dispose() }
        let localPhrase = "Bonjour depuis le micro local."
        emptyCloud.localHearing = HybridLocalHearing(localPhrase)
        emptyCloud.stream.text = ""
        emptyCloud.fileText = ""

        await emptyCloud.model.coordinator.begin(.pushToTalk)
        await emptyCloud.model.coordinator.end()

        let trace = try emptyCloud.trace()
        #expect(emptyCloud.inserted == [localPhrase])
        #expect(trace.outcome == .inserted)
        #expect(trace.transcriptSource == .local)
        #expect(trace.transcriptChoice == .localRescue)

        let failedCloud = try HybridFixture(includeRelay: false)
        defer { failedCloud.dispose() }
        let rescuePhrase = "Secours local après panne réseau."
        failedCloud.localHearing = HybridLocalHearing(rescuePhrase)
        failedCloud.stream.fail = true
        failedCloud.fileFails = true

        await failedCloud.model.coordinator.begin(.pushToTalk)
        await failedCloud.model.coordinator.end()

        let rescuedTrace = try failedCloud.trace()
        #expect(failedCloud.inserted == [rescuePhrase])
        #expect(rescuedTrace.outcome == .inserted)
        #expect(rescuedTrace.transcriptSource == .local)
        #expect(rescuedTrace.transcriptChoice == .localRescue)
    }

    @Test func cloudAgreementDivergenceGuardFiltersLocalOverwritingAgreedSpan() async throws {
        let f = try HybridFixture()
        defer { f.dispose() }
        f.stream.text = "Voici le compte rendu détaillé de chantier pour 4 000 euros."
        f.fileText = "Voici le compte rendu détaillé de chantier pour quatre mille euros."
        f.localHearing = HybridLocalHearing("Voici le contenu détaillé de janvier pour quatre mille euros.")

        await f.model.coordinator.begin(.pushToTalk)
        // Partiel non ponctué : la correction attend la vérification fichier, puis reçoit le garde d'accord cloud.
        f.stream.onPartial?("Voici le compte rendu détaillé de chantier pour 4 000 euros")
        await f.model.coordinator.end()

        #expect(f.fileCalls == 1)
        #expect(f.cleanRequests.count == 1)
        #expect(f.cleanRequests[0].localDivergences.isEmpty)
    }

    @Test func spectrumMeterUpdatesAreIsolatedFromCoordinatorObservation() throws {
        let f = try HybridFixture()
        defer { f.dispose() }
        final class Counter: @unchecked Sendable { var count = 0 }
        let coordinatorHits = Counter()
        let meterHits = Counter()

        withObservationTracking {
            _ = f.model.coordinator.phase
            _ = f.model.coordinator.relay
        } onChange: {
            coordinatorHits.count += 1
        }
        withObservationTracking {
            _ = f.model.coordinator.spectrumMeter.levels
        } onChange: {
            meterHits.count += 1
        }

        f.model.coordinator.spectrum = Array(repeating: 0.42, count: DictationCoordinator.barCount)
        #expect(meterHits.count == 1)
        #expect(coordinatorHits.count == 0)
        #expect(f.model.coordinator.spectrum.first == 0.42)
    }

    @Test func incrementalHistoryAndOffMainAudioPurgeMatchSQLiteState() async throws {
        let f = try HybridFixture(verifyWithFile: false)
        defer { f.dispose() }
        f.model.settings.retention = .temporary
        let initialRevision = f.model.historyRevision

        // Une ancienne dictée avec audio expiré en base + une dictée fraîche issue du coordinateur.
        let expiredAudio = f.directory.appendingPathComponent("expired.wav")
        try Data(repeating: 1, count: 256).write(to: expiredAudio)
        let old = DictationRecord(
            createdAt: Date().addingTimeInterval(-3_600),
            finalText: "Ancienne dictée",
            rawText: "Ancienne dictée",
            durationSeconds: 1.5,
            wordCount: 2,
            provider: ProviderID.xai.rawValue,
            model: "fixture",
            insertionStatus: InsertionStatus.inserted.rawValue,
            audioPath: expiredAudio.path,
            audioExpiresAt: Date().addingTimeInterval(-60)
        )
        try f.model.store.insert(old)
        f.model.upsertHistoryRecord(old)
        let afterOldRevision = f.model.historyRevision
        #expect(afterOldRevision > initialRevision)

        f.stream.text = "Nouvelle dictée incrémentale."
        await f.model.coordinator.begin(.pushToTalk)
        await f.model.coordinator.end()

        #expect(f.model.historyRevision > afterOldRevision)
        let stored = try f.model.store.dictations()
        #expect(f.model.history.count == stored.count)
        for (inMemory, fromSQLite) in zip(f.model.history, stored) {
            #expect(inMemory.id == fromSQLite.id)
            #expect(inMemory.finalText == fromSQLite.finalText)
            #expect(inMemory.rawText == fromSQLite.rawText)
            #expect(inMemory.wordCount == fromSQLite.wordCount)
            #expect(inMemory.insertionStatus == fromSQLite.insertionStatus)
            #expect(inMemory.audioPath == fromSQLite.audioPath)
            #expect(abs(inMemory.createdAt.timeIntervalSince(fromSQLite.createdAt)) < 0.001)
        }
        #expect(f.model.history.first?.finalText == "Nouvelle dictée incrémentale.")
        #expect(!FileManager.default.fileExists(atPath: expiredAudio.path))
        #expect(f.model.history.last?.audioPath == nil)
    }
}
