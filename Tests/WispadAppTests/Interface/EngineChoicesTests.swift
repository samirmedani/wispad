import Foundation
import LocalVoice
import Testing
@testable import WispadApp
@testable import WispadCore

/// Modèle de test de Moteurs : clés fictives en mémoire, jamais lues dans un coffre ni vérifiées.
@MainActor
private final class ProvidersFixture {
    let directory: URL
    var model: AppModel!
    /// Clés enregistrées, par compte.
    var stored: [String: String]
    /// Commande de coffre à confirmer : aucune clé n'est lue d'ici là.
    var commandToConfirm: KeyCommand?
    var keysReadable = true

    init(keys accounts: [String] = ["xai", "openai", "deepseek"], store: KeyStoreKind = .file) throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("wispad-providers-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        stored = Dictionary(uniqueKeysWithValues: accounts.map { ($0, "fixture-" + $0) })
        var dependencies = AppDependencies()
        dependencies.keyStore = store
        dependencies.loadKey = { [weak self] account in self?.stored[account] }
        dependencies.saveKey = { [weak self] account, key in
            self?.stored[account] = key
            return true
        }
        dependencies.refreshKeys = { [weak self] in self?.keysReadable == true }
        dependencies.keyCommandToConfirm = { [weak self] in self?.commandToConfirm }
        dependencies.makeVoice = { url in MainActor.assumeIsolated { FakeVoice.engine(in: url) } }
        dependencies.copyText = { _ in }
        dependencies.requestMicrophone = { false }
        model = try AppModel(supportDirectory: directory, settings: AppSettings(), dependencies: dependencies)
    }

    func dispose() {
        try? FileManager.default.removeItem(at: directory)
    }
}

/// Volet Moteurs : les choix demandent une clé active, et un service ne se secourt jamais lui-même.
@MainActor
struct EngineChoicesTests {
    /// Les choix du sélecteur gardent les règles des anciens menus.
    @Test func choicesKeepTheirRules() throws {
        let f = try ProvidersFixture(keys: ["xai", "deepseek"])
        defer { f.dispose() }
        // Voix : un fournisseur sans clé active ne se choisit pas.
        f.model.chooseVoice(.openAI, model: "gpt-live-transcribe")
        #expect(f.model.settings.provider == .xai)
        // Relais de la voix : l'autre fournisseur sans clé, seul « Aucun relais » se choisit.
        f.model.chooseVoiceRelay("gpt-live-transcribe")
        #expect(f.model.settings.voiceRelay.isEmpty)
        f.model.chooseVoiceRelay(AppSettings.voiceRelayOff)
        #expect(f.model.settings.voiceRelay == AppSettings.voiceRelayOff)
        // Relais de la correction : une clé active est exigée.
        f.model.chooseCleanupRelay(.openAIMini)
        #expect(f.model.settings.cleanupRelay == .automatic)
        f.model.chooseCleanupRelay(.grok)
        #expect(f.model.settings.cleanupRelay == .grok)
        // Correction : prendre le modèle du relais remet le relais sur « Aucun relais ».
        f.model.chooseCleanup(.grok)
        #expect(f.model.settings.cleanupChoice == .grok)
        #expect(f.model.settings.cleanupRelay == .off)
        // Correction : un modèle sans clé active ne se choisit pas ; « Automatique » toujours.
        f.model.chooseCleanup(.openAILuna)
        #expect(f.model.settings.cleanupChoice == .grok)
        f.model.chooseCleanup(.automatic)
        #expect(f.model.settings.cleanupChoice == .automatic)
    }

    /// Prendre pour la voix le fournisseur du relais : l'ancien modèle de voix devient le relais.
    @Test func takingTheRelayProviderForTheVoiceSwapsThem() async throws {
        let f = try ProvidersFixture()
        defer { f.dispose() }
        await f.model.refreshKeys()
        #expect(f.model.voiceRelayModel(for: .xai)?.id == "gpt-live-transcribe")
        f.model.chooseVoice(.openAI, model: "gpt-4o-mini-transcribe")
        #expect(f.model.settings.provider == .openAI)
        #expect(f.model.settings.liveModel == "gpt-4o-mini-transcribe")
        #expect(f.model.settings.voiceRelay == "grok-voice-transcribe-2.0")
    }

