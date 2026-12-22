import AppKit
import SwiftUI
import UniformTypeIdentifiers
import WispadCore

/// Passer ses réglages et son dictionnaire d'un appareil à l'autre, une fois, sans synchro.
struct ConfigurationGroup: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        SettingGroup(String(localized: "Sans synchro"), note: String(localized: "Tes réglages et ton dictionnaire dans un fichier. Jamais tes dictées ni tes clés.")) {
            SettingRow(String(localized: "Fichier de configuration"), String(localized: "À l'import, Wispad montre ce qui changera avant d'y toucher.")) {
                HStack(spacing: 8) {
                    Button("Exporter…", action: export).buttonStyle(.quiet)
                    Button("Importer…") { model.chooseConfiguration() }.buttonStyle(.quiet)
                }
            }
            SettingRow(String(localized: "Avec ton agent"), String(localized: "Un prompt pour Claude Code ou Codex : il installe Wispad sur l'autre appareil et applique ta configuration.")) {
                Button("Copier le prompt", action: copyPrompt).buttonStyle(.quiet)
            }
        }
    }

    private func export() {
        let file = model.exportConfiguration()
        let panel = NSSavePanel()
        panel.nameFieldStringValue = ConfigurationText.fileName(file.exportedAt)
        panel.allowedContentTypes = [.wispadConfiguration]
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try file.encoded().write(to: url, options: .atomic)
            model.statusBanner = String(localized: "Configuration exportée : \(url.lastPathComponent).")
        } catch {
            model.statusBanner = String(localized: "Impossible d'écrire le fichier de configuration.")
        }
    }

    private func copyPrompt() {
        guard let prompt = try? model.agentPrompt(for: model.exportConfiguration()) else { return }
        model.dependencies.copyText(prompt)
        model.statusBanner = String(localized: "Prompt copié : colle-le dans ton agent, sur l'autre appareil.")
    }
}

/// Ce que contient un fichier de configuration, avant tout changement. Chaque partie se choisit.
struct ConfigurationImportSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    var pending: ConfigurationImport
    @State private var wantsSettings = true
    @State private var wantsTerms = true

    var body: some View {
        let changes = pending.settingsChanges, terms = pending.newTerms
        VStack(alignment: .leading, spacing: 24) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Importer cette configuration ?").font(.display(20)).foregroundStyle(Palette.title)
                Text(ConfigurationText.originLine(pending.file.origin, exportedAt: pending.file.exportedAt))
                    .font(.system(size: 12.5)).foregroundStyle(.secondary)
            }
            VStack(spacing: 0) {
                SettingToggle(String(localized: "Réglages"), settingsDetail(changes), isOn: changes > 0 ? $wantsSettings : .constant(false)).disabled(changes == 0)
                SettingToggle(String(localized: "Dictionnaire"), termsDetail(terms.map(\.term)), isOn: terms.isEmpty ? .constant(false) : $wantsTerms).disabled(terms.isEmpty)
                Hairline()
            }
            VStack(alignment: .leading, spacing: 8) {
                if pending.file.isNewerFormat {
                    Text("Ce fichier vient d'une version plus récente : ce que celle-ci ne connaît pas est ignoré.").foregroundStyle(Palette.caution)
                }
                Text("Ton micro, tes clés et l'ouverture à la connexion ne bougent pas.").foregroundStyle(.secondary)
            }
            .font(.system(size: 12))
            .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Spacer()
                Button("Annuler") {
                    model.pendingConfigurationImport = nil
                    dismiss()
                }
                .buttonStyle(InkButtonStyle(tone: .quiet))
                .keyboardShortcut(.cancelAction)
                Button("Importer") {
                    model.applyImport(pending, settings: importsSettings, dictionary: importsTerms)
                    dismiss()
                }
                .buttonStyle(.ink)
                .keyboardShortcut(.defaultAction)
                .disabled(!importsSettings && !importsTerms)
            }
        }
        .padding(28)
        .frame(width: 500)
        .background(Palette.paper)
    }

    private var importsSettings: Bool { wantsSettings && pending.settingsChanges > 0 }
    private var importsTerms: Bool { wantsTerms && !pending.newTerms.isEmpty }

    private func settingsDetail(_ changes: Int) -> String {
        switch changes {
        case 0: return String(localized: "Les mêmes que sur ce Mac.")
        case 1: return String(localized: "1 réglage changera.")
        default: return String(localized: "\(changes) réglages changeront.")
        }
    }

    private func termsDetail(_ terms: [String]) -> String {
        guard !terms.isEmpty else { return String(localized: "Aucun mot nouveau.") }
        let preview = terms.prefix(4).joined(separator: ", ") + (terms.count > 4 ? "…" : "")
        return terms.count == 1 ? String(localized: "1 mot nouveau : \(preview)") : String(localized: "\(terms.count) mots nouveaux : \(preview)")
    }
}
