import SwiftUI
import WispadCore

/// La relecture : un modèle de langue reprend le texte entendu avant qu'il soit écrit.
struct ProofreadingGroup: View {
    @Environment(AppModel.self) private var model
    /// Durée habituelle de chaque modèle, d'après les dictées de la personne.
    @State private var measured: [String: Int] = [:]

    var body: some View {
        let services = TextCleaner.services(model.speechRequest(context: nil))
        SettingGroup(String(localized: "La relecture")) {
            SettingToggle(String(localized: "Relire avant d'écrire"),
                          String(localized: "Une IA reprend tes phrases et leur ponctuation. Seul le texte est envoyé, jamais ta voix. Sans elle, ton Mac retire déjà les hésitations et écrit les nombres."),
                          isOn: model.setting(\.cleanupEnabled))
            if model.settings.cleanupEnabled {
                SettingRow(String(localized: "Modèle"), detail(services.first)) {
                    CleanupMenu(selection: model.settings.cleanupChoice, first: .automatic, firstTitle: String(localized: "Automatique"),
                                firstDetail: services.first?.readable, measured: measured, choose: model.chooseCleanup)
                }
                if let account = model.settings.cleanupChoice.account { MissingKeyRow(account: account) }
                if !services.isEmpty {
                    SettingRow(String(localized: "En secours"),
                               String(localized: "Prend la main si \(services[0].provider) ne répond pas. Sans lui, ton Mac met ton texte au propre sans IA.")) {
                        CleanupMenu(selection: model.displayedCleanupRelay, first: .off, firstTitle: String(localized: "Aucun"), firstDetail: nil,
                                    measured: measured, excluded: services.first.flatMap { CleanupChoice(providerName: $0.provider, model: $0.model) },
                                    choose: model.chooseCleanupRelay)
                    }
                }
                LocalServerRows()
            }
        }
        .task(id: model.usage.count) { measured = TextModelCatalog.medianLatencies(model.usage) }
    }

    private func detail(_ service: CleanupService?) -> String {
        guard let service, let account = service.account else {
            return String(localized: "Aucune clé pour relire : ton Mac met ton texte au propre sans IA.")
        }
        let facts = CleanupModelText.facts(service.model, account: account, measured: measured[service.model])
        return model.settings.cleanupChoice == .automatic ? "\(service.readable) · \(facts)" : facts
    }
}

/// Tous les modèles de texte des clés actives, les conseillés d'abord.
private struct CleanupMenu: View {
    @Environment(AppModel.self) private var model
    var selection: CleanupChoice
    /// « Automatique » ou « Aucun ».
    var first: CleanupChoice
    var firstTitle: String
    var firstDetail: String?
    var measured: [String: Int]
    /// Déjà choisi en premier : il ne peut pas se secourir lui-même.
    var excluded: CleanupChoice?
    var choose: (CleanupChoice) -> Void

    var body: some View {
        Menu(title) {
            CheckedItem(title: firstTitle, detail: firstDetail, isOn: selection == first) { choose(first) }
            ForEach(CleanupChoice.accounts.filter { model.hasKey(account: $0) }, id: \.self) { account in
                let all = models(account)
                let advised = all.filter { $0.isRecommended || (account == CleanupModel.localAccount && all.count <= 8) }
                Section(ProviderName.of(account)) {
                    ForEach(advised) { item($0) }
                    if all.count > advised.count {
                        Menu("Tous les modèles") {
                            ForEach(all) { item($0) }
                        }
                    }
                }
            }
        }
    }

    private var title: String {
        guard selection != first, let id = selection.model else { return firstTitle }
        return CleanupModelText.name(id)
    }

    private func item(_ item: TextModel) -> some View {
        CheckedItem(title: CleanupModelText.name(item.model),
                    detail: CleanupModelText.facts(item.model, account: item.account, measured: measured[item.model]),
                    isOn: item.choice == selection) { choose(item.choice) }
            .disabled(item.choice == excluded)
    }

