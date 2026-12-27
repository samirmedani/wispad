import Foundation
import LocalVoice
import os
import Testing
@testable import WispadApp
@testable import WispadCore

/// Dictée entière avec la voix sur ce Mac : moteur simulé, vrai enregistrement, ni micro ni réseau.
@MainActor
@Suite(.serialized)
struct DictationOnThisMacTests {
    /// Tout appel en ligne pour la voix est noté : il n'en faut aucun.
    @MainActor private final class Online { var calls: [String] = [] }

    private let online = Online()

    private func fixture(ready: [VoiceModel] = [.fast], received: Int64? = nil, error: VoiceModelDownloadError? = nil, keys: Bool = false,
                         said text: String = "On se voit demain à la gare.", fails: @escaping @Sendable () -> Bool = { false },
                         settings configure: @escaping (inout AppSettings) -> Void = { _ in },
                         dependencies adjust: @escaping (inout AppDependencies) -> Void = { _ in }) throws -> EndFixture {
        let online = online
        let f = try EndFixture(settings: {
            $0.voiceSource = .mac
            configure(&$0)
        }, dependencies: {
            $0.makeVoice = { FakeVoice.engine(in: $0, ready: ready, received: received, error: error, memory: 8_000_000_000, text: text, fails: fails) }
            $0.loadKey = { keys ? "fixture-" + $0 : nil }
            $0.makeSession = { _ in
                online.calls.append("flux")
                return EndStream()
            }
            $0.transcribe = { _, _ in
                online.calls.append("fichier")
                throw URLError(.notConnectedToInternet)
            }
            adjust(&$0)
        })
        f.audio.writesSound = true
        f.model.followVoice()
        return f
    }

    private func dictate(_ f: EndFixture) async {
        await f.coordinator.begin(.toggle)
        f.audio.speak(1)
        f.audio.pause()
        await f.coordinator.end()
    }

    @Test func theVoiceNeverLeavesThisMac() async throws {
        let f = try fixture()
        defer { f.dispose() }
        #expect(await f.model.voiceProblem() == nil)
        await dictate(f)

        #expect(f.inserted == ["On se voit demain à la gare."])
        #expect(online.calls.isEmpty && f.fileCalls.isEmpty && f.asked.isEmpty && f.model.usage.isEmpty)
        let record = try #require(f.model.history.first)
        #expect(record.provider == SpeechRequest.thisMac && record.model == VoiceModel.fast.id && record.providerLabel == "Ce Mac")
        let trace = try #require(try f.trace())
        #expect(trace.transcriptSource == .local && trace.transcriptChoice == .onThisMac && trace.calls.isEmpty)
        // Personne n'avait promis de relire : rien n'est annoncé comme une panne.
        #expect(trace.uncorrected == nil && f.coordinator.notice == nil && !f.coordinator.uncorrected)
    }

    /// Relecture coupée dans Réglages ou aucune clé : les mêmes finitions, sans rien envoyer ni signaler.
    @Test(arguments: [true, false])
    func thisMacTidiesTheTextEvenWithProofreadingOff(proofreads: Bool) async throws {
        let f = try fixture(keys: !proofreads, said: "Il reste, euh, vingt-cinq euros à payer virgule merci.", settings: { $0.cleanupEnabled = proofreads },
                            dependencies: { $0.clean = { await TextCleaner.clean(transcript: $0, request: $1, speech: $2, enabled: $3) } })
        defer { f.dispose() }
        await dictate(f)

        #expect(f.inserted == ["Il reste 25\u{00A0}€ à payer, merci."])
        #expect(online.calls.isEmpty && f.asked.isEmpty && f.model.usage.isEmpty && !f.coordinator.uncorrected)
    }

    /// Une clé suffit à faire relire le texte ; la voix reste ici.
    @Test func theTextIsStillProofreadWithAKey() async throws {
        let f = try fixture(keys: true)
        defer { f.dispose() }
        await dictate(f)
        #expect(f.inserted == ["ON SE VOIT DEMAIN À LA GARE."])
        #expect(online.calls.isEmpty)
    }

