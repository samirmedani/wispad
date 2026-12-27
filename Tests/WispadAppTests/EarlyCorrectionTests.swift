import Foundation
import Testing
@testable import WispadApp
@testable import WispadCore

private final class EarlyStream: SpeechStreaming, @unchecked Sendable {
    var onPartial: (@Sendable (String) -> Void)?
    var onSettled: (@Sendable (String) -> Void)?
    var text = ""
    /// Temps que met le flux à donner son texte final après l'arrêt.
    var finishDelay: Double = 0
    var onFinish: (@MainActor () -> Void)?
    func start() async throws {}
    func send(_ data: Data) {}
    func finish() async throws -> StreamFinish {
        if finishDelay > 0 { try? await Task.sleep(nanoseconds: UInt64(finishDelay * 1_000_000_000)) }
        if let onFinish { await onFinish() }
        return StreamFinish(text: text, endingFinalized: true)
    }
    func cancel() {}
}

/// Seconde écoute simulée : rend son texte, et note sa fin.
private final class EarlyLocalHearing: LocalHearingSession, @unchecked Sendable {
    let heard: String
    var finished = false
    var stopped = false
    init(_ heard: String) { self.heard = heard }
    func feed(_ pcm: Data) {}
    var text: String { heard }
    func finish() { finished = true }
    func finalText(within limit: Double) async -> String { heard }
    func stop() { stopped = true }
}

/// Flux, fichier, correction et collage simulés ; la correction rend le texte en majuscules pour la reconnaître.
@MainActor
private final class EarlyFixture {
    let directory: URL
    let audio = EndAudio()
    let stream = EarlyStream()
    var fileText = ""
    var fileDelay: Double = 0
    var cleanDelay: Double = 0
    var cleanOverride: (@MainActor (String) async -> CleanupOutcome)?
    var completedCleans = 0
    var holdContext = false
    let contextRelease = AsyncResult<FieldSnapshot?>()
    var holdPrepared = false
    let preparedRelease = AsyncResult<Void>()
    var finishedTranscriptionAt: Date?
    /// Synchronisation des scénarios où la correction doit commencer avant la réponse du fichier.
    var fileWaitsForCleanText: String?
    let fileRelease = AsyncResult<Void>()
    var cleanTexts: [String] = []
    var cleanStartedBeforeFile: [Bool] = []
    var cleanAlternatives: [String?] = []
    var cleanLocal: [[LocalDivergence]] = []
    var localHearing: EarlyLocalHearing?
    var inserted: [String] = []
    var model: AppModel!