    /// Le modèle choisi reste proposé même si le fournisseur ne le liste plus.
    private func models(_ account: String) -> [TextModel] {
        var models = TextModelDirectory.shared.models(account: account)
        if selection.account == account, let chosen = selection.model, !models.contains(where: { $0.model == chosen }) {
            models.append(TextModel(account: account, model: chosen))
        }
        return TextModelCatalog.sorted(models, latencies: measured)
    }
}

// MARK: - Modèles de ce Mac

/// Serveur de modèles sur ce Mac, compatible OpenAI : la relecture reste alors gratuite et privée.
enum LocalServer: Hashable, CaseIterable {
    case none, ollama, lmStudio, custom

    init(address: String) {
        switch address {
        case "": self = .none
        case CleanupModel.ollamaURL: self = .ollama
        case CleanupModel.lmStudioURL: self = .lmStudio
        default: self = .custom
        }
    }

    var title: String {
        switch self {
        case .none: return String(localized: "Aucun")
        case .ollama: return "Ollama"
        case .lmStudio: return "LM Studio"
        case .custom: return String(localized: "Autre adresse")
        }
    }

    static let example = "http://localhost:8080/v1"
}

private struct LocalServerRows: View {
    @Environment(AppModel.self) private var model
    @State private var draft = ""

    private var account: String { CleanupModel.localAccount }

    var body: some View {
        let server = LocalServer(address: model.settings.localModelURL)
        Group {
            SettingRow(String(localized: "Modèles de ce Mac"), status(server)) {
                Picker("Modèles de ce Mac", selection: Binding(get: { server }, set: { choose($0) })) {
                    ForEach(LocalServer.allCases, id: \.self) { Text($0.title).tag($0) }
                }
            }
            if server == .custom {
                SettingLine {
                    HStack(spacing: 10) {
                        TextField("Adresse du serveur", text: $draft, prompt: Text(verbatim: LocalServer.example))
                            .textFieldStyle(.roundedBorder)
                            .onSubmit { save(draft) }
                        Button("Enregistrer") { save(draft) }
                            .buttonStyle(.quiet)
                            .disabled(TextCleaner.localBase(draft) == nil || draft == model.settings.localModelURL)
                    }
                }
            }
        }
        .onAppear { draft = model.settings.localModelURL }
        .task(id: model.settings.localModelURL) {
            guard let address = model.key(account) else { return }
            await TextModelDirectory.shared.refresh(keys: [account: address], force: true)
        }
    }

    private func status(_ server: LocalServer) -> String {
        guard server != .none else { return String(localized: "Avec Ollama ou LM Studio, la relecture est gratuite et le texte reste ici.") }
        let directory = TextModelDirectory.shared
        if directory.loading.contains(account) { return String(localized: "Recherche du serveur…") }
        if directory.failed.contains(account) { return String(localized: "Le serveur ne répond pas. Ouvre-le sur ton Mac, puis reviens ici.") }
        let found = directory.listings[account]?.identifiers.filter(TextModelCatalog.isTextModel) ?? []
        switch found.count {
        case 0: return String(localized: "Le serveur répond, mais il n'a pas encore de modèle de texte.")
        case 1: return String(localized: "1 modèle trouvé, à choisir plus haut.")
        default: return String(localized: "\(found.count) modèles trouvés, à choisir plus haut.")
        }
    }

    private func choose(_ server: LocalServer) {
        switch server {
        case .none:
            if model.settings.cleanupChoice.account == account { model.settings.cleanupChoice = .automatic }
            if model.settings.cleanupRelay.account == account { model.settings.cleanupRelay = .off }
            save("")
        case .ollama: save(CleanupModel.ollamaURL)
        case .lmStudio: save(CleanupModel.lmStudioURL)
        case .custom:
            draft = LocalServer.example
            save(draft)
        }
    }

    private func save(_ address: String) {
        let address = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard address.isEmpty || TextCleaner.localBase(address) != nil else { return }
        model.settings.localModelURL = address
        model.settings.disabledKeys.remove(account)
        model.saveSettings()
    }
}