    /// Trois mots déjà propres : la clé est là, mais personne n'attend le modèle, et rien n'est annoncé comme une panne.
    @Test func aVeryShortCleanDictationDoesNotWaitForTheModel() async throws {
        let f = try fixture(keys: true, said: "Merci beaucoup.", dependencies: { $0.skipsModelWhenReady = true })
        defer { f.dispose() }
        await dictate(f)
        #expect(f.inserted == ["Merci beaucoup."])
        #expect(f.asked.isEmpty && f.model.usage.isEmpty && !f.coordinator.uncorrected)
    }

    /// Le modèle arrive : la bulle dit où il en est, rien ne s'ouvre et rien ne part en ligne, même avec une clé.
    @Test func whileTheVoiceArrivesTheBubbleSaysSo() async throws {
        let f = try fixture(ready: [], received: VoiceModel.fast.bytes * 45 / 100, keys: true)
        defer { f.dispose() }
        try await f.wait { f.model.voiceObstacle?.title.contains("45") == true }
        await f.coordinator.begin(.toggle)
        #expect(f.coordinator.phase == .idle && f.coordinator.notice?.hasPrefix("La voix s'installe : 45") == true)
        #expect(f.model.speechRequest(context: nil).isLocal && online.calls.isEmpty)
        #expect(try f.trace()?.outcome == .voiceUnavailable)
    }

    /// Le moteur s'interrompt pendant la dictée : l'enregistrement est écouté en entier.
    @Test func aBrokenSessionListensToTheRecording() async throws {
        let failures = OSAllocatedUnfairLock(initialState: 1)
        let f = try fixture(fails: { failures.withLock { left in
            left -= 1
            return left >= 0
        } })
        defer { f.dispose() }
        await dictate(f)
        #expect(f.inserted == ["On se voit demain à la gare."])
        #expect(online.calls.isEmpty)
    }

    /// Le moteur ne répond plus du tout : le son attend dans l'historique, et se retranscrit ici.
    @Test func aDeadEngineKeepsTheRecording() async throws {
        let broken = OSAllocatedUnfairLock(initialState: true)
        let f = try fixture(keys: true, fails: { broken.withLock { $0 } })
        defer { f.dispose() }
        await dictate(f)
        #expect(f.inserted.isEmpty && online.calls.isEmpty)
        let kept = try #require(f.model.history.first)
        #expect(kept.insertionStatus == InsertionStatus.transcriptionFailed.rawValue && kept.provider == SpeechRequest.thisMac)
        #expect(FileManager.default.fileExists(atPath: try #require(kept.audioPath)))

        broken.withLock { $0 = false }
        await f.coordinator.retranscribe(kept)
        #expect(f.model.history.first?.rawText == "On se voit demain à la gare.")
        #expect(online.calls.isEmpty && f.model.usage.allSatisfy { $0.api == .deepSeekCleanup })
    }

    @Test func aCancelledDictationIsRecoveredHere() async throws {
        let f = try fixture()
        defer { f.dispose() }
        await f.coordinator.begin(.toggle)
        f.audio.speak(1)
        f.coordinator.cancel()
        #expect(f.inserted.isEmpty)
        #expect(await f.coordinator.recoverCancelledDictation())
        #expect(f.inserted == ["On se voit demain à la gare."] && online.calls.isEmpty)
    }

    /// Consigne sur une sélection sans personne pour la suivre : c'est une dictée comme une autre.
    @Test func withoutAProofreaderACommandIsJustDictated() async throws {
        let f = try fixture(said: "Traduis ce texte en anglais.", dependencies: {
            $0.captureContext = {
                let context = DictationContext()
                context.pid = 4_242
                context.selectedText = "Un passage sélectionné."
                return (context, Task { nil })
            }
        })
        defer { f.dispose() }
        await dictate(f)
        #expect(f.inserted == ["Traduis ce texte en anglais."])
    }

