import SwiftUI
import WispadCore

/// Les mêmes dictées et le même dictionnaire sur tous les appareils, dans un coffre chiffré qui n'est pas chez Wispad.
struct SyncPane: View {
    @Environment(AppModel.self) private var model
    /// Stockage en cours de choix : rien ne part vers une adresse à moitié tapée.
    @State private var draft: SyncStorage?
    /// Stockage qui ferait tout repartir de zéro : il attend un accord.
    @State private var fresh: SyncStorage?

    private var sync: SyncController { model.sync }
    private var isSet: Bool { sync.config.storage.isConfigured }

    var body: some View {
        SettingsPage(pane: .sync, subtitle: String(localized: "Tes dictées et ton dictionnaire, les mêmes sur tous tes appareils.")) {
            if isSet {
                SyncStatus()
                vault
                if sync.config.enabled { SyncDevices() }
            } else {
                StorageChoice(draft: draftBinding, title: String(localized: "Où garder ton coffre ?"),
                              note: String(localized: "Chiffré sur ce Mac avant de partir, avec une clé que toi seul as. Wispad n'a pas de serveur, et ta voix n'y va jamais."), save: save)
                JoinVault()
            }
            ConfigurationGroup()
        }
        .animation(Motion.settle, value: isSet)
        .animation(Motion.settle, value: draft?.backend)
        .alert("Rejoindre ce coffre ?", isPresented: Binding(get: { sync.pendingPairingURI != nil }, set: { if !$0 { sync.cancelPendingPairing() } })) {
            Button("Annuler", role: .cancel) { sync.cancelPendingPairing() }
            Button("Rejoindre") { sync.confirmPendingPairing(model: model) }
        } message: {
            Text("\(sync.pendingPairingSummary ?? "").\nN'accepte que si ce lien vient d'un de tes appareils : il remplace ta synchro actuelle.")
        }
        .alert("Changer de coffre ?", isPresented: Binding(get: { fresh != nil }, set: { if !$0 { fresh = nil } }), presenting: fresh) { storage in
            Button("Annuler", role: .cancel) {}
            Button("Changer") { apply(storage) }
        } message: { _ in
            Text("Tout l'historique de ce Mac y sera renvoyé, et tes autres appareils devront le rejoindre aussi.")
        }
    }

    private var vault: some View {
        SettingGroup(String(localized: "Ton coffre")) {
            SettingRow(sync.config.storage.placeName, sync.config.storage.placeDetail) {
                Button(draft == nil ? "Changer" : "Garder celui-ci") { draft = draft == nil ? unchosen : nil }.buttonStyle(.quiet)
            }
            if draft != nil { StorageChoice(draft: draftBinding, save: save).padding(.leading, SettingChoice.indent) }
            SettingToggle(String(localized: "Synchroniser ce Mac"), String(localized: "Coupée, tout reste ici et dans ton coffre."),
                          isOn: Binding(get: { sync.config.enabled }, set: { enabled in Task { await sync.setEnabled(enabled, model: model) } }))
            if sync.config.enabled {
                SettingToggle(String(localized: "Mes réglages aussi"), String(localized: "Écriture, raccourcis, bulle. Le micro et les clés restent propres à chaque Mac."),
                              isOn: Binding(get: { sync.config.syncSharedSettings }, set: {
                                  sync.config.syncSharedSettings = $0
                                  sync.saveConfig()
                              }))
                SettingRow(String(localized: "Nom de ce Mac")) {
                    TextField("Nom de ce Mac", text: Binding(get: { sync.config.deviceName }, set: {
                        sync.config.deviceName = $0
                        sync.saveConfig()
                    }))
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 220)
                }
            }
        }
    }

    private var draftBinding: Binding<SyncStorage> {
        Binding(get: { draft ?? unchosen }, set: { draft = $0 })
    }

    /// Aucun endroit choisi ; ce qui a déjà été rempli pour un serveur reste là.
    private var unchosen: SyncStorage {
        var storage = sync.config.storage
        storage.backend = .off
        return storage
    }

    private func save(_ storage: SyncStorage) {
        if sync.startsOver(in: storage) { fresh = storage } else { apply(storage) }
    }

    /// Un coffre choisi se synchronise aussitôt : c'est pour cela qu'on le choisit.
    private func apply(_ storage: SyncStorage) {
        Task {
            sync.config.enabled = true
            await sync.save(storage, model: model)
            draft = nil
        }
    }
}

