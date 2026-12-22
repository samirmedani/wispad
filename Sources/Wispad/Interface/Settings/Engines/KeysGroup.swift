import SwiftUI
import WispadCore

/// Les clés de la personne : masquées, coupées d'un clic, jamais montrées en entier.
struct KeysGroup: View {
    @Environment(AppModel.self) private var model
    @State private var adding = false

    var body: some View {
        let accounts = APIKeys.accounts.filter { model.hasStoredKey(account: $0) }
        SettingGroup(String(localized: "Tes clés"), note: note(accounts)) {
            if let command = model.keyCommandToConfirm {
                KeyCommandRequest(command: command)
            } else if !model.keysReachable {
                SettingLine { KeysUnreachable() }
            }
            ForEach(accounts, id: \.self) { KeyRow(account: $0) }
            if !model.usesRemoteKeySource {
                SettingLine {
                    if adding {
                        KeyField { adding = false }
                    } else {
                        HStack {
                            Button("Ajouter une clé") {
                                model.keysMessage = nil
                                adding = true
                            }
                            .buttonStyle(.quiet)
                            Spacer(minLength: 12)
                            if let message = model.keysMessage {
                                Text(message).font(.system(size: 12)).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            KeySourceRows()
        }
    }

    private func note(_ accounts: [String]) -> String? {
        if accounts.isEmpty, model.settings.voiceSource == .mac {
            return String(localized: "Aucune clé, et tu n'en as pas besoin pour dicter sur ce Mac.")
        }
        switch model.dependencies.keyStore {
        case .file: return String(localized: "Vérifiées chez leur fournisseur, puis gardées sur ce Mac, lisibles par ton seul compte.")
        case .vault: return String(localized: "Lues dans ton gestionnaire et gardées en mémoire : rien n'est écrit sur ce Mac.")
        }
    }
}

/// Commande de lecture des clés apparue ou modifiée hors de Wispad : montrée en entier, lancée seulement avec un accord.
private struct KeyCommandRequest: View {
    @Environment(AppModel.self) private var model
    var command: KeyCommand
    @State private var working = false

    var body: some View {
        SettingLine {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: "hand.raised.fill").foregroundStyle(Palette.caution)
                    SettingLabel(title: String(localized: "Autoriser la commande qui lit tes clés ?"),
                                 detail: String(localized: "Elle a été réglée hors de Wispad. N'accepte que si tu la reconnais."))
                }
                Text(verbatim: command.text)
                    .font(.system(size: 12, design: .monospaced))
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
                    .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(.primary.opacity(0.05)))
                HStack(spacing: 8) {
                    Button("Autoriser") { run { await model.acceptKeyCommand(command) } }.buttonStyle(InkButtonStyle(compact: true))
                    Button("Garder mes clés sur ce Mac") { run { await model.refuseKeyCommand() } }.buttonStyle(.quiet)
                }
                .disabled(working)
            }
        }
    }

    private func run(_ action: @escaping @MainActor () async -> Void) {
        working = true
        Task {
            await action()
            working = false
        }
    }
}

private struct KeyRow: View {
    @Environment(AppModel.self) private var model
    var account: String
    @State private var confirmsDeletion = false

    var body: some View {
        let title = APIKeys.title(account)
        let isOn = model.isKeyEnabled(account)
        SettingLine {
            HStack(spacing: 12) {
                SettingLabel(title: title, detail: detail(isOn))
                Spacer(minLength: 12)
                Text(model.maskedKey(account))
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(Palette.faint)
                    .textSelection(.disabled)
                if model.dependencies.keyStore.allowsDeletion {
                    IconButton("trash", String(localized: "Supprimer la clé \(title)"), size: 24) { confirmsDeletion = true }
                }
                Toggle("Utiliser la clé \(title)", isOn: Binding(get: { isOn }, set: { model.setKeyEnabled(account, $0) }))
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .labelsHidden()
            }
        }
        .confirmationDialog(String(localized: "Supprimer la clé \(title) ?"), isPresented: $confirmsDeletion) {
            Button("Supprimer", role: .destructive) { Task { await model.removeKey(account) } }
        } message: {
            Text("Elle est effacée de ce Mac. Chez \(APIKeys.provider(account)), elle existe toujours.")
        }
    }

    private func detail(_ isOn: Bool) -> String {
        if case .rejected = model.keyChecks[account] { return String(localized: "Refusée par \(APIKeys.provider(account)).") }
        return isOn ? APIKeys.purpose(account) : String(localized: "Coupée : gardée, mais jamais utilisée.")
    }
}

/// Une clé attendue par un choix, absente ou coupée : ce qui manque, et de quoi le régler sur place.
struct MissingKeyRow: View {
    @Environment(AppModel.self) private var model
    var account: String
    @State private var adding = false