    // MARK: - En secours d'un service en ligne

    /// Pas de connexion : ce Mac écoute dès le début, sans essayer le service.
    @Test func offlineThisMacTakesOver() async throws {
        let f = try fixture(keys: true, settings: {
            $0.voiceSource = .online
            $0.voiceRelay = AppSettings.voiceRelayMac
        }, dependencies: { $0.isOnline = { false } })
        defer { f.dispose() }
        await dictate(f)
        #expect(f.inserted == ["On se voit demain à la gare."])
        #expect(online.calls.isEmpty)
        #expect(f.model.history.first?.provider == SpeechRequest.thisMac)
    }

    /// Le service tombe pendant la dictée : l'enregistrement est écouté ici, et la bulle le dit une fois.
    @Test func aFailingServiceHandsOverToThisMac() async throws {
        let f = try fixture(keys: true, settings: {
            $0.voiceSource = .online
            $0.voiceRelay = AppSettings.voiceRelayMac
        }, dependencies: { $0.makeSession = { _ in FailingStream() } })
        defer { f.dispose() }
        await dictate(f)
        #expect(f.inserted == ["ON SE VOIT DEMAIN À LA GARE."])
        #expect(online.calls == ["fichier"])
        #expect(f.coordinator.notice == "xAI ne répond pas : ce Mac prend le relais.")
    }

    @Test func switchingOnlineKeepsTheModelAsASpare() throws {
        let f = try fixture()
        defer { f.dispose() }
        f.model.chooseVoiceSource(.online)
        #expect(f.model.settings.voiceRelay == AppSettings.voiceRelayMac && f.model.needsLocalVoice)
        f.model.chooseVoiceRelay(AppSettings.voiceRelayOff)
        #expect(!f.model.needsLocalVoice)
        // Un choix déjà fait n'est jamais remplacé.
        f.model.chooseVoiceSource(.mac)
        f.model.chooseVoiceSource(.online)
        #expect(f.model.settings.voiceRelay == AppSettings.voiceRelayOff)
    }

    // MARK: - Passer d'un service en ligne à ce Mac

    /// Moteur dont le téléchargement finit quand le test l'ouvre.
    private func arriving(_ gate: TestBox<Bool>, asked: TestBox<[String]>) -> @MainActor @Sendable (URL) -> VoiceEngine {
        { folder in
            VoiceEngine(directory: folder, host: FakeVoice.host("On se voit demain à la gare."), memory: 34_000_000_000,
                        freeSpace: { _ in 200_000_000_000 }) { model, _, progress in
                asked.update { $0.append(model.id) }
                progress(model.bytes / 2)
                while !gate.value { try await Task.sleep(for: .milliseconds(5)) }
                return try FakeVoice.install(model, in: folder)
            }
        }
    }

    /// Rien ne s'arrête : on dicte en ligne jusqu'à ce que le modèle s'ouvre, puis la voix reste ici.
    @Test func movingHereNeverInterruptsDictation() async throws {
        let gate = TestBox(false), asked = TestBox<[String]>([])
        let voice = arriving(gate, asked: asked)
        let f = try fixture(ready: [], keys: true, settings: { $0.voiceSource = .online }, dependencies: { $0.makeVoice = { url in MainActor.assumeIsolated { voice(url) } } })
        defer { f.dispose() }
        #expect(!f.model.needsLocalVoice)
        f.model.chooseVoiceSource(.mac)
        #expect(f.model.settings.voiceSource == .online && f.model.settings.voiceMovesHere)
        #expect(f.model.chosenVoiceSource == .mac && f.model.needsLocalVoice)
        #expect(!f.model.speechRequest(context: nil).isLocal && f.model.voiceObstacle == nil)
        #expect(await f.model.voiceProblem() == nil)
        try await f.wait { asked.value == [VoiceModel.precise.id] }

        gate.update { $0 = true }
        try await f.wait { f.model.settings.voiceSource == .mac }
        #expect(!f.model.settings.voiceMovesHere && f.model.voice.active == .precise)
        #expect(f.coordinator.notice == "Ta voix reste maintenant sur ce Mac.")
        await dictate(f)
        #expect(f.inserted == ["ON SE VOIT DEMAIN À LA GARE."] && online.calls.isEmpty)
    }

