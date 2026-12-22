import AppKit
import WispadCore
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, MainMenuActions {
    private var model: AppModel?
    private var hotkeys: HotkeyMonitor?
    private var statusItem: StatusItem?
    private var windows: AppWindows?
    private var retentionTimer: Timer?
    private var pendingReopen = false
    /// Fichier ouvert avec Wispad avant la fin du lancement : montré dès que l'app est prête.
    private var pendingConfigurationURL: URL?
    private var rescue: StartupRescue?

    func applicationDidFinishLaunching(_ notification: Notification) {
        #if DEBUG
        // Diagnostic de lecture : pas de Dock, pas de fenêtre, pas d'activation.
        if CommandLine.arguments.contains("--window-context-probe") {
            WindowTextProbe.runDiagnostic(arguments: CommandLine.arguments)
        }
        #endif
        let status = BuildStatus.shared
        if let version = status.version, CrashWatch.shouldWatch(arguments: CommandLine.arguments, kind: status.kind),
           StartupRescue.begin(version) >= StartupRescue.limit {
            return showRescue(version, .unfinishedLaunches)
        }
        launch()
    }

    /// Fenêtre de secours à la place du lancement ; « Ouvrir quand même » le reprend.
    private func showRescue(_ version: String, _ reason: StartupRescue.Reason) {
        let rescue = StartupRescue(version: version, reason: reason) { [weak self] in
            self?.rescue = nil
            self?.launch()
        }
        self.rescue = rescue
        rescue.show()
        // Arrêté en pleine dictée, Wispad a pu laisser le son coupé : il revient sans attendre la réponse.
        OutputMuter.shared.restore()
    }

    private func launch() {
        MainMenu.install()
        AppSettings.removeRetiredKeys()
        APIKeys.Vault.adoptCommands()
        // Wispad a pu quitter en pleine dictée, son coupé : on le rétablit.
        OutputMuter.shared.restore()
        SoundCues.prepare()
        AudioInputDevices.prepare()
        _ = ClipboardReading.ready
        LocalHearingEngine.prepare()
        // Base d'une version précédente : copiée hors du fil principal avant que celle-ci la fasse évoluer.
        guard let support = try? AppPaths.supportDirectory() else { return openModel() }
        let backup = HistoryBackup(database: support.appendingPathComponent(AppIdentity.databaseName))
        guard backup.isDueBeforeOpening else { return openModel() }
        Task {
            await AppModel.audioPurgeQueue.run { try? backup.make() }
            openModel()
        }
    }

    private func openModel() {
        do {
            let model = try AppModel()
            self.model = model
            Task.detached(priority: .utility) { [language = model.settings.language] in LanguageData.prepare(for: language) }
            let moved = CommandLine.arguments.contains(AppMover.argument)
            // L'ouverture à la connexion suit l'app à sa nouvelle place.
            if moved, model.settings.launchAtLogin { try? LoginItemController.setEnabled(true) }
            RetiredFeatures.removeLeftovers(in: model.supportURL)
            RetiredFeatures.exportMeetingNotes(from: model.store, to: model.supportURL)
            // Avant toute fenêtre (accueil compris) : l'apparence choisie, sinon celle de macOS.
            AppearanceSwitcher.apply(model.settings.appearance, animated: false)
            model.overlay.install(model: model)
            // Réduire le bruit et l'écho : traitement préparé au repos, micro fermé, pour une première dictée rapide.
            model.prepareVoiceIsolation()
            let hotkeys = HotkeyMonitor()
            hotkeys.start(model: model)
            model.hotkeys = hotkeys
            self.hotkeys = hotkeys
            let windows = AppWindows(model: model)
            self.windows = windows
            model.onOpen = { windows.show($0) }
            model.onClose = { windows.close($0) }
            model.dockIconChanged = { windows.updateDockIcon() }
            // Info.plist garde LSUIElement : les modes de test et de diagnostic restent invisibles.
            windows.updateDockIcon()
            if let url = pendingConfigurationURL {
                pendingConfigurationURL = nil
                DispatchQueue.main.async { [weak self] in self?.openConfiguration(url) }
            }
            let statusItem = StatusItem(model: model)
            self.statusItem = statusItem
            model.coordinator.onChange = { statusItem.update() }
            #if DEBUG
            if CommandLine.arguments.contains("--status-diagnostic") {
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                    print(statusItem.diagnostic)
                    exit(0)
                }
            }
            #endif
            // Dernière release (ou, pour un build de développement, retard sur le dépôt public) : en arrière-plan, après
            // le démarrage, puis toutes les 6 heures. Une version plus récente est rappelée une fois dans la bulle.
            // Les notes des versions sautées sont lues aussitôt : la fenêtre de mise à jour s'ouvre complète.
            BuildStatus.shared.onAvailable = { [weak model] release in
                model?.noteAvailableRelease(release)
                Task { await BuildStatus.shared.loadMissedReleases(for: release) }
            }
            BuildStatus.shared.mayContactYatofix = { [weak model] in model?.settings.contactsYatofix == true }
            BuildStatus.shared.start()
            model.updater.removeLeftovers()
            Task { @MainActor in
                try? await Task.sleep(for: UpdateTrial.duration)
                StartupRescue.finish()
                await model.updater.concludeTrial()
            }
            // Relance technique ou diagnostic : aucune fenêtre, même si le coffre ne répond pas.
            let quiet = ["--status-diagnostic", "--window-context-probe", "--background", "--offscreen"]
                .contains(where: CommandLine.arguments.contains)
            // `--section dictionary` (ou autre) ouvre directement cette fenêtre, sans attendre les clés.
            let requested = Destination(arguments: CommandLine.arguments)
            // Relancé par une mise à jour en un clic : seule la bulle le confirme. Ni fenêtre, ni notes, ni icône dans le
            // Dock : relancé en arrière-plan, Wispad ne peut pas prendre le premier plan, et macOS faisait rebondir
            // l'icône jusqu'à ce qu'on ouvre l'app (2 novembre 2026). Une dictée qui commence remplace la bulle.
            if CommandLine.arguments.contains("--updated") { model.announceUpdated() }
            // Après une fermeture inattendue (plantage) : la dictée en cours est retrouvée et rangée dans l'historique,
            // la bulle le dit, sans fenêtre.
            let toolMode = ["--status-diagnostic", "--window-context-probe", "--offscreen"].contains(where: CommandLine.arguments.contains)
            if !toolMode {
                model.followVoice()
                NetworkStatus.shared.whenBack { [weak model] in Task { @MainActor in model?.voice.resume() } }
                model.coordinator.cancelledAudio.forget(in: model.audioDirectory)
                let recovered = model.coordinator.recoverInterruptedDictation()
                if let message = model.historyRescueMessage {
                    model.statusBanner = message
                    model.coordinator.announce(message, relay: false, seconds: 12)
                } else if recovered {
                    model.coordinator.announce(String(localized: "Wispad s'est fermé pendant une dictée : elle t'attend dans l'historique."),
                                               relay: false, seconds: 6)
                } else if CommandLine.arguments.contains("--recovered") {
                    model.coordinator.announce(String(localized: "Wispad a redémarré après une fermeture inattendue."), relay: false)
                } else if let failed = UpdateTrial.revertedVersion(in: CommandLine.arguments) {
                    model.coordinator.announce(UpdateTrial.revertedMessage(failed: failed, installed: BuildStatus.shared.version),
                                               relay: false, info: true, seconds: DictationCoordinator.updateSeconds)
                } else if moved, model.onboarding == nil {
                    model.coordinator.announce(String(localized: "Wispad est rangé dans Applications : l'ancienne copie ne sert plus."),
                                               relay: false, seconds: DictationCoordinator.updateSeconds)
                }
            }
            if !quiet, let requested { model.open(requested) }
            retentionTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak model] _ in
                Task { @MainActor in await model?.purgeAudioOffMain() }
            }
            // Toujours chaque minute, à quelques secondes près : macOS peut grouper ce réveil avec d'autres au repos.
            retentionTimer?.tolerance = 6
            model.startUpkeep()
            Task { @MainActor in
                await model.refreshKeys()
                model.sync.start(model: model)
                guard !quiet, requested == nil else { return }
                if model.onboarding != nil {
                    model.open(.welcome)
                } else if let obstacle = model.voiceObstacle, !obstacle.solvesItself {
                    model.openSettings(.engines)
                }
            }
        } catch {
            // Nouvelle version à l'essai : l'ancienne savait lire ces données, la veille la remet en place.
            CrashWatch.giveUpTrial()
            if CommandLine.arguments.contains("--background") || CommandLine.arguments.contains("--offscreen") || CommandLine.arguments.contains("--status-diagnostic") || CommandLine.arguments.contains("--window-context-probe") {
                print("Démarrage de Wispad impossible : stockage local indisponible.")
                NSApp.terminate(nil)
                return
            }
            let status = BuildStatus.shared
            if status.kind == .release, let version = status.version {
                // Cet arrêt-là est expliqué : il ne compte pas parmi ceux qui surprennent.
                StartupRescue.finish()
                return showRescue(version, .unreadableData(error.localizedDescription))
            }
            let alert = NSAlert()
            alert.messageText = String(localized: "Wispad ne peut pas démarrer")
            alert.informativeText = error.localizedDescription
            alert.runModal()
            NSApp.terminate(nil)
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        CrashWatch.noteQuit()
        // Fenêtre de secours quittée : elle doit revenir au lancement suivant.
        if model != nil { StartupRescue.finish() }
        model?.settingsWriter.flush()
        model?.sync.flushConfig()
        retentionTimer?.invalidate()
        model?.historyPlayer.close()
        model?.coordinator.cancel()
        if let model { model.coordinator.cancelledAudio.forget(in: model.audioDirectory) }
        OutputMuter.shared.restore()
        // Dictée encore au presse-papiers : ce que l'utilisateur avait copié revient avant la fermeture.
        ClipboardKeeper.general.giveBack()
    }

    /// Fichier ouvert avec Wispad (Finder, « open -a Wispad fichier.wispad », agent) : une configuration est montrée
    /// dans la fenêtre avant tout changement.
    func application(_ application: NSApplication, open urls: [URL]) {
        guard let url = urls.first else { return }
        guard model != nil else {
            pendingConfigurationURL = url
            return
        }
        openConfiguration(url)
    }

    private func openConfiguration(_ url: URL) {
        guard let model else { return }
        if url.scheme?.lowercased() == "wispad-sync" {
            model.sync.stagePairingImport(url.absoluteString)
            model.openSettings(.sync)
            return
        }
        model.open(model.onboarding == nil ? .settings(.general) : .welcome)
        model.openConfiguration(at: url)
    }

    /// Ouverture à la main (Dock, Spotlight, Finder) alors que Wispad tourne déjà : on montre la fenêtre.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        // Une relance `open -g` ne doit pas activer l'app. Finder/Dock l'activent eux-mêmes ;
        // si leur événement arrive tôt, attendre cette activation avant de montrer la fenêtre.
        guard sender.isActive else {
            pendingReopen = true
            return false
        }
        pendingReopen = false
        model?.open(.main(nil))
        return true
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        // Retour de Réglages Système : une autorisation a pu y être retirée ou rendue. Les réglages
        // le montrent aussitôt, sans attendre qu'on rouvre l'écran ; lu hors du fil principal.
        model?.refreshPermissionsInBackground()
        guard pendingReopen else { return }
        pendingReopen = false
        model?.open(.main(nil))
    }

    // MARK: - Menu principal

    func openAbout() { model?.openSettings(.about) }
    func searchUpdates() { model?.checkForUpdates() }
    func openSettings() { model?.open(.settings(nil)) }

    func openTab(_ sender: NSMenuItem) {
        guard MainTab.allCases.indices.contains(sender.tag) else { return }
        model?.open(.main(MainTab.allCases[sender.tag]))
    }

    func focusSearch() { windows?.focusSearch() }

    func toggleBlur(_ sender: NSMenuItem) {
        guard let model else { return }
        model.setDisplayChoice(\.blurRecentDictations, !model.settings.blurRecentDictations)
    }

    /// Ces pages s'ouvrent dans le navigateur, sans montrer la fenêtre de Wispad.
    func openWebsite() { NSWorkspace.shared.open(FeedbackLinks.websiteURL) }
    func reportProblem() { HelpPage.reportProblem.open() }
    func proposeIdea() { HelpPage.proposeIdea.open() }
}

extension AppDelegate: NSMenuItemValidation {
    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(MainMenuActions.toggleBlur(_:)): item.state = model?.settings.blurRecentDictations == true ? .on : .off
        case #selector(MainMenuActions.openTab(_:)):
            item.state = model?.settings.mainTab == MainTab.allCases[item.tag] ? .on : .off
        case #selector(MainMenuActions.focusSearch): return windows?.canSearch == true
        default: break
        }
        return true
    }
}
