import AppKit
import SwiftUI
import WispadCore

/// Fenêtre de mise à jour : ce qu'apportent les versions à rattraper, puis l'installation en un clic. Pour la version
/// installée (« Nouveautés de cette version »), les mêmes notes, sans installation.
struct UpdateScreen: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let release = model.updateSheet {
            UpdatePage(release: release).id(release.version.description)
        } else {
            Palette.paper
        }
    }
}

struct UpdatePage: View {
    /// Versions montrées avant « Afficher les versions précédentes ».
    static let unfolded = 3

    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var release: ReleaseInfo
    var status: BuildStatus
    /// Images de contrôle : versions fournies, rien n'est demandé à GitHub.
    private let isFixed: Bool
    /// Versions présentées, la plus récente d'abord.
    @State private var releases: [ReleaseInfo]
    @State private var showsAll = false

    init(release: ReleaseInfo, releases: [ReleaseInfo]? = nil, status: BuildStatus = .shared) {
        self.release = release
        self.status = status
        isFixed = releases != nil
        _releases = State(initialValue: releases ?? status.missed(for: release) ?? [release])
    }

    /// Version déjà installée : ses nouveautés seulement.
    private var isInstalled: Bool { status.version.flatMap(SemanticVersion.init).map { release.version <= $0 } ?? false }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 32) {
                    header
                    ForEach(showsAll ? releases : Array(releases.prefix(Self.unfolded))) { item in
                        ReleaseNotesView(release: item, isNewest: item.version == release.version)
                    }
                    if releases.count > Self.unfolded || ReleaseCheck.mayMiss(releases) { more }
                }
                .frame(maxWidth: 520, alignment: .leading)
                .padding(.horizontal, 44)
                .padding(.top, 10)
                .padding(.bottom, 40)
                .frame(maxWidth: .infinity)
                .textSelection(.enabled)
            }
            .scrollContentBackground(.hidden)
            Hairline()
            UpdateFooter(release: release, isInstalled: isInstalled, checksPlace: !isFixed, status: status)
                .padding(.horizontal, 28)
                .padding(.vertical, 18)
        }
        .background(Palette.paper)
        .task {
            guard !isFixed, !isInstalled else { return }
            await status.loadMissedReleases(for: release)
            guard let missed = status.missed(for: release), missed.map(\.version) != releases.map(\.version) else { return }
            withAnimation(reduceMotion ? nil : Motion.settle) { releases = missed }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 18) {
            PageTitle(title: "Wispad \(release.version.name)", subtitle: subtitle)
            if let headline = ReleaseNotes.digest(release.notes).headline {
                Text(ReleaseText.inline(headline))
                    .font(.system(size: 16, weight: .medium))
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var subtitle: String {
        if isInstalled {
            guard let date = release.publishedAt else { return String(localized: "Ta version actuelle") }
            return String(localized: "Ta version, publiée le \(date.formatted(.dateTime.day().month(.wide)))")
        }
        let version = status.versionName
        return releases.count > 1 ? String(localized: "Tu as la \(version) : \(releases.count) versions à rattraper.")
            : String(localized: "Tu as la \(version).")
    }

    private var more: some View {
        HStack(spacing: 18) {
            if releases.count > Self.unfolded {
                let hidden = releases.count - Self.unfolded
                Button(showsAll ? String(localized: "Masquer les versions précédentes")
                       : hidden == 1 ? String(localized: "Afficher la version précédente")
                       : String(localized: "Afficher les \(hidden) versions précédentes")) {
                    withAnimation(reduceMotion ? nil : Motion.settle) { showsAll.toggle() }
                }
                .buttonStyle(.quiet)
            }
            if ReleaseCheck.mayMiss(releases) {
                Button("Toutes les versions sur GitHub") { NSWorkspace.shared.open(ReleaseCheck.releasesURL) }.buttonStyle(TextLinkStyle())
            }
        }
        .font(.system(size: 12.5))
    }
}

/// Une version : son numéro, sa date, puis ce qui change, la rubrique dans la marge.
struct ReleaseNotesView: View {
    var release: ReleaseInfo
    /// La plus récente a déjà son accroche en tête de page.
    var isNewest = false

    var body: some View {
        let digest = ReleaseNotes.digest(release.notes)
        VStack(alignment: .leading, spacing: 0) {
            SectionTitle(title: release.version.name, detail: release.publishedAt?.formatted(.dateTime.day().month(.wide)))
                .padding(.bottom, 10)
            if !isNewest, let headline = digest.headline {
                Text(ReleaseText.inline(headline))
                    .font(.system(size: 13.5))
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.bottom, 12)
            }
            if digest.isEmpty {
                Hairline()
                Text("Pas de notes pour cette version.").font(.system(size: 13)).foregroundStyle(.secondary).padding(.top, 12)
            }
            ForEach(Array(digest.sections.enumerated()), id: \.offset) { _, section in
                Hairline()
                HStack(alignment: .firstTextBaseline, spacing: 14) {
                    Text(section.kind.title ?? "")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Palette.faint)
                        .frame(width: 74, alignment: .leading)
                    VStack(alignment: .leading, spacing: 14) {
                        ForEach(Array(section.items.enumerated()), id: \.offset) { _, item in point(item) }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.vertical, 14)
                .accessibilityElement(children: .combine)
            }
        }
    }

    private func point(_ item: ReleaseDigest.Item) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            if let title = item.title {
                Text(ReleaseText.inline(title)).font(.system(size: 13.5, weight: .semibold))
            }
            Text(ReleaseText.inline(item.text))
                .font(.system(size: 13))
                .foregroundStyle(item.title == nil ? .primary : .secondary)
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// Le bas de la fenêtre : ce que fera le clic, où en est l'installation, ou ce qui l'a arrêtée.
private struct UpdateFooter: View {
    @Environment(AppModel.self) private var model
    var release: ReleaseInfo
    var isInstalled: Bool
    var checksPlace: Bool
    var status: BuildStatus
    /// Ce qui empêche l'installation ici, lu à l'ouverture.
    @State private var obstacle: UpdateInstallObstacle?

    var body: some View {
        Group {
            if isInstalled {
                buttons { close(String(localized: "Fermer"), isMain: true) }
            } else {
                switch model.updater.phase {
                case .idle: proposal
                case .failed(let failure): stopped(failure)
                case .downloading, .verifying, .waitingForDictation, .installing, .relaunching: progress
                }
            }
        }
        .onAppear { obstacle = isInstalled || !checksPlace ? nil : model.updater.obstacle(for: release, kind: status.kind) }
    }

    private var proposal: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let failure = model.mover.failure {
                note(failure.message, isWarning: true)
            } else if let obstacle {
                note(obstacle.note(movable: movable))
            } else if release.version == status.failedVersion {
                note(String(localized: "Cette version n'a pas démarré sur ce Mac. Si cela recommence, Wispad revient seul à la tienne."), isWarning: true)
            } else {
                note(explanation)
            }
            buttons {
                close(String(localized: "Plus tard"))
                Button(movable ? String(localized: "Ranger et relancer") : obstacle == nil ? String(localized: "Mettre à jour")
                       : String(localized: "Télécharger sur GitHub")) {
                    if movable { model.moveToApplications() } else { model.installUpdate(release) }
                }
                .buttonStyle(.ink)
                .keyboardShortcut(.defaultAction)
                .disabled(model.mover.isMoving)
            }
        }
    }

    private var progress: some View {
        VStack(alignment: .leading, spacing: 12) {
            ProgressThread(share: model.updater.phase.share)
            HStack {
                Text(model.updater.phase.detailText).font(.system(size: 12.5)).monospacedDigit().foregroundStyle(.secondary)
                Spacer(minLength: 12)
                if model.updater.canCancel { Button("Annuler") { model.updater.cancel() }.buttonStyle(.quiet) }
            }
            .frame(minHeight: 26)
        }
    }

    private func stopped(_ failure: UpdateFailure) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            note(failure.message, isWarning: true)
            buttons {
                close(String(localized: "Fermer"), isMain: !failure.canRetry)
                if failure.canRetry {
                    Button("Réessayer") { model.installUpdate(release) }.buttonStyle(.ink).keyboardShortcut(.defaultAction)
                }
            }
        }
    }

    private func buttons(@ViewBuilder _ content: () -> some View) -> some View {
        HStack(spacing: 8) {
            Button("Voir sur GitHub") { NSWorkspace.shared.open(release.pageURL) }
                .buttonStyle(TextLinkStyle(color: .secondary))
                .font(.system(size: 12.5))
            Spacer(minLength: 12)
            content()
        }
    }

    @ViewBuilder private func close(_ title: String, isMain: Bool = false) -> some View {
        let button = Button(title) { model.closeUpdate() }
        if isMain {
            button.buttonStyle(.ink).keyboardShortcut(.defaultAction)
        } else {
            button.buttonStyle(InkButtonStyle(tone: .quiet)).keyboardShortcut(.cancelAction)
        }
    }

    private func note(_ text: String, isWarning: Bool = false) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 9) {
            if isWarning { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Palette.caution) }
            Text(text).foregroundStyle(isWarning ? .primary : .secondary).fixedSize(horizontal: false, vertical: true)
        }
        .font(.system(size: 12.5))
    }

    /// Mal placé, mais Wispad sait se ranger lui-même.
    private var movable: Bool {
        if case .location = obstacle { return model.mover.destination != nil }
        return false
    }

    private var explanation: String {
        guard let bytes = release.diskImage?.size else {
            return String(localized: "Un clic suffit : Wispad la télécharge, vérifie sa signature et se relance. Tes réglages, tes clés et tes dictées restent.")
        }
        let size = bytes.formatted(.byteCount(style: .file))
        return String(localized: "Un clic suffit : Wispad la télécharge (\(size)), vérifie sa signature et se relance. Tes réglages, tes clés et tes dictées restent.")
    }
}