    /// Wispad s'est fermé entre l'arrivée du modèle et son ouverture : la bascule se finit au lancement suivant.
    @Test func aMoveIsFinishedAtTheNextLaunch() async throws {
        let f = try fixture(ready: [.precise], keys: true, settings: {
            $0.voiceSource = .online
            $0.voiceMovesHere = true
        })
        defer { f.dispose() }
        try await f.wait { f.model.settings.voiceSource == .mac && !f.model.settings.voiceMovesHere }
    }

    @Test func changingOnesMindStopsTheMove() async throws {
        let gate = TestBox(false), asked = TestBox<[String]>([])
        let voice = arriving(gate, asked: asked)
        let f = try fixture(ready: [], keys: true, settings: { $0.voiceSource = .online }, dependencies: { $0.makeVoice = { url in MainActor.assumeIsolated { voice(url) } } })
        defer { f.dispose() }
        f.model.chooseVoiceSource(.mac)
        try await f.wait { asked.value.count == 1 }
        f.model.chooseVoiceSource(.online)
        #expect(f.model.settings.voiceSource == .online && !f.model.settings.voiceMovesHere && !f.model.needsLocalVoice)
        #expect(f.model.voice.activity == .idle && f.model.settings.voiceRelay != AppSettings.voiceRelayMac)
    }

    /// Sans clé, rien d'autre ne permet de dicter : ce Mac tout de suite, et le modèle rapide d'abord.
    @Test func withoutAKeyTheMoveIsImmediate() async throws {
        let gate = TestBox(false), asked = TestBox<[String]>([])
        let voice = arriving(gate, asked: asked)
        let f = try fixture(ready: [], settings: { $0.voiceSource = .online }, dependencies: { $0.makeVoice = { url in MainActor.assumeIsolated { voice(url) } } })
        defer { f.dispose() }
        f.model.chooseVoiceSource(.mac)
        #expect(f.model.settings.voiceSource == .mac && !f.model.settings.voiceMovesHere)
        try await f.wait { asked.value == [VoiceModel.fast.id] }
    }

    /// Proposé une fois, à qui dictait en ligne avant la 1.0, jamais à une nouvelle installation.
    @Test func theOfferComesOnce() throws {
        let f = try fixture(ready: [], keys: true, settings: {
            $0.voiceSource = .online
            $0.voiceOfferAnswered = false
        })
        defer { f.dispose() }
        #expect(f.model.offersVoiceHere)
        f.model.declineVoiceHere()
        #expect(!f.model.offersVoiceHere && !f.model.needsLocalVoice)
        f.model.settings.voiceOfferAnswered = false
        f.model.chooseVoiceSource(.mac)
        #expect(!f.model.offersVoiceHere && f.model.settings.voiceOfferAnswered)
        #expect(AppSettings.firstInstall.voiceOfferAnswered && !AppSettings.existingInstallDefaults.voiceOfferAnswered)
    }

    @Test func theLikelyLanguageIsTheFirstOneTheModelKnows() {
        #expect(AppModel.likelyLanguage(["fr-CA", "en-US"]) == "fr")
        #expect(AppModel.likelyLanguage(["sv-SE", "de-DE"]) == "de")
        #expect(AppModel.likelyLanguage(["sv-SE"]) == nil)
    }
}

private final class FailingStream: SpeechStreaming, @unchecked Sendable {
    var onPartial: (@Sendable (String) -> Void)?
    func start() async throws { throw URLError(.cannotConnectToHost) }
    func send(_ data: Data) {}
    func finish() async throws -> StreamFinish { throw URLError(.cannotConnectToHost) }
    func cancel() {}
}