    /// Commande de coffre réglée hors de Wispad : l'écran et la dictée demandent de l'autoriser, au lieu de dire le coffre
    /// en panne.
    @Test func aCommandSetElsewhereAsksToBeConfirmed() async throws {
        let f = try ProvidersFixture(keys: [], store: .vault)
        defer { f.dispose() }
        f.keysReadable = false
        f.commandToConfirm = KeyCommand(kind: .remote, text: "coffre lire {name}")
        await f.model.refreshKeys()
        #expect(f.model.keyCommandToConfirm == f.commandToConfirm)
        #expect(await f.model.voiceProblem()?.message == "Autorise la commande qui lit tes clés dans Réglages › Moteurs.")
        f.commandToConfirm = nil
        await f.model.refreshKeys()
        #expect(f.model.keyCommandToConfirm == nil && !f.model.keysReachable)
    }

    /// Sur ce Mac, aucune clé n'est attendue ; en ligne, il en faut une.
    @Test func whatIsMissingDependsOnWhereTheVoiceGoes() throws {
        let f = try ProvidersFixture(keys: [])
        defer { f.dispose() }
        #expect(f.model.voiceObstacle == .noKey)
        f.model.settings.voiceSource = .mac
        #expect(f.model.voiceObstacle == .arriving(share: 0))
        f.model.settings.voiceSource = .online
        f.stored["xai"] = "fixture-xai"
        #expect(f.model.voiceObstacle == nil)
    }

    /// Le modèle conseillé reste « automatique », pour suivre les versions suivantes ; l'autre est retenu par son nom.
    @Test func theAdvisedModelStaysAutomatic() throws {
        let f = try ProvidersFixture(keys: [])
        defer { f.dispose() }
        let advised = VoiceModel.recommended(), other: VoiceModel = advised == .fast ? .precise : .fast
        #expect(f.model.chosenVoiceModel == advised)
        f.model.chooseVoiceModel(other)
        #expect(f.model.settings.voiceModelChoice == other.id && f.model.chosenVoiceModel == other)
        f.model.chooseVoiceModel(advised)
        #expect(f.model.settings.voiceModelChoice.isEmpty)
        // Voix en ligne : choisir un modèle ne télécharge rien.
        #expect(f.model.voice.activity == .idle)
    }

    /// Dépense : la réécoute coûte sans compter la même parole deux fois ; ce qui est gratuit ou vieux n'apparaît pas.
    @Test func spendingGroupsByServiceOverThirtyDays() {
        let now = Date()
        func voice(_ streaming: Bool, daysAgo: Double, seconds: Double) -> UsageEvent {
            .transcription(provider: .xai, streaming: streaming, model: "grok-voice-transcribe-2.0", audioSeconds: seconds, at: now.addingTimeInterval(-daysAgo * 86_400))
        }
        let events = [
            voice(true, daysAgo: 1, seconds: 3_600), voice(false, daysAgo: 1, seconds: 3_600), voice(true, daysAgo: 40, seconds: 3_600),
            UsageEvent(createdAt: now.addingTimeInterval(-60), api: .deepSeekCleanup, model: CleanupModel.deepSeek, costUSD: 0.02),
            UsageEvent(createdAt: now.addingTimeInterval(-60), api: .localCleanup, model: "llama", costUSD: 0),
        ]
        let spending = Spending.make(events, now: now)
        #expect(spending.lines.map(\.provider) == ["xAI", "DeepSeek"])
        #expect(abs(spending.lines[0].usd - 0.30) < 0.0001 && spending.lines[0].seconds == 3_600)
        #expect(abs(spending.total - 0.32) < 0.0001)
    }
}