    init(verifyWithFile: Bool = true) throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("wispad-early-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var dependencies = AppDependencies()
        dependencies.skipsModelWhenReady = false
        dependencies.copyText = { _ in }
        dependencies.loadKey = { "fixture-" + $0 }
        dependencies.saveKey = { _, _ in true }
        dependencies.refreshKeys = { true }
        dependencies.requestMicrophone = { true }
        dependencies.captureContext = { [weak self] in
            let context = DictationContext()
            context.pid = 4_242
            context.bundleID = "com.example.fictif.editeur"
            context.appName = "Éditeur fictif"
            return (context, Task { @MainActor [weak self] in
                guard let self, self.holdContext else { return nil }
                return try? await self.contextRelease.value()
            })
        }
        dependencies.readWindow = { _ in nil }
        dependencies.makeCapture = { [audio] in audio }
        dependencies.makeLocalHearing = { [weak self] _ in self?.localHearing }
        dependencies.makeSession = { [stream] _ in stream }
        dependencies.transcribe = { [weak self] _, _ in
            if let self, self.fileWaitsForCleanText != nil {
                try await self.fileRelease.value()
            } else if let delay = self?.fileDelay, delay > 0 { try await Task.sleep(for: .seconds(delay)) }
            self?.finishedTranscriptionAt = Date()
            return self?.fileText ?? ""
        }
        dependencies.clean = { [weak self] text, request, _, enabled in
            let first = self?.cleanTexts.isEmpty == true
            self?.cleanTexts.append(text)
            self?.cleanStartedBeforeFile.append(self?.finishedTranscriptionAt == nil)
            self?.cleanAlternatives.append(request.alternativeTranscript)
            self?.cleanLocal.append(request.localDivergences)
            if self?.fileWaitsForCleanText == text { self?.fileRelease.resolve(.success(())) }
            if first, self?.holdPrepared == true { _ = try? await self?.preparedRelease.value() }
            guard enabled else { return CleanupOutcome(text: text) }
            if let clean = self?.cleanOverride { return await clean(text) }
            if let delay = self?.cleanDelay, delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
            self?.completedCleans += 1
            let usage = UsageEvent(api: .deepSeekCleanup, model: CleanupModel.deepSeek, costUSD: 0.00001)
            return CleanupOutcome(text: text.uppercased(), usage: usage)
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

    /// La personne parle, se tait, et le flux donne le texte qui va jusque-là.
    func pause(after text: String, waiting seconds: Double = 0.05) async {
        audio.speak(0.2)
        audio.pause()
        stream.text = text
        stream.onPartial?(text)
        stream.onSettled?(text)
        try? await Task.sleep(for: .seconds(seconds))
    }

    /// La parole reprend : le flux donne un texte plus long, encore provisoire.
    func resume(_ text: String) async {
        audio.speak(0.2)
        stream.onPartial?(text)
        try? await Task.sleep(for: .milliseconds(20))
    }

    /// Une pause simulée ne prouve pas que sa préparation a pu démarrer sous la charge des autres suites.
    /// Attendre l'événement avant de reprendre la parole ; la limite du test annule cette attente en cas de défaut.
    func waitForPreparation(of text: String) async throws {
        while !cleanTexts.contains(text) { try await Task.sleep(for: .milliseconds(10)) }
    }

    func trace() throws -> DictationTrace {
        try #require(try model.store.recentTraces(limit: 1).first)
    }

    func cleanupCount() -> Int {
        model.usage.filter { $0.api == .deepSeekCleanup }.count
    }

    func dispose() {
        fileRelease.resolve(.success(()))
        preparedRelease.resolve(.success(()))
        contextRelease.resolve(.success(nil))
        model.coordinator.cancel()
        try? FileManager.default.removeItem(at: directory)
    }
}

@MainActor
@Suite(.serialized)
struct EarlyCorrectionTests {
    /// Une pause prépare le texte s'il porte au moins trois mots nouveaux ; en dessous, l'arrêt s'en charge.
    @Test(.timeLimit(.minutes(1))) func aPausePreparesOnlyThreeNewWordsOrMore() async throws {
        let f = try EarlyFixture(verifyWithFile: false)
        defer { f.dispose() }
        await f.model.coordinator.begin(.toggle)
        await f.pause(after: "Le train")
        #expect(f.cleanTexts.isEmpty)
        await f.pause(after: "Le train part demain")
        try await f.waitForPreparation(of: "Le train part demain")
        await f.pause(after: "Le train part demain matin")
        #expect(f.cleanTexts == ["Le train part demain"])
        let last = "Le train part demain matin de la gare du nord"
        await f.pause(after: last)
        try await f.waitForPreparation(of: last)
        await f.model.coordinator.end()
        #expect(f.cleanTexts == ["Le train part demain", last])
        #expect(f.inserted == [last.uppercased()])
        #expect(try f.trace().preparations?.map(\.reason) == [.pause, .pause])
        #expect(try f.trace().preparations?.map(\.fate) == [.otherText, .used])
    }

    /// Une pause après « la » ou « et » : la phrase n'est pas finie, l'appel serait perdu. Le mot attendu la relance.
    @Test(.timeLimit(.minutes(1))) func aPauseThatCallsForAnotherWordPreparesNothing() async throws {
        let f = try EarlyFixture(verifyWithFile: false)
        defer { f.dispose() }
        await f.model.coordinator.begin(.toggle)
        await f.pause(after: "On a repeint le couloir et la.")
        #expect(f.cleanTexts.isEmpty)
        await f.pause(after: "On a repeint le couloir et la cuisine.")
        try await f.waitForPreparation(of: "On a repeint le couloir et la cuisine.")
        #expect(f.cleanTexts == ["On a repeint le couloir et la cuisine."])
    }

    /// La pause est celle du micro : un texte déclaré final par le flux en pleine phrase ne prépare rien (380 appels sur
    /// 386 partaient ainsi pour rien, du 18 au 21 décembre 2026).
    @Test(.timeLimit(.minutes(1))) func aSettledTextInTheMiddleOfSpeechPreparesNothing() async throws {
        let f = try EarlyFixture(verifyWithFile: false)
        defer { f.dispose() }
        await f.model.coordinator.begin(.toggle)
        f.audio.speak(1)
        f.stream.onSettled?("Le train part demain matin.")
        try await Task.sleep(for: .milliseconds(600))
        #expect(f.cleanTexts.isEmpty)
        // Le micro se tait et le flux n'a rien d'autre à dire : le texte connu part au bout de l'attente.
        f.audio.pause()
        try await f.waitForPreparation(of: "Le train part demain matin.")
    }

    /// Un seul appel en vol : un mot nouveau annule celui qui n'a plus de sens, et la pause en relance un.
    @Test(.timeLimit(.minutes(1))) func aNewWordDuringThePauseReplacesTheCallInFlight() async throws {
        let f = try EarlyFixture(verifyWithFile: false)
        defer { f.dispose() }
        let cancelled = AsyncResult<Void>()
        f.cleanOverride = { text in
            if text == "Le train part demain" {
                do { try await Task.sleep(for: .seconds(50)) } catch { cancelled.resolve(.success(())) }
            }
            return EndFixture.corrected(text)
        }
        await f.model.coordinator.begin(.toggle)
        await f.pause(after: "Le train part demain")
        try await f.waitForPreparation(of: "Le train part demain")
        f.stream.text = "Le train part demain matin"
        f.stream.onPartial?(f.stream.text)
        try await cancelled.value()
        try await f.waitForPreparation(of: f.stream.text)
        await f.model.coordinator.end()
        #expect(f.cleanTexts == ["Le train part demain", "Le train part demain matin"])
        #expect(f.inserted == ["LE TRAIN PART DEMAIN MATIN"])
        #expect(try f.trace().preparations?.map(\.fate) == [.newWords, .used])
    }

    /// Le flux final pose un « ? » là où la préparation avait un point : elle ne sert pas.
    @Test(.timeLimit(.minutes(1))) func aQuestionFoundAtTheEndIsNotAnsweredByAStatement() async throws {
        let f = try EarlyFixture(verifyWithFile: false)
        defer { f.dispose() }
        await f.model.coordinator.begin(.toggle)
        await f.pause(after: "Tu viens demain.")
        try await f.waitForPreparation(of: "Tu viens demain.")
        f.stream.text = "Tu viens demain ?"
        await f.model.coordinator.end()
        #expect(f.cleanTexts == ["Tu viens demain.", "Tu viens demain ?"])
        #expect(f.inserted == ["TU VIENS DEMAIN ?"])
    }

    /// Une préparation restée sans réponse à une pause est refaite à l'arrêt.
    @Test(.timeLimit(.minutes(1))) func aPreparationThatFailedDuringSpeechIsTriedAgainAtRelease() async throws {
        let f = try EarlyFixture(verifyWithFile: false)
        defer { f.dispose() }
        f.cleanOverride = { [weak f] text in
            guard f?.cleanTexts.count == 1 else { return EndFixture.corrected(text) }
            return CleanupOutcome(text: text, usage: UsageEvent(api: .deepSeekCleanup, model: CleanupModel.deepSeek, costUSD: nil,
                                                               succeeded: false, failureCause: .offline))
        }
        await f.model.coordinator.begin(.toggle)
        await f.pause(after: "Le train part demain.")
        try await f.waitForPreparation(of: "Le train part demain.")
        try await Task.sleep(for: .milliseconds(50))
        await f.model.coordinator.end()
        #expect(f.cleanTexts == ["Le train part demain.", "Le train part demain."])
        #expect(f.inserted == ["LE TRAIN PART DEMAIN."])
    }

    /// Seconde écoute sur le Mac : ses passages divergents accompagnent la correction faite à l'arrêt, puis elle se
    /// clôt. Sans elle, la correction ne change pas (tous les autres tests).
    @Test func theSecondHearingJoinsTheCorrectionAtRelease() async throws {
        let f = try EarlyFixture()
        defer { f.dispose() }
        let local = EarlyLocalHearing("Il fait noir le matin dans la grange du haut, si t'as un souci, tu vois.")
        f.localHearing = local
        f.fileText = "Il fait voir le matin dans la grange du haut, c'est un souci, tu vois."
        await f.model.coordinator.begin(.pushToTalk)
        f.stream.onPartial?(f.fileText)
        f.stream.text = f.fileText
        try? await Task.sleep(nanoseconds: 50_000_000)
        await f.model.coordinator.end()

        #expect(f.cleanTexts == [f.fileText])
        #expect(f.cleanLocal.last?.map(\.local) == ["fait noir le", "haut, si t'as un"])
        #expect(try f.trace().localPassages == 2)
        #expect(local.finished)
    }

    @Test func worksWithoutFileVerificationToo() async throws {
        let f = try EarlyFixture(verifyWithFile: false)
        defer { f.dispose() }
        await f.model.coordinator.begin(.toggle)
        await f.pause(after: "Bonjour à tous")
        await f.model.coordinator.end()

        #expect(f.cleanTexts == ["Bonjour à tous"])
        #expect(f.inserted == ["BONJOUR À TOUS"])
        let trace = try f.trace()
        #expect(trace.earlyCorrectionUsed == true)
        // La trace dit pourquoi l'appel est parti, quand, et qu'il a servi : jamais son texte.
        #expect(trace.preparations?.map(\.reason) == [.pause])
        #expect(trace.preparations?.map(\.fate) == [.used])
        #expect((trace.preparations?.first?.startMs ?? 0) < 0)
    }

    /// Pas de pause : la correction part à l'arrêt sur ce qui a été entendu, pendant que le flux finalise.
    @Test func speechThatResumesRightAwayIsCorrectedAtRelease() async throws {
        let f = try EarlyFixture()
        defer { f.dispose() }
        f.fileText = "Bonjour à tous"
        await f.model.coordinator.begin(.toggle)
        f.stream.onSettled?("Bonjour")
        f.stream.onPartial?("Bonjour à tous")
        f.stream.text = "Bonjour à tous"
        try? await Task.sleep(nanoseconds: 450_000_000)
        await f.model.coordinator.end()

        #expect(f.cleanTexts == ["Bonjour à tous"])
        #expect(f.inserted == ["BONJOUR À TOUS"])
        #expect(f.cleanupCount() == 1)
    }

    /// Le meilleur texte connu part à l'arrêt, sans attendre le texte final : s'il est le même, au point près, il sert.
    @Test func thePartialPreparedAtReleaseServesTheSameFinalText() async throws {
        let f = try EarlyFixture()
        defer { f.dispose() }
        f.fileText = "On se voit mardi"
        f.stream.finishDelay = 0.3
        var startedBeforeFinal: [String] = []
        f.stream.onFinish = { startedBeforeFinal = f.cleanTexts }
        await f.model.coordinator.begin(.pushToTalk)
        f.stream.onPartial?("On se voit mardi")
        f.stream.text = "On se voit mardi."
        try? await Task.sleep(nanoseconds: 50_000_000)
        await f.model.coordinator.end()

        #expect(startedBeforeFinal == ["On se voit mardi"])
        #expect(f.cleanTexts == ["On se voit mardi"])
        #expect(f.inserted == ["ON SE VOIT MARDI"])
        #expect(f.cleanupCount() == 1)
        #expect(try f.trace().preparations?.map(\.reason) == [.release])
    }

    /// Le texte final apporte les derniers mots : il a sa propre correction, celle de l'arrêt ne sert pas.
    @Test func aFinalTextThatAddsWordsGetsItsOwnCorrection() async throws {
        let f = try EarlyFixture()
        defer { f.dispose() }
        f.fileText = "Bonjour à tous"
        f.fileWaitsForCleanText = f.fileText
        await f.model.coordinator.begin(.pushToTalk)
        f.stream.onPartial?("Bonjour à")
        f.stream.text = "Bonjour à tous"
        try? await Task.sleep(nanoseconds: 50_000_000)
        await f.model.coordinator.end()

        #expect(f.cleanTexts == ["Bonjour à", "Bonjour à tous"])
        #expect(f.inserted == ["BONJOUR À TOUS"])
        #expect(try f.trace().preparations?.map(\.reason) == [.release, .final])
        #expect(try f.trace().preparations?.last?.fate == .used)
    }

    @Test func wordsAddedAfterAPauseAreIncludedInTheDefinitiveCorrection() async throws {
        let f = try EarlyFixture()
        defer { f.dispose() }
        f.fileText = "Bonjour à tous et merci"
        await f.model.coordinator.begin(.toggle)
        await f.pause(after: "Bonjour à tous")
        f.stream.onPartial?("Bonjour à tous et merci")
        f.stream.text = "Bonjour à tous et merci"
        try? await Task.sleep(nanoseconds: 50_000_000)
        await f.model.coordinator.end()

        #expect(f.cleanTexts == ["Bonjour à tous", "Bonjour à tous et merci"])
        #expect(f.inserted == ["BONJOUR À TOUS ET MERCI"])
        try? await Task.sleep(nanoseconds: 100_000_000)
        #expect(f.cleanupCount() == 2)
        let trace = try f.trace()
        #expect(trace.earlyCorrections == 2)
        #expect(trace.earlyCorrectionUsed == true)
        #expect(trace.preparations?.map(\.fate) == [.otherText, .used])
    }

    @Test(.timeLimit(.minutes(1))) func resumedSpeechCancelsTheOldCorrectionWithoutPausingDeepSeek() async throws {
        let f = try EarlyFixture()
        defer { f.dispose() }
        let fragment = "Le train attend."
        let final = "Le train attend depuis cinq minutes."
        let obsoleteCancelled = AsyncResult<Void>()
        f.fileText = final
        f.cleanOverride = { text in
            var timeout = UsageEvent(api: .deepSeekCleanup, model: CleanupModel.deepSeek, costUSD: nil, succeeded: false)
            timeout.failureCause = .timeout
            if text == fragment {
                do { try await Task.sleep(for: .seconds(20)) } catch { obsoleteCancelled.resolve(.success(())) }
                // Le délai peut expirer en même temps que l'annulation ; l'appel reste dans les comptes.
                return CleanupOutcome(text: text, usage: timeout)
            }
            let relay = UsageEvent(api: .openAICleanup, model: "correcteur-relais-fictif", costUSD: nil, succeeded: true)
            return CleanupOutcome(text: text.uppercased(), usage: relay, failedUsages: [timeout], fallback: "OpenAI")
        }
        await f.model.coordinator.begin(.toggle)
        await f.pause(after: fragment)
        try await f.waitForPreparation(of: fragment)
        f.stream.onPartial?(final)
        f.stream.text = final
        try await obsoleteCancelled.value()
        await f.model.coordinator.end()

        #expect(f.cleanTexts == [fragment, final])
        #expect(f.inserted == [final.uppercased()])
        #expect(f.cleanupCount() == 2)
        #expect(f.model.usage.filter { $0.api == .openAICleanup }.count == 1)
        #expect(!f.model.health.isDown(ServiceHealth.correction(.deepSeekCleanup)))
    }

    @Test func cancelledPreparedDictationAccountsItsSinglePreparation() async throws {
        let f = try EarlyFixture()
        defer { f.dispose() }
        await f.model.coordinator.begin(.toggle)
        await f.pause(after: "Bonjour à tous")
        f.model.coordinator.cancel()
        try? await Task.sleep(nanoseconds: 100_000_000)

        #expect(f.inserted.isEmpty)
        #expect(f.cleanupCount() == 1)
    }

    @Test func noCorrectionIsPreparedWhenCorrectionIsOff() async throws {
        let f = try EarlyFixture()
        defer { f.dispose() }
        f.model.settings.cleanupEnabled = false
        f.fileText = "Bonjour à tous"
        await f.model.coordinator.begin(.toggle)
        await f.pause(after: "Bonjour à tous")
        #expect(f.cleanTexts.isEmpty)
        await f.model.coordinator.end()
        #expect(f.inserted == ["Bonjour à tous"])
    }
}

@MainActor
@Suite(.serialized)
struct CorrectionBudgetTests {
    @Test(.timeLimit(.minutes(1))) func aLaterSettledSegmentKeepsItsPreparationDuringFinalization() async throws {
        let f = try EarlyFixture()
        defer { f.dispose() }
        f.fileText = "Le colis part demain matin"
        f.fileDelay = 0.5
        await f.model.coordinator.begin(.toggle)
        await f.pause(after: "Le colis part")
        try await f.waitForPreparation(of: "Le colis part")
        await f.pause(after: f.fileText)
        f.stream.finishDelay = 0.3
        var preparedBeforeFinal: [String] = []
        f.stream.onFinish = { preparedBeforeFinal = f.cleanTexts }
        await f.model.coordinator.end()
        #expect(preparedBeforeFinal == ["Le colis part", f.fileText])
        #expect(f.inserted == [f.fileText.uppercased()])
        #expect(f.cleanupCount() == 2)
    }

    /// Depuis le 2 novembre 2026, la vitesse passe avant l'économie d'un appel : un flux final différent du texte préparé
    /// au relâchement est préparé lui aussi, puis le fichier, s'il dit encore autre chose, est corrigé à son tour.
    @Test func aFinalStreamDifferentFromTheReleasePreparationIsPreparedToo() async throws {
        let f = try EarlyFixture()
        defer { f.dispose() }
        f.fileText = "Le colis rouge partira samedi."
        f.fileDelay = 0.3
        await f.model.coordinator.begin(.toggle)
        f.stream.onPartial?("Le train arrive demain.")
        f.stream.text = "La navette bleue arrive lundi."
        try await Task.sleep(for: .milliseconds(20))
        await f.model.coordinator.end()
        #expect(f.cleanTexts == ["Le train arrive demain.", "La navette bleue arrive lundi.", f.fileText])
        #expect(f.inserted == [f.fileText.uppercased()])
        let accounted = Date().addingTimeInterval(3)
        while f.cleanupCount() < 3, Date() < accounted { try await Task.sleep(for: .milliseconds(10)) }
        #expect(f.cleanupCount() == 3)
    }

    @Test(.timeLimit(.minutes(1))) func finalizedStreamOverlapsFileDespiteAnObsoletePausePreparation() async throws {
        let f = try EarlyFixture()
        defer { f.dispose() }
        f.fileDelay = 0.3
        f.fileText = "Le colis part demain matin"
        f.fileWaitsForCleanText = f.fileText
        await f.model.coordinator.begin(.toggle)
        await f.pause(after: "Le colis part")
        try await f.waitForPreparation(of: "Le colis part")
        await f.resume("Le colis part demain")
        f.stream.text = f.fileText
        await f.model.coordinator.end()
        #expect(f.cleanTexts == ["Le colis part", "Le colis part demain", f.fileText])
        #expect(f.cleanStartedBeforeFile == [true, true, true])
        #expect(f.inserted == [f.fileText.uppercased()])
        #expect(f.cleanupCount() == 3)
    }

    /// Le 2 novembre 2026 : texte ponctué préparé au relâchement, puis derniers mots arrivés dans le flux final. Le texte
    /// final se prépare aussitôt, avant le fichier, et c'est lui qui est collé, sans correction en série.
    @Test func wordsArrivingAfterTheReleasePreparationArePreparedBeforeTheFile() async throws {
        let f = try EarlyFixture()
        defer { f.dispose() }
        f.fileDelay = 0.3
        f.fileText = "Le colis part. Demain matin."
        f.fileWaitsForCleanText = f.fileText
        await f.model.coordinator.begin(.toggle)
        f.stream.onPartial?("Le colis part.")
        f.stream.text = f.fileText
        f.stream.finishDelay = 0.08
        try await Task.sleep(for: .milliseconds(20))
        await f.model.coordinator.end()
        #expect(f.cleanTexts == ["Le colis part.", f.fileText])
        #expect(f.cleanStartedBeforeFile == [true, true])
        #expect(f.inserted == [f.fileText.uppercased()])
        let accounted = Date().addingTimeInterval(3)
        while f.cleanupCount() < 2, Date() < accounted { try await Task.sleep(for: .milliseconds(10)) }
        #expect(f.cleanupCount() == 2)
        #expect(try f.trace().earlyCorrectionUsed == true)
    }

    @Test func finalizedStreamStartsCorrectionWhileFileIsPendingDespiteStalePartial() async throws {
        let f = try EarlyFixture()
        defer { f.dispose() }
        f.fileDelay = 0.3
        f.fileText = "Le colis part demain matin"
        f.fileWaitsForCleanText = f.fileText
        f.stream.text = f.fileText
        await f.model.coordinator.begin(.toggle)
        f.stream.onPartial?("Le colis")
        try await Task.sleep(for: .milliseconds(20))
        await f.model.coordinator.end()
        #expect(f.cleanTexts == ["Le colis", f.fileText])
        #expect(f.cleanStartedBeforeFile == [true, true])
        #expect(f.inserted == [f.fileText.uppercased()])
    }

    /// Pauses rapprochées d'un mot à l'autre : aucune série d'appels, une seule préparation tant que trois mots ne sont
    /// pas nouveaux.
    @Test(.timeLimit(.minutes(1))) func hesitatingWordByWordDoesNotStartASeriesOfCalls() async throws {
        let f = try EarlyFixture(verifyWithFile: false)
        defer { f.dispose() }
        await f.model.coordinator.begin(.toggle)
        await f.pause(after: "Le train arrive")
        try await f.waitForPreparation(of: "Le train arrive")
        for text in ["Le train arrive demain", "Le train arrive demain matin"] {
            await f.pause(after: text)
            #expect(f.cleanTexts == ["Le train arrive"])
        }
        await f.model.coordinator.end()
        #expect(f.cleanTexts == ["Le train arrive", "Le train arrive demain matin"])
        #expect(f.inserted == ["LE TRAIN ARRIVE DEMAIN MATIN"])
        #expect(f.cleanupCount() == 2)
        #expect(try f.trace().earlyCorrections == 2)
    }

    @Test func finalPauseReusesACompletedCorrectionWithoutAnotherNetworkWait() async throws {
        let f = try EarlyFixture()
        defer { f.dispose() }
        f.cleanDelay = 0.45
        f.fileDelay = 0.22
        f.stream.finishDelay = 0.08
        f.fileText = "Le colis part demain matin"
        await f.model.coordinator.begin(.toggle)
        await f.pause(after: f.fileText, waiting: 0.9)
        let prepared = Date().addingTimeInterval(3)
        while f.completedCleans == 0, Date() < prepared { try await Task.sleep(for: .milliseconds(10)) }
        #expect(f.completedCleans == 1)
        await f.model.coordinator.end()
        // Déjà terminée avant l'arrêt, et seule : la fin de dictée n'attend aucune correction.
        #expect(f.cleanTexts == [f.fileText])
        #expect(f.completedCleans == 1)
        #expect(try f.trace().preparations?.map(\.fate) == [.used])
        #expect(f.inserted == [f.fileText.uppercased()])
        #expect(f.cleanupCount() == 1)
    }

    @Test func repeatedSettledNotificationsDoNotPostponeTheSamePreparation() async throws {
        let f = try EarlyFixture()
        defer { f.dispose() }
        f.fileText = "Le colis part demain matin"
        await f.model.coordinator.begin(.toggle)
        f.audio.pause()
        for _ in 0..<8 {
            f.stream.text = f.fileText
            f.stream.onSettled?(f.fileText)
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(f.cleanTexts == [f.fileText])
        await f.model.coordinator.end()
        #expect(f.cleanupCount() == 1)
    }

    /// La pause attend le texte suivant : si la voix reprend avant lui, ou si la dictée est annulée, rien ne part.
    @Test func resumedSpeechAndCancellationSendNothingForThePauseThatWasWaiting() async throws {
        let f = try EarlyFixture()
        defer { f.dispose() }
        await f.model.coordinator.begin(.toggle)
        f.stream.onPartial?("Le colis part demain")
        try await Task.sleep(for: .milliseconds(20))
        f.audio.pause()
        try await Task.sleep(for: .milliseconds(20))
        f.audio.speak(0.1)
        try await Task.sleep(for: .milliseconds(600))
        #expect(f.cleanTexts.isEmpty)
        f.audio.pause()
        try await Task.sleep(for: .milliseconds(20))
        f.model.coordinator.cancel()
        try await Task.sleep(for: .milliseconds(600))
        #expect(f.cleanTexts.isEmpty)
        #expect(f.inserted.isEmpty)
    }

    /// Le fichier retrouve le texte de l'arrêt alors que le flux final s'en était écarté : sa correction est déjà faite.
    @Test func aFileThatMatchesTheTextOfTheReleaseReusesItsCorrection() async throws {
        let f = try EarlyFixture()
        defer { f.dispose() }
        f.fileDelay = 0.2
        f.fileText = "Le colis rouge partira samedi matin"
        await f.model.coordinator.begin(.toggle)
        f.stream.onPartial?(f.fileText)
        f.stream.text = "Le colis rouge partira demain matin en gare"
        f.fileWaitsForCleanText = f.stream.text
        try await Task.sleep(for: .milliseconds(20))
        await f.model.coordinator.end()
        #expect(f.cleanTexts == [f.fileText, f.stream.text])
        #expect(f.inserted == [f.fileText.uppercased()])
        #expect(f.cleanupCount() == 2)
        #expect(try f.trace().earlyCorrectionUsed == true)
        #expect(try f.trace().transcriptChoice == .diverged)
    }

    @Test(.timeLimit(.minutes(1))) func fileCanReuseTheFirstPreparationWhileTheReleasePreparationIsPending() async throws {
        let f = try EarlyFixture()
        defer { f.dispose() }
        f.fileText = "Le colis rouge partira samedi matin"
        let final = "Le train arrive demain matin en gare"
        f.cleanOverride = { [weak f] text in
            if text == final { _ = try? await f?.preparedRelease.value() }
            f?.completedCleans += 1
            return EndFixture.corrected(text)
        }
        await f.model.coordinator.begin(.toggle)
        await f.pause(after: f.fileText)
        while f.completedCleans == 0 { try await Task.sleep(for: .milliseconds(10)) }
        try await Task.sleep(for: .milliseconds(50))
        await f.resume(final)
        f.stream.text = final
        f.fileWaitsForCleanText = final
        // La préparation de l'arrêt reste bloquée : une fin de dictée qui l'attendrait ne rendrait jamais la main.
        await f.model.coordinator.end()
        #expect(f.inserted == [f.fileText.uppercased()])
        #expect(f.cleanTexts == [f.fileText, final])
        f.preparedRelease.resolve(.success(()))
        let accounted = Date().addingTimeInterval(3)
        while f.cleanupCount() < 2, Date() < accounted { try await Task.sleep(for: .milliseconds(10)) }
        #expect(f.cleanupCount() == 2)
        #expect(try f.trace().earlyCorrectionUsed == true)
        #expect(try f.trace().earlyCorrections == 2)
    }

    @Test func cancellationWhileReadingContextNeverStartsAPaidCorrection() async throws {
        let f = try EarlyFixture(verifyWithFile: false)
        defer { f.dispose() }
        f.holdContext = true
        f.stream.finishDelay = 0.2
        await f.model.coordinator.begin(.toggle)
        f.stream.onPartial?("Le train arrive demain")
        f.stream.text = "Le train arrive demain"
        try await Task.sleep(for: .milliseconds(20))
        let end = try #require(f.model.coordinator.endCapture())
        try await Task.sleep(for: .milliseconds(30))
        f.model.coordinator.cancel()
        f.contextRelease.resolve(.success(nil))
        await end.value
        #expect(f.cleanTexts.isEmpty)
        #expect(f.inserted.isEmpty)
        #expect(f.cleanupCount() == 0)
    }

    @Test(.timeLimit(.minutes(1))) func obsoletePreparationCannotBlockTheSelectedText() async throws {
        let f = try EarlyFixture()
        defer { f.dispose() }
        f.fileDelay = 0.15
        f.fileText = "Le colis rouge partira samedi matin"
        f.holdPrepared = true
        await f.model.coordinator.begin(.toggle)
        f.stream.onPartial?("Le train arrive demain matin")
        f.stream.text = "Le train arrive demain matin en gare"
        try await Task.sleep(for: .milliseconds(20))
        let end = try #require(f.model.coordinator.endCapture())
        // Collée alors que la préparation est encore bloquée : la correction définitive ne l'attend pas.
        while f.inserted.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        #expect(f.inserted == [f.fileText.uppercased()])
        #expect(f.cleanTexts == ["Le train arrive demain matin", f.stream.text, f.fileText])
        f.preparedRelease.resolve(.success(()))
        await end.value
        let accounted = Date().addingTimeInterval(2)
        while f.cleanupCount() < 3, Date() < accounted { try await Task.sleep(for: .milliseconds(10)) }
        #expect(f.cleanupCount() == 3)
        #expect(try f.trace().calls.filter { $0.api == .deepSeekCleanup }.count == 3)
    }
}
