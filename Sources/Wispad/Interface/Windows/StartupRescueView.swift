import AppKit
import SwiftUI
import WispadCore

/// La fenêtre qui s'ouvre quand Wispad n'arrive plus à démarrer.
struct StartupRescueView: View {
    var rescue: StartupRescue

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            PageTitle(title: title, subtitle: explanation)
            if let progress {
                VStack(alignment: .leading, spacing: 10) {
                    if rescue.step == .installing { ProgressThread(share: rescue.installer.phase.share) }
                    Text(progress).font(.system(size: 12.5)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            HStack(spacing: 8) {
                Button("Quitter") { NSApp.terminate(nil) }.buttonStyle(TextLinkStyle(color: .secondary)).font(.system(size: 12.5))
                Spacer(minLength: 12)
                if rescue.reason == .unfinishedLaunches {
                    Button("Ouvrir quand même") { rescue.openAnyway() }.buttonStyle(InkButtonStyle(tone: .quiet))
                }
                Button("Revenir à la version d'avant") { Task { await rescue.goBack() } }
                    .buttonStyle(.ink)
                    .keyboardShortcut(.defaultAction)
            }
            .disabled(rescue.isBusy)
        }
        .padding(.horizontal, 32)
        .padding(.top, 18)
        .padding(.bottom, 28)
        .frame(width: 520)
        .background(Palette.paper)
        .tint(Palette.voice)
    }

    private var title: String {
        switch rescue.reason {
        case .unfinishedLaunches: return String(localized: "Wispad s'arrête au démarrage")
        case .unreadableData: return String(localized: "Wispad ne peut pas démarrer")
        }
    }

    private var explanation: String {
        let kept = String(localized: "Tu peux revenir à la version d'avant : tes réglages, tes clés et tes dictées restent.")
        switch rescue.reason {
        case .unfinishedLaunches: return String(localized: "La \(SemanticVersion(rescue.version)?.name ?? rescue.version) s'est fermée plusieurs fois de suite juste après son ouverture.") + " " + kept
        case .unreadableData(let message): return message + "\n" + kept
        }
    }

    private var progress: String? {
        switch rescue.step {
        case .question: return nil
        case .searching: return String(localized: "Recherche de la version d'avant…")
        case .installing: return rescue.installer.phase.detailText
        case .unavailable: return String(localized: "Versions précédentes indisponibles pour l'instant : vérifie ta connexion.")
        case .page: return String(localized: "Wispad ne peut pas se remplacer ici : télécharge cette version depuis la page qui vient de s'ouvrir.")
        }
    }
}
