import SwiftUI
import WispadCore

struct GeneralPane: View {
    @Environment(AppModel.self) private var model
    @State private var tuningSounds = false

    var body: some View {
        SettingsPage(pane: .general) {
            SettingGroup(String(localized: "Langue")) {
                SettingRow(String(localized: "Je dicte en"),
                           String(localized: "« Automatique » reconnaît la langue à chaque dictée. Une langue choisie se trompe moins.")) {
                    Picker("Je dicte en", selection: model.setting(\.language)) {
                        ForEach(DictationLanguage.allCases) { Text($0.label).tag($0) }
                    }
                }
            }
            SettingGroup(String(localized: "Sur ce Mac")) {
                SettingToggle(String(localized: "Ouvrir à la connexion"),
                              String(localized: "Wispad est prêt dès que ton Mac l'est."),
                              isOn: Binding(get: { model.settings.launchAtLogin }, set: { model.setLaunchAtLogin($0) }))
                SettingToggle(String(localized: "Icône dans le Dock"),
                              String(localized: "Sans elle, Wispad reste dans la barre des menus."),
                              isOn: model.setting(\.showInDock) { model.dockIconChanged?() })
                SettingRow(String(localized: "Apparence")) {
                    Segments(selection: model.setting(\.appearance) { AppearanceSwitcher.apply(model.settings.appearance, animated: true) },
                             options: AppAppearance.allCases) { $0.title }
                }
            }
            SettingGroup(String(localized: "Sons")) {
                SettingToggle(String(localized: "Sons de début et de fin"),
                              String(localized: "Deux notes brèves : le micro écoute, le texte arrive."), isOn: model.setting(\.soundsEnabled))
                if model.settings.soundsEnabled {
                    volume(String(localized: "Volume"), \.soundsVolume, preview: .start)
                    if tuningSounds || model.settings.startSoundVolume != 1 || model.settings.endSoundVolume != 1 {
                        volume(String(localized: "Au début"), \.startSoundVolume, preview: .start)
                        volume(String(localized: "À la fin"), \.endSoundVolume, preview: .stop)
                    } else {
                        SettingMore(String(localized: "Régler le début et la fin séparément")) { tuningSounds = true }
                    }
                }
            }
            SettingGroup(String(localized: "Temps gagné")) {
                SettingSlider(title: String(localized: "Ta vitesse au clavier"),
                              detail: String(localized: "Sert à calculer le temps que la dictée te fait gagner."),
                              value: model.setting(\.typingWPM), range: 20...120, step: 5) { String(localized: "\(Int($0)) mots/min") }
            }
            SettingGroup {
                SettingRow(String(localized: "Premiers pas"), String(localized: "Micro, autorisations, raccourci et essai, comme au premier jour.")) {
                    Button("Revoir") { model.replayOnboarding() }.buttonStyle(InkButtonStyle(tone: .quiet, compact: true))
                }
            }
        }
    }

    private func volume(_ title: String, _ path: WritableKeyPath<AppSettings, Double>, preview: DictationCue) -> some View {
        SettingSlider(title: title, value: model.setting(path), range: AppSettings.soundVolumeRange, step: 0.05,
                      text: { $0.formatted(.percent.precision(.fractionLength(0))) },
                      finished: { model.dependencies.playCue(preview, model.settings.volume(for: preview)) })
    }
}
