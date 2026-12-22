import AVFoundation
import SwiftUI
import WispadCore

/// Ce que macOS accorde à Wispad, et le chemin exact pour ce qui manque.
struct PermissionsPane: View {
    @Environment(AppModel.self) private var model
    var guide = ControlGuide.current
    var labels = SystemLabels.current
    /// Relit ce que macOS accorde tant que le volet est affiché.
    var follows = true

    var body: some View {
        SettingsPage(pane: .permissions) {
            SettingGroup {
                microphone
                control
            }
            if model.permissionsKnown, !hears {
                path
            }
            SettingGroup {
                SettingLine {
                    Text("Wispad ne demande rien d'autre : ni enregistrement de l'écran, ni contacts, ni position.")
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        // Au retour de Réglages Système, l'état est déjà le bon.
        .task {
            while follows, !Task.isCancelled {
                model.refreshPermissionsInBackground()
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    private var hears: Bool { model.controlAccess == .everywhere && !model.keyboardPermissions.listenRefused }

    private var microphone: some View {
        SettingRow(String(localized: "Micro"), String(localized: "Ouvert pendant tes dictées, fermé le reste du temps.")) {
            if model.microphoneStatus == .authorized {
                Granted()
            } else {
                Button("Autoriser") {
                    if model.microphoneStatus == .notDetermined {
                        Task {
                            _ = await PermissionCenter.requestMicrophone()
                            model.refreshPermissions()
                        }
                    } else {
                        PermissionCenter.openSettings(for: .microphone)
                    }
                }
                .buttonStyle(InkButtonStyle(tone: .ink, compact: true))
            }
        }
    }

    private var control: some View {
        SettingRow(String(localized: "Tes autres apps"), String(localized: "Pour reconnaître ta touche et écrire là où est ton curseur. Tes frappes ne sont jamais gardées.")) {
            if hears {
                Granted()
            } else {
                Button("Autoriser") { ask() }.buttonStyle(InkButtonStyle(tone: .ink, compact: true))
            }
        }
    }

    private func ask() {
        if model.controlAccess == .everywhere { return PermissionCenter.openSettings(for: .inputMonitoring) }
        if model.controlAccess == .none { PermissionCenter.requestControl() }
        if guide != .toggle || model.controlAccess == .someApps { PermissionCenter.openSettings(for: .control) }
        GuidePanel.shared.show(steps) { PermissionCenter.controlAccess() == .everywhere }
    }

    /// Les gestes à faire dans Réglages Système, avec ses propres mots.
    private var path: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text(problem).font(.display(15, .semibold))
            HStack(alignment: .top, spacing: 30) {
                GuideSteps(steps: steps).frame(maxWidth: .infinity, alignment: .leading)
                if model.controlAccess != .everywhere, guide == .overrides {
                    OverrideChoice(labels: labels, width: 262)
                }
            }
            if model.controlAccess != .everywhere, model.plainShortcut != nil {
                HStack(spacing: 10) {
                    KeyCaps(keys: model.dictationKeys, size: .small)
                    Text("En attendant, dicte avec ce raccourci, puis colle avec ⌘V.")
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private var problem: String {
        switch model.controlAccess {
        case .none: return String(localized: "Comment faire")
        case .someApps: return String(localized: "Wispad n'a accès qu'à quelques apps")
        case .everywhere: return String(localized: "macOS retient ta touche")
        }
    }

    private var steps: [LocalizedStringKey] {
        switch model.controlAccess {
        case .none: return guide.steps(labels)
        case .someApps: return ControlGuide.widening(labels)
        case .everywhere: return ControlGuide.listening(labels)
        }
    }

    private struct Granted: View {
        var body: some View {
            Label("Autorisé", systemImage: "checkmark").font(.system(size: 12.5)).foregroundStyle(.secondary)
        }
    }
}
