import Foundation
import Testing
@testable import WispadApp
import WispadCore

struct DedicatedVaultKeysTests {
    @Test func productionProvidersNeverFallBackToSharedOrBenchmarkKeys() {
        #expect(APIKeys.Vault.names(for: ProviderID.xai.rawValue) == ["WISPAD_XAI_API_KEY"])
        #expect(APIKeys.Vault.names(for: ProviderID.openAI.rawValue) == ["WISPAD_OPENAI_API_KEY"])
        #expect(APIKeys.Vault.names(for: CleanupModel.deepSeekAccount) == ["WISPAD_DEEPSEEK_API_KEY"])
        #expect(APIKeys.Vault.names(for: CleanupModel.anthropicAccount) == ["WISPAD_ANTHROPIC_API_KEY"])
        #expect(APIKeys.Vault.names(for: CleanupModel.openRouterAccount) == ["WISPAD_OPENROUTER_API_KEY"])
        #expect(APIKeys.Vault.names(for: CleanupModel.groqAccount) == ["WISPAD_GROQ_API_KEY"])
        #expect(APIKeys.accounts == ["xai", "openai", "deepseek", "anthropic", "openrouter", "groq", APIKeys.xaiManagement])
        #expect(APIKeys.accounts.allSatisfy { !APIKeys.purpose($0).isEmpty && APIKeys.title($0) != $0 })
    }

    /// OpenRouter donne sa liste de modèles sans clé : la sienne se vérifie ailleurs.
    @MainActor @Test func keysAreCheckedOnAFreeAddressThatCanRefuseThem() {
        #expect(AppModel.validationURL(for: CleanupModel.anthropicAccount) == AnthropicAPI.modelsURL)
        #expect(AppModel.validationURL(for: CleanupModel.openRouterAccount)?.path == "/api/v1/key")
        #expect(AppModel.validationURL(for: CleanupModel.groqAccount)?.path == "/openai/v1/models")
        #expect(AppModel.validationURL(for: ProviderID.xai.rawValue) == ProviderID.xai.keyValidationURL)
    }

    @Test func vaultCommandIsOnlyUsedWhenConfigured() throws {
        let defaults = try #require(UserDefaults(suiteName: "wispad-secret-command-\(UUID().uuidString)"))
        #expect(APIKeys.Vault.configuredTool(environment: [:], defaults: defaults) == nil)
        defaults.set("~/bin/secret", forKey: "wispad.secretCommand")
        #expect(APIKeys.Vault.configuredTool(environment: [:], defaults: defaults)?.path == NSHomeDirectory() + "/bin/secret")
        #expect(APIKeys.Vault.configuredTool(environment: ["WISPAD_SECRET_COMMAND": "/opt/secret"], defaults: defaults)?.path == "/opt/secret")
        #expect(KeyStoreKind.detect(environment: [:], defaults: defaults, vaultTool: nil) == .file)
    }
}
