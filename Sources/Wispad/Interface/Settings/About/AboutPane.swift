import AppKit
import SwiftUI
import WispadCore

/// Wispad lui-même : sa version, où demander de l'aide, et à qui il appartient.
struct AboutPane: View {
    var status = BuildStatus.shared

    var body: some View {
        Page(width: 600) {
            VStack(alignment: .leading, spacing: 34) {
                AboutHeader(status: status)
                HelpGroup()
                VersionsGroup(status: status)
                OpenSourceGroup()
            }
        }
    }
}

private struct AboutHeader: View {
    @Environment(AppModel.self) private var model
    var status: BuildStatus

    var body: some View {
        HStack(spacing: 20) {
            Image(nsImage: NSApp?.applicationIconImage ?? NSImage())
                .resizable()
                .interpolation(.high)
                .frame(width: 72, height: 72)
                .accessibilityHidden(true)
            PageTitle(title: status.versionLine, subtitle: summary)
            action.fixedSize()
        }
    }

    @ViewBuilder private var action: some View {
        if model.updater.isBusy, model.updateSheet != nil || model.updater.target != nil {
            ProgressView().controlSize(.small)
        } else if case .available(let release) = status.display {
            Button("Mettre à jour") { model.showUpdate(release) }.buttonStyle(.ink)
        } else {
            Button(status.manualPhase == .checking ? String(localized: "Recherche…") : String(localized: "Vérifier")) { model.checkForUpdates() }
                .buttonStyle(InkButtonStyle(tone: .quiet))
                .disabled(status.manualPhase == .checking || status.coolingDown)
        }
    }

    /// Le résultat d'une recherche à la main, sinon l'état connu.
    private var summary: String {
        if model.updater.isBusy { return model.updater.phase.detailText }
        if case .finished(let outcome) = status.manualPhase, outcome != .available { return outcome.message }
        switch status.display {
        case .available(let release): return DictationCoordinator.updateMessage(release.version)
        case .setAside(let release): return BuildStatus.setAsideMessage(release)
        case .upToDate: return String(localized: "À jour. Wispad vérifie tout seul, plusieurs fois par jour.")
        case .development(let freshness): return freshness.label ?? String(localized: "Compilé depuis les sources.")
        case .unknown: return String(localized: "Wispad cherche ses mises à jour tout seul.")
        }
    }
}

// MARK: - Aide

private struct HelpGroup: View {
    @Environment(AppModel.self) private var model
    @State private var isPreparing = false

    var body: some View {
        SettingGroup(String(localized: "Un souci, une idée")) {
            SettingRow(HelpPage.reportProblem.title,
                       String(localized: "Un ticket public sur GitHub. Colle-y le diagnostic : il ne contient rien de ce que tu dictes.")) {
                HStack(spacing: 8) {
                    Button("Copier le diagnostic") { prepare(model.copyDiagnostic) }.buttonStyle(.quiet).disabled(isPreparing)
                    Button("Ouvrir un ticket") { HelpPage.reportProblem.open() }.buttonStyle(.quiet)
                }
            }
            SettingRow(String(localized: "Enquêter avec ton agent"),
                       String(localized: "Un prompt pour Claude Code ou Codex : il cherche la cause sur ce Mac et prépare le ticket avec toi.")) {
                Button("Copier le prompt") { prepare(model.copyAgentPrompt) }.buttonStyle(.quiet).disabled(isPreparing)
            }
            SettingRow(String(localized: "Discuter"), String(localized: "Les idées et les questions, avec tout le monde.")) {
                HStack(spacing: 8) {
                    Button(HelpPage.proposeIdea.title) { HelpPage.proposeIdea.open() }.buttonStyle(.quiet)
                    Button(HelpPage.askQuestion.title) { HelpPage.askQuestion.open() }.buttonStyle(.quiet)
                }
            }
        }
    }

    private func prepare(_ copy: @escaping () async -> Void) {
        isPreparing = true
        Task {
            await copy()
            isPreparing = false
        }
    }
}

// MARK: - Versions

private struct VersionsGroup: View {
    @Environment(AppModel.self) private var model
    var status: BuildStatus
    @State private var isLoadingNotes = false