extension SyncStorage {
    /// Le nom de l'endroit, comme on le dirait.
    var placeName: String {
        switch backend {
        case .off: return String(localized: "Aucun")
        case .folder:
            let path = folder?.path ?? ""
            let known = [("com~apple~CloudDocs", "iCloud Drive"), ("/OneDrive", "OneDrive"), ("/Dropbox", "Dropbox"), ("/GoogleDrive", "Google Drive")]
            return known.first { path.contains($0.0) }?.1 ?? folder?.lastPathComponent ?? String(localized: "Un dossier")
        case .s3: return host(effectiveS3Config.endpoint)?.hasSuffix(".r2.cloudflarestorage.com") == true ? "Cloudflare R2" : host(s3.endpoint) ?? "S3"
        case .webdav: return host(webdav.url) ?? "WebDAV"
        }
    }

    var placeDetail: String {
        switch backend {
        case .off: return ""
        case .folder: return String(localized: "Dossier « \(folder?.lastPathComponent ?? "") », chiffré.")
        case .s3: return String(localized: "Bucket « \(s3.bucket) », chiffré.")
        case .webdav: return String(localized: "WebDAV, chiffré.")
        }
    }

    private func host(_ address: String) -> String? {
        URL(string: address.trimmingCharacters(in: .whitespacesAndNewlines))?.host
    }
}

// MARK: - Où en est la synchro

private struct SyncStatus: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let sync = model.sync
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 16) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.display(17, .semibold)).contentTransition(.opacity)
                    if let detail { Text(detail).font(.system(size: 12)).foregroundStyle(.secondary).monospacedDigit() }
                }
                Spacer(minLength: 12)
                if sync.config.enabled, sync.pause == nil {
                    Button(sync.isSyncing ? "En cours…" : "Synchroniser") { run { await sync.syncNow(model: model) } }
                        .buttonStyle(.quiet)
                        .disabled(sync.isSyncing)
                }
            }
            if let pause = sync.pause {
                NoticeRow(title: pause.cause, message: pause.outlook, action: sync.isSyncing ? String(localized: "Essai…") : action(pause)) {
                    run { await answer(pause) }
                }
            } else if let error = sync.lastError {
                NoticeRow(title: error)
            }
        }
        .animation(Motion.fade, value: title)
    }

    private var title: String {
        let sync = model.sync
        if !sync.config.enabled { return String(localized: "Synchro coupée") }
        if sync.isSyncing { return String(localized: "Synchro en cours…") }
        if let pause = sync.pause { return pause.failure == .noVault ? String(localized: "Plus qu'une étape") : String(localized: "Synchro en pause") }
        return sync.lastSyncedAt == nil ? String(localized: "Prête") : String(localized: "À jour")
    }

    private var detail: String? {
        let sync = model.sync
        guard sync.config.enabled, let date = sync.lastSyncedAt else { return nil }
        let when = date.formatted(.relative(presentation: .named).locale(appLocale))
        return [String(localized: "Dernier passage \(when)."), sync.lastSummary].compactMap(\.self).joined(separator: " ")
    }

    private func action(_ pause: SyncPause) -> String {
        switch pause.failure {
        case .noVault: return String(localized: "Créer le coffre")
        case .missingManifest, .unreadableManifest: return String(localized: "Réparer")
        default: return String(localized: "Réessayer")
        }
    }

    private func answer(_ pause: SyncPause) async {
        switch pause.failure {
        case .noVault: await model.sync.createVault(model: model)
        case .missingManifest, .unreadableManifest: await model.sync.repairVault(model: model)
        default: await model.sync.syncNow(model: model)
        }
    }

    private func run(_ work: @escaping @MainActor () async -> Void) {
        guard !model.sync.isSyncing else { return }
        Task { await work() }
    }
}