    var body: some View {
        if !model.hasKey(account: account) {
            SettingLine {
                if model.keyCommandToConfirm != nil {
                    HStack(spacing: 12) {
                        Image(systemName: "hand.raised.fill").foregroundStyle(Palette.caution)
                        SettingLabel(title: String(localized: "Tes clés attendent ton accord"), detail: String(localized: "Plus bas, dans « Tes clés »."))
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                } else if !model.keysReachable {
                    KeysUnreachable()
                } else if adding {
                    KeyField(expected: account) { adding = false }
                } else {
                    HStack(spacing: 12) {
                        Image(systemName: "key.fill").foregroundStyle(Palette.caution)
                        SettingLabel(title: title, detail: detail)
                        Spacer(minLength: 12)
                        action
                    }
                }
            }
        }
    }

    private var isLocal: Bool { account == CleanupModel.localAccount }

    private var title: String {
        if isLocal { return String(localized: "Aucun serveur de modèles sur ce Mac") }
        return model.hasStoredKey(account: account) ? String(localized: "Ta clé \(APIKeys.title(account)) est coupée")
            : String(localized: "Il manque ta clé \(APIKeys.title(account))")
    }

    private var detail: String? {
        guard !isLocal, !model.hasStoredKey(account: account) else { return nil }
        return model.usesRemoteKeySource ? String(localized: "Ajoute \(model.keyLocation(for: account)) dans ton gestionnaire, puis recharge.") : nil
    }

    @ViewBuilder private var action: some View {
        if isLocal {
            EmptyView()
        } else if model.hasStoredKey(account: account) {
            Button("Rallumer") { model.setKeyEnabled(account, true) }.buttonStyle(.quiet)
        } else if model.usesRemoteKeySource {
            Button("Recharger") { Task { await model.refreshKeys() } }.buttonStyle(.quiet)
        } else {
            Button("Ajouter la clé") {
                model.keysMessage = nil
                adding = true
            }
            .buttonStyle(InkButtonStyle(compact: true))
        }
    }
}

private struct KeysUnreachable: View {
    @Environment(AppModel.self) private var model
    @State private var reading = false

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Palette.caution)
            SettingLabel(title: model.dependencies.keyStore == .vault ? String(localized: "Ton gestionnaire de clés ne répond pas")
                         : String(localized: "Wispad n'arrive pas à lire tes clés"))
            Spacer(minLength: 12)
            Button(reading ? "Lecture…" : "Réessayer") {
                reading = true
                Task {
                    await model.refreshKeys()
                    reading = false
                }
            }
            .buttonStyle(.quiet)
            .disabled(reading)
        }
    }
}

/// Saisie d'une clé : on la colle, son fournisseur est reconnu à sa forme, puis elle est vérifiée chez lui et rangée.
struct KeyField: View {
    @Environment(AppModel.self) private var model
    /// Fournisseur attendu ; une clé d'un autre est reconnue et rangée chez le sien.
    var expected: String?
    /// Faux à l'accueil : le champ fait partie de la page, on n'en sort pas.
    var canCancel = true
    var close: () -> Void
    @FocusState private var focused: Bool

    var body: some View {
        @Bindable var model = model
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 8) {
                SecureField("Nouvelle clé", text: $model.newKeyDraft, prompt: Text(prompt))
                    .textFieldStyle(.roundedBorder)
                    .focused($focused)
                    .onSubmit(add)
                    .onExitCommand(perform: cancel)
                if canCancel { Button("Annuler", action: cancel).buttonStyle(.quiet) }
                Button(model.addingKey ? "Vérification…" : "Ajouter", action: add)
                    .buttonStyle(InkButtonStyle(compact: true))
                    .disabled(!canAdd)
            }
            HStack(spacing: 10) {
                if isUnknown {
                    Picker("Fournisseur", selection: $model.newKeyAccount) {
                        Text("Choisir…").tag(String?.none)
                        ForEach(APIKeys.accounts, id: \.self) { Text(APIKeys.title($0)).tag(String?.some($0)) }
                    }
                    .labelsHidden()
                    .fixedSize()
                }
                Text(message).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                if let expected, let page = CleanupProvider.of(account: expected)?.keyPage {
                    Link(String(localized: "Créer une clé \(APIKeys.title(expected))"), destination: page).tint(.primary).underline()
                }
            }
            .font(.system(size: 12))
            .foregroundStyle(.secondary)
        }
        .onAppear {
            focused = true
            if let expected { model.newKeyAccount = expected }
        }
    }

    private var draft: String { APIKeyFormat.normalize(model.newKeyDraft) }
    private var canAdd: Bool { !model.addingKey && !draft.isEmpty && !model.candidateAccounts(for: draft).isEmpty }

    private var prompt: String {
        expected.map { String(localized: "Colle ta clé \(ProviderName.of($0))") } ?? String(localized: "Colle ta clé")
    }

    private var isUnknown: Bool { !draft.isEmpty && APIKeyFormat.guess(draft) == .unknown && expected == nil }

    private var message: String {
        if let message = model.keysMessage { return message }
        guard !draft.isEmpty else { return String(localized: "Son fournisseur est reconnu tout seul.") }
        switch APIKeyFormat.guess(draft) {
        case .account(let account):
            return model.hasStoredKey(account: account) ? String(localized: "Clé \(APIKeys.title(account)). Elle remplacera l'actuelle.")
                : String(localized: "Clé \(APIKeys.title(account)).")
        case .xai: return String(localized: "Clé xAI.")
        case .unsupported(let service): return String(localized: "Clé \(service) : Wispad ne s'en sert pas.")
        case .unknown: return expected == nil ? String(localized: "Fournisseur non reconnu : choisis-le.") : ""
        }
    }

    private func add() {
        guard canAdd else { return }
        Task { if await model.addKey() { close() } }
    }

    private func cancel() {
        model.newKeyDraft = ""
        model.newKeyAccount = nil
        model.keysMessage = nil
        close()
    }
}

