import SwiftUI
import WispadCore

/// Où ranger le coffre : un dossier déjà synchronisé, en un clic, ou un serveur à soi.
struct StorageChoice: View {
    @Environment(AppModel.self) private var model
    @Binding var draft: SyncStorage
    var title: String?
    var note: String?
    var save: (SyncStorage) -> Void
    @State private var folders: [DetectedCloudFolder] = []

    var body: some View {
        SettingGroup(title, note: note) {
            ForEach(folders) { folder in
                place(folder.name, String(localized: "Un dossier WispadSync, gardé à jour par \(folder.name).")) {
                    use(folder.path)
                }
            }
            place(String(localized: "Un autre dossier"), String(localized: "Syncthing, un disque partagé, un autre service."), choose: chooseFolder)
            SettingChoice(String(localized: "Cloudflare R2 ou S3"), String(localized: "Ton propre stockage en ligne. R2 est gratuit jusqu'à 10 Go."), isOn: draft.backend == .s3) {
                draft.backend = .s3
            }
            if draft.backend == .s3 { S3Fields(draft: $draft, save: save).padding(.leading, SettingChoice.indent) }
            SettingChoice(String(localized: "WebDAV"), String(localized: "Nextcloud, ownCloud, un NAS ou ton serveur."), isOn: draft.backend == .webdav) {
                draft.backend = .webdav
            }
            if draft.backend == .webdav { WebDAVFields(draft: $draft, save: save).padding(.leading, SettingChoice.indent) }
        }
        .task { folders = SyncController.detectedCloudFolders() }
    }

    private func place(_ name: String, _ detail: String, choose: @escaping () -> Void) -> some View {
        SettingRow(name, detail) { Button("Choisir", action: choose).buttonStyle(.quiet) }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = String(localized: "Choisir")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        use(url.path)
    }

    private func use(_ folder: String) {
        var storage = draft
        (storage.backend, storage.folderPath) = (.folder, folder)
        save(storage)
    }
}

private struct S3Fields: View {
    @Binding var draft: SyncStorage
    var save: (SyncStorage) -> Void

    var body: some View {
        VStack(spacing: 0) {
            SettingRow(String(localized: "Service")) {
                Segments(selection: $draft.useCustomS3Endpoint, options: [false, true]) { $0 ? String(localized: "Autre S3") : "Cloudflare R2" }
            }
            if draft.useCustomS3Endpoint {
                FieldRow(String(localized: "Adresse"), text: $draft.s3.endpoint, prompt: "https://s3.exemple.org")
                FieldRow(String(localized: "Région"), text: $draft.s3.region, prompt: "auto")
            } else {
                FieldRow(String(localized: "Identifiant de compte"), text: $draft.cloudflareAccountId)
            }
            FieldRow(String(localized: "Bucket"), text: $draft.s3.bucket, prompt: "wispad")
            FieldRow("Access Key ID", text: $draft.s3.accessKeyId)
            FieldRow("Secret Access Key", text: $draft.s3.secretAccessKey, isSecret: true)
            StorageActions(draft: draft, save: save)
        }
    }
}

private struct WebDAVFields: View {
    @Binding var draft: SyncStorage
    var save: (SyncStorage) -> Void

    var body: some View {
        VStack(spacing: 0) {
            FieldRow(String(localized: "Adresse"), text: $draft.webdav.url, prompt: "https://cloud.exemple.org/remote.php/dav/files/nom")
            FieldRow(String(localized: "Sous-dossier"), text: $draft.webdav.prefix, prompt: "WispadSync")
            FieldRow(String(localized: "Identifiant"), text: $draft.webdav.username)
            FieldRow(String(localized: "Mot de passe"), text: $draft.webdav.password, isSecret: true)
            StorageActions(draft: draft, save: save)
        }
    }
}

/// Essayer sans rien écrire, puis enregistrer.
private struct StorageActions: View {
    @Environment(AppModel.self) private var model
    var draft: SyncStorage
    var save: (SyncStorage) -> Void

    var body: some View {
        let sync = model.sync
        SettingLine {
            HStack(spacing: 10) {
                Text(verdict).font(.system(size: 12)).foregroundStyle(sync.connectionStatus == .failed ? Palette.caution : .secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button(sync.connectionStatus == .testing ? "Essai…" : "Essayer") { Task { await sync.testConnection(draft) } }
                    .buttonStyle(.quiet)
                    .disabled(!draft.isConfigured || sync.connectionStatus == .testing)
                Button("Utiliser") { save(draft) }
                    .buttonStyle(InkButtonStyle(compact: true))
                    .disabled(!draft.isConfigured)
            }
        }
        .onChange(of: draft) { if sync.connectionStatus != .testing { sync.connectionStatus = .idle } }
    }

    private var verdict: String {
        switch model.sync.connectionStatus {
        case .ok: return String(localized: "Ça répond, et ton coffre y est.")
        case .empty: return String(localized: "Ça répond. Aucun coffre ici pour l'instant.")
        case .failed: return model.sync.lastError ?? String(localized: "Ça ne répond pas.")
        case .idle, .pending, .testing: return ""
        }
    }
}

/// Une ligne à remplir : son nom à gauche, la saisie à droite.
struct FieldRow: View {
    var title: String
    @Binding var text: String
    var prompt = ""
    var isSecret = false

    init(_ title: String, text: Binding<String>, prompt: String = "", isSecret: Bool = false) {
        self.title = title
        _text = text
        self.prompt = prompt
        self.isSecret = isSecret
    }

    var body: some View {
        SettingLine {
            HStack(spacing: 16) {
                Text(title).font(.system(size: 13.5)).frame(width: 160, alignment: .leading)
                Group {
                    if isSecret {
                        SecureField(title, text: $text, prompt: Text(verbatim: prompt))
                    } else {
                        TextField(title, text: $text, prompt: Text(verbatim: prompt))
                    }
                }
                .textFieldStyle(.roundedBorder)
                .labelsHidden()
            }
        }
    }
}
