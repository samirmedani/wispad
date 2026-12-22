import SwiftUI
import WispadCore

/// Un autre appareil rejoint le coffre avec un lien, qui porte aussi la clé.
struct SyncDevices: View {
    @Environment(AppModel.self) private var model
    @State private var shows = false

    var body: some View {
        if let link = model.sync.pairingURI() {
            SettingGroup(String(localized: "Ajouter un appareil")) {
                if model.sync.shouldKeepKey {
                    NoticeRow(symbol: "key.fill", title: String(localized: "Garde une copie de ce lien"),
                              message: String(localized: "Il contient la clé de ton coffre. Sans elle, personne ne peut plus le lire, pas même toi."),
                              action: String(localized: "Copier")) { copy(link) }
                        .padding(.bottom, 12)
                }
                SettingRow(String(localized: "Le lien de ton coffre"), String(localized: "Ouvre-le ou scanne-le sur ton autre appareil. Il donne accès à tout : ne le partage avec personne.")) {
                    HStack(spacing: 8) {
                        Button(shows ? "Masquer" : "Montrer le QR code") { shows.toggle() }.buttonStyle(.quiet)
                        Button("Copier") { copy(link) }.buttonStyle(.quiet)
                    }
                }
                if shows, let code = SyncController.qrImage(from: link, dimension: 360) {
                    Image(nsImage: code)
                        .interpolation(.none)
                        .resizable()
                        .frame(width: 180, height: 180)
                        .padding(12)
                        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(.white))
                        .padding(.bottom, 8)
                        .transition(.opacity)
                        .accessibilityLabel("QR code du coffre")
                }
            }
            .animation(Motion.fade, value: shows)
            .onDisappear { shows = false }
        }
    }

    private func copy(_ link: String) {
        model.sync.copyPairingURI(link)
        model.sync.shouldKeepKey = false
        model.statusBanner = String(localized: "Lien copié. Colle-le dans Wispad sur ton autre appareil.")
    }
}

/// « Tu as déjà un coffre ? » : le lien copié sur un autre appareil.
struct JoinVault: View {
    @Environment(AppModel.self) private var model
    @State private var link = ""

    var body: some View {
        SettingGroup(String(localized: "Tu as déjà un coffre ?")) {
            SettingLine {
                HStack(spacing: 8) {
                    SecureField("Lien du coffre", text: $link, prompt: Text("Colle le lien copié sur ton autre appareil"))
                        .textFieldStyle(.roundedBorder)
                        .onSubmit(join)
                    Button("Rejoindre", action: join)
                        .buttonStyle(InkButtonStyle(compact: true))
                        .disabled(link.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            if let error = model.sync.lastError {
                Text(error).font(.system(size: 12)).foregroundStyle(Palette.caution)
            }
        }
    }

    private func join() {
        guard model.sync.applyPairingURI(link) else { return }
        link = ""
        if model.sync.config.enabled {
            Task { await model.sync.syncNow(model: model) }
        } else {
            model.statusBanner = String(localized: "Coffre reconnu. Choisis maintenant le dossier où il se trouve.")
        }
    }
}