// MARK: - Où elles sont gardées

/// Sur ce Mac, ou lues par une commande dans un gestionnaire de secrets : « {name} » y devient le nom de la clé.
private struct KeySourceRows: View {
    @Environment(AppModel.self) private var model
    @State private var usesCommand = false
    @State private var command = ""
    @State private var testing = false
    /// Commande dont l'essai a trouvé des clés : elle seule peut servir.
    @State private var proven: String?
    @State private var report: String?

    static let templates: [(name: String, command: String)] = [
        (String(localized: "Serveur par SSH"), "ssh mon-serveur 'cat ~/.secrets/{name}'"),
        ("1Password", "op read \"op://Wispad/{name}/credential\""),
        ("Bitwarden", "bws secret get {name} | jq -r .value"),
        ("Doppler", "doppler secrets get {name} --plain"),
        ("Infisical", "infisical secrets get {name} --plain --silent"),
    ]

    var body: some View {
        // Un coffre branché par la préférence wispad.secretCommand se règle hors de Wispad.
        if model.dependencies.keyStore == .vault, APIKeys.Vault.canWrite {
            SettingRow(String(localized: "Gestionnaire"), APIKeys.Vault.tool?.lastPathComponent) { reload }
        } else {
            SettingRow(String(localized: "Où elles sont gardées")) {
                // `set: choose` fait planter le compilateur de Xcode 26.
                Picker("Où elles sont gardées", selection: Binding(get: { usesCommand }, set: { choose($0) })) {
                    Text("Sur ce Mac").tag(false)
                    Text("Mon gestionnaire de secrets").tag(true)
                }
            }
            .onAppear(perform: read)
            if usesCommand { commandRows }
        }
    }

    private var reload: some View {
        Button("Recharger") { Task { await model.refreshKeys() } }.buttonStyle(.quiet)
    }

    private var trimmed: String { command.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var commandRows: some View {
        SettingLine {
            VStack(alignment: .leading, spacing: 10) {
                Text("Une commande de ton terminal, où {name} devient WISPAD_XAI_API_KEY, WISPAD_OPENAI_API_KEY… Elle écrit la clé, et rien d'autre.")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    TextField("Commande", text: $command, prompt: Text(verbatim: Self.templates[0].command))
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 12, design: .monospaced))
                    Menu("Exemples") {
                        ForEach(Self.templates, id: \.name) { template in
                            Button(template.name) { command = template.command }
                        }
                    }
                    .fixedSize()
                }
                HStack(spacing: 10) {
                    Button(testing ? "Essai…" : "Essayer") { Task { await test() } }
                        .buttonStyle(.quiet)
                        .disabled(testing || !command.contains("{name}"))
                    if proven == trimmed, APIKeys.Vault.remoteCommand() != trimmed {
                        Button("Utiliser cette commande") { Task { await model.setRemoteKeySource(trimmed) } }
                            .buttonStyle(InkButtonStyle(compact: true))
                    } else if model.usesRemoteKeySource {
                        reload
                    }
                    if let report { Text(report).font(.system(size: 12)).foregroundStyle(.secondary) }
                }
            }
        }
    }

    private func read() {
        let current = APIKeys.Vault.remoteCommand()
        usesCommand = current != nil
        command = current ?? UserDefaults.standard.string(forKey: "wispad.remoteCommand") ?? ""
        proven = current
    }

    private func choose(_ value: Bool) {
        usesCommand = value
        report = nil
        if !value, model.usesRemoteKeySource { Task { await model.setRemoteKeySource(nil) } }
    }

    /// Lit chaque clé sans la garder : seuls les noms trouvés sont dits.
    private func test() async {
        testing = true
        defer { testing = false }
        let tried = trimmed
        let results = await APIKeys.Vault.probe(command: tried)
        let found = results.filter(\.found).map { APIKeys.title($0.account) }
        if !found.isEmpty {
            proven = tried
            report = String(localized: "Trouvé : \(found.joined(separator: ", ")).")
        } else {
            report = results.contains { !$0.reachable } ? String(localized: "La commande ne répond pas. Essaie-la dans ton terminal.")
                : String(localized: "La commande répond, mais aucune clé n'est là.")
        }
    }
}
