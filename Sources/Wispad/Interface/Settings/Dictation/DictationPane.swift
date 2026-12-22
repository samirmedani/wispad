import SwiftUI
import WispadCore

/// Comment on parle à Wispad : la touche, le micro, et ce qui se passe quand on la relâche.
struct DictationPane: View {
    @Environment(AppModel.self) private var model
    /// Raccourci montré par le clavier : celui de la ligne sous la souris, la dictée sinon.
    @State private var showsPaste = false
    var fnUsage: () -> Int? = PermissionCenter.fnUsage

    var body: some View {
        SettingsPage(pane: .dictation) {
            VStack(alignment: .leading, spacing: 20) {
                notice
                stage
                shortcuts
            }
            MicrophoneGroup()
            SettingGroup(String(localized: "Quand tu as fini")) {
                SettingToggle(String(localized: "Maj pour envoyer"),
                              String(localized: "Appuie sur Maj avant de relâcher : le texte s'écrit, puis Entrée l'envoie."),
                              isOn: model.setting(\.sendWithShift))
                SettingToggle(String(localized: "Trouver où écrire"),
                              String(localized: "Sans curseur dans un champ, Wispad choisit le plus probable de la fenêtre : le message, la réponse, le dernier utilisé."),
                              isOn: model.setting(\.findProbableInput))
            }
        }
        .onDisappear { model.stopRecordingShortcuts() }
    }

    @ViewBuilder private var notice: some View {
        if let app = blocker {
            NoticeRow(symbol: "lock.fill", title: String(localized: "« \(app) » garde le clavier pour lui"),
                      message: String(localized: "Un champ de mot de passe y est ouvert : macOS cache alors tes touches à toutes les autres apps, Wispad compris."))
        } else if FunctionKey.settingMatters(shortcutIsFn: model.settings.keyCode == ChordMatcher.functionKeyCode, usage: fnUsage()) {
            NoticeRow(symbol: "globe", title: String(localized: "macOS se sert aussi de la touche fn"),
                      message: String(localized: "Règle « Appuyer sur la touche 🌐 pour » sur « Ne rien faire »."),
                      action: String(localized: "Ouvrir")) { PermissionCenter.openKeyboardSettings() }
        }
    }

    private var stage: some View {
        let paste = model.isRecordingPasteShortcut || (showsPaste && !model.isRecordingShortcut)
        return KeyboardStage(keys: paste ? ShortcutKeys.paste(model.settings.pasteLastShortcut) : model.chosenKeys,
                             isRecording: model.isRecordingShortcut || model.isRecordingPasteShortcut)
    }

    private var shortcuts: some View {
        let paste = model.settings.pasteLastShortcut
        return SettingGroup {
            ShortcutRow(title: String(localized: "Dicter"),
                        detail: String(localized: "Maintiens pour parler. Deux appuis rapides : mains libres."),
                        keys: model.chosenKeys, isRecording: model.isRecordingShortcut, problem: model.shortcutProblem,
                        record: { model.startRecordingShortcut() })
            ShortcutRow(title: String(localized: "Recoller la dernière dictée"),
                        detail: String(localized: "Quand le texte n'est pas arrivé au bon endroit."),
                        keys: ShortcutKeys.paste(paste),
                        isOn: Binding(get: { paste.enabled }, set: { model.setPasteShortcutEnabled($0) }),
                        isRecording: model.isRecordingPasteShortcut, problem: model.pasteShortcutProblem,
                        record: { model.startRecordingPasteShortcut() },
                        reset: paste.canReset ? { model.resetPasteShortcut() } : nil)
                .onHover { showsPaste = $0 }
        }
    }

    /// Une autre app tient le clavier (saisie sécurisée) : le raccourci ne répond pas, et ce n'est pas sa faute.
    private var blocker: String? {
        guard let state = model.secureInput, state.pid != ProcessInfo.processInfo.processIdentifier else { return nil }
        return state.appName
    }
}

extension PasteShortcut {
    /// Une autre combinaison que celle d'origine, activée ou non.
    var canReset: Bool { !sameCombination(as: .standard) }
}

/// Un raccourci : ses touches, et de quoi en choisir un autre sur place.
private struct ShortcutRow: View {
    @Environment(AppModel.self) private var model
    var title: String
    var detail: String
    var keys: [ShortcutKey]
    /// Nil : ce raccourci ne se coupe pas.
    var isOn: Binding<Bool>? = nil
    var isRecording: Bool
    var problem: String?
    var record: () -> Void
    var reset: (() -> Void)? = nil

    var body: some View {
        SettingLine {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 12) {
                    SettingLabel(title: title, detail: detail).frame(maxWidth: .infinity, alignment: .leading)
                    if isRecording {
                        Button("Annuler") { model.stopRecordingShortcuts() }.buttonStyle(.quiet)
                    } else {
                        KeyCaps(keys: keys).opacity(isOn?.wrappedValue == false ? 0.4 : 1)
                        if let reset {
                            IconButton("arrow.counterclockwise", String(localized: "Revenir à \(KeyLabels.describe(PasteShortcut.standard))"), action: reset)
                        }
                        Button("Changer", action: record).buttonStyle(.quiet)
                    }
                    if let isOn {
                        Toggle(title, isOn: isOn).toggleStyle(.switch).controlSize(.small).labelsHidden()
                    }
                }
                if let problem {
                    Label(problem, systemImage: "exclamationmark.triangle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(Palette.caution)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}