    var body: some View {
        SettingGroup(String(localized: "Versions")) {
            SettingRow(String(localized: "Nouveautés de cette version")) {
                Button(isLoadingNotes ? String(localized: "Chargement…") : String(localized: "Lire")) {
                    isLoadingNotes = true
                    Task {
                        await model.showWhatsNew()
                        isLoadingNotes = false
                    }
                }
                .buttonStyle(.quiet)
                .disabled(isLoadingNotes)
            }
            if status.kind == .release || model.previousReleases != nil { PreviousVersionRow(status: status) }
        }
    }
}

/// Revenir à une version précédente si une mise à jour pose problème, installée et vérifiée comme elle.
private struct PreviousVersionRow: View {
    @Environment(AppModel.self) private var model
    var status: BuildStatus
    @State private var chosen: ReleaseInfo?
    @State private var isUnavailable = false

    var body: some View {
        SettingRow(String(localized: "Revenir en arrière"), summary) { control }
            .task { if model.previousReleases == nil { await load() } }
            .alert(Text(verbatim: chosen.map { String(localized: "Revenir à la \($0.version.name) ?") } ?? ""),
                   isPresented: Binding(get: { chosen != nil }, set: { if !$0 { chosen = nil } }), presenting: chosen) { release in
                Button(String(localized: "Revenir à la \(release.version.name)")) { model.revert(to: release) }
                Button("Annuler", role: .cancel) {}
            } message: { _ in
                Text("Wispad l'installe et se relance. Tes réglages, tes clés et tes dictées restent, et la \(status.versionName) t'attend ici si tu changes d'avis.")
            }
    }

    @ViewBuilder private var control: some View {
        let updater = model.updater
        if updater.target != nil, updater.isBusy {
            if updater.canCancel { Button("Annuler") { updater.cancel() }.buttonStyle(.quiet) }
        } else if updater.target != nil, case .failed = updater.phase {
            Button("Fermer") { updater.dismissFailure() }.buttonStyle(.quiet)
        } else if let releases = model.previousReleases, !releases.isEmpty {
            Menu("Choisir une version") {
                ForEach(releases) { release in
                    Button { chosen = release } label: { Text(verbatim: label(release)) }
                }
            }
            .disabled(updater.isBusy)
        } else if isUnavailable {
            Button("Réessayer") { Task { await load() } }.buttonStyle(.quiet)
        }
    }

    private func load() async { isUnavailable = !(await model.loadPreviousReleases()) }

    private func label(_ release: ReleaseInfo) -> String {
        guard let date = release.publishedAt else { return release.version.name }
        return release.version.name + " · " + date.formatted(.dateTime.day().month(.wide))
    }

    private var summary: String {
        if model.updater.target != nil, model.updater.phase != .idle { return model.updater.phase.detailText }
        if isUnavailable { return String(localized: "GitHub ne répond pas : les versions précédentes sont introuvables pour l'instant.") }
        if model.previousReleases?.isEmpty == true { return String(localized: "Aucune version précédente à proposer.") }
        return String(localized: "Si une mise à jour te gêne, reprends celle d'avant.")
    }
}

// MARK: - Projet

private struct OpenSourceGroup: View {
    @State private var readsLicenses = false

    var body: some View {
        SettingGroup(String(localized: "Libre et gratuit"),
                     note: String(localized: "Ni compte, ni abonnement. Le code est ouvert, sous licence MIT : chacun peut le lire, le changer et le partager.")) {
            SettingRow(String(localized: "Le code"), String(localized: "Une étoile aide d'autres personnes à trouver Wispad.")) {
                Button("Ouvrir GitHub") { NSWorkspace.shared.open(FeedbackLinks.repositoryURL) }.buttonStyle(.quiet)
            }
            SettingRow(String(localized: "Le site"), String(localized: "Le mode d'emploi, les comparaisons et la suite du projet.")) {
                Button("Ouvrir le site") { NSWorkspace.shared.open(FeedbackLinks.websiteURL) }.buttonStyle(.quiet)
            }
            SettingRow(String(localized: "Les licences"), String(localized: "Le moteur de voix et ses modèles viennent aussi de projets libres.")) {
                Button("Lire") { readsLicenses = true }.buttonStyle(.quiet)
            }
        }
        .sheet(isPresented: $readsLicenses) { LicensesView() }
    }
}
