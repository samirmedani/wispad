import AppKit
import CryptoKit
import WispadCore
import SwiftUI

// Outil de développement : absent de la version Release.
#if DEBUG

/// `--design-preview [--section usage] [--dark|--light] [--banner] [--relay]` : fenêtre principale
/// remplie de données fictives. Ni micro, ni raccourci global, ni coffre, ni API, ni réglages réels :
/// tout vit dans un dossier temporaire, hors écran par défaut, sans focus ni icône du Dock.
/// `--show-window` permet un aperçu visible uniquement sur demande explicite de l'utilisateur.
/// `--offscreen` force toujours le rendu hors écran, même si `--show-window` est présent.
/// `--history-count N` ajoute N longues dictées fictives le même jour ; `--performance-probe`
/// mesure deux ouvertures de l'historique, séparées par un retour à l'accueil, puis un défilement simulé
/// (`--scroll-steps N`, 240 par défaut) vers le bas puis vers le haut, et quitte. `--sections-probe` mesure
/// l'ouverture de chaque écran, deux fois, sans défilement.
/// `--audio-preview` ouvre le lecteur avec un WAV silencieux de 30 secondes, entièrement fictif.
/// `--fallback-preview` ajoute des bascules fictives et ouvre Consommation.
/// `--blur-recent` masque les extraits fictifs de la carte d'accueil.
/// `--details-preview` ajoute un diagnostic fictif avec bascule et retranscription.
/// `--usage-accuracy-preview` ajoute des coûts inconnus pour contrôler les minimums affichés.
/// `--hover-preview` montre les accents de survol ; `--reduce-motion` vérifie le mode sans mouvement.
/// `--privacy-text-preview` rend aussi le composant de texte visible/masqué, sans limite du cache AppKit.
/// `--customer-preview` : clés enregistrées dans le fichier local, une clé xAI fictive.
/// `--balance-preview` : soldes fictifs, avec le détail du compte xAI (clé de gestion), et ouvre Consommation.
/// `--report-preview` : rend aussi le détail de la première dictée, saisie « Signaler une erreur » ouverte.
/// `--onboarding-step <étape> [--onboarding-state done|failed|progress]` : une étape du premier lancement guidé
/// avec un état fictif (réussi, problème, en cours), sans aucune demande d'autorisation.
/// `--shortcut-preview custom|long|disabled|recording` : Réglages › Raccourci avec des raccourcis fictifs.
/// --meetings-preview affiche une prise en attente, --retry-preview les dictées à reprendre.
/// `--settings-tab general|dictation|formatting|bubble|privacy|permissions|help` : onglet de Réglages.
/// `--previous-versions-preview` : Réglages › Aide avec des versions précédentes fictives, rien n'est demandé à GitHub.
/// `--period today|days7|days30|all` : période de l'Accueil et de Consommation (« all » : durée d'utilisation, coût par
/// mois face aux abonnements).
/// `--providers-advanced` : Fournisseurs avec les réglages avancés dépliés. `--model-picker voice|voiceRelay|correction|
/// correctionRelay` : rend aussi le sélecteur de modèle ouvert (« .picker.png ») ; `--expand-models` y déplie les listes
/// complètes, `--picker-key-form <compte>` y ouvre la saisie d'une clé. Avec `--keys-preview` ou `--customer-preview`, les
/// listes de modèles sont fictives : rien n'est demandé aux fournisseurs.
/// `--profile-count N` : N dictées fictives du Profil, de la longueur des vraies ; `--profile-probe` mesure trois
/// ouvertures du Profil, séparées par un retour à l'Accueil (temps jusqu'au contenu, écran d'attente vu ou non), et quitte.
/// `--profile-brain` affiche le cerveau ; `--profile-hide tics,fixes` masque ces cartes ; `--profile-topics-intro`
/// ouvre le cerveau sur « Sujets · IA » avant toute analyse (avec `--keys-preview` pour une clé de correction
/// fictive) ; `--profile-cards-preview` rend aussi le panneau « Personnaliser » (`.cards.png`).
@MainActor
enum DesignPreview {
    static func run(arguments: [String]) {
        let app = NSApplication.shared
        let offscreen = arguments.contains("--offscreen") || arguments.contains("--background") || !arguments.contains("--show-window")
        // Hors écran : app d'arrière-plan, qui ne peut jamais passer au premier plan. En « accessoire », macOS
        // l'activait au lancement : le 16 octobre, chaque aperçu prenait le focus 1 à 2 s et une dictée en cours
        // perdait son app cible (collage retenu, ⌘V parti dans l'aperçu).
        app.setActivationPolicy(offscreen ? .prohibited : .accessory)
        if arguments.contains("--dark") { app.appearance = NSAppearance(named: .darkAqua) }
        if arguments.contains("--light") { app.appearance = NSAppearance(named: .aqua) }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("wispad-design-preview-\(UUID().uuidString)")
        let performanceProbe = arguments.contains("--performance-probe") || arguments.contains("--sections-probe")
        let audioPreview = arguments.contains("--audio-preview")
        let historyCount: Int?
        if let index = arguments.firstIndex(of: "--history-count"),
           arguments.indices.contains(index + 1), let count = Int(arguments[index + 1]) {
            historyCount = min(max(count, 0), 20_000)
        } else {
            historyCount = nil
        }
        let model: AppModel
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            var dependencies = AppDependencies()
            let customerPreview = arguments.contains("--customer-preview")
            // `--keys-preview` : clés fictives dans le fichier de l'app, la clé TypeSafe coupée ; `--add-key-preview` ouvre
            // l'ajout avec une clé fictive de la forme DeepSeek.
            let keysPreview = arguments.contains("--keys-preview")
            dependencies.keyStore = customerPreview || keysPreview ? .file : .vault
            dependencies.loadKey = { account in
                if keysPreview { return Self.previewKeys[account] }
                return customerPreview && account == ProviderID.xai.rawValue ? "fixture-key" : nil
            }
            dependencies.refreshKeys = { customerPreview || keysPreview }
            model = try AppModel(supportDirectory: directory, settings: AppSettings(), dependencies: dependencies)
            model.sync.config.deviceName = "MacBook Pro"
            if keysPreview { model.settings.disabledKeys = [APIKeys.typesafe] }
            if arguments.contains("--add-key-preview") { model.newKeyDraft = "sk-" + String(repeating: "0", count: 28) + "beef" }
            var audioURL: URL?
            if audioPreview {
                let url = directory.appendingPathComponent("preview.wav")
                let bytes = 30 * 24_000 * 2
                var wav = WAVHeader.make(dataBytes: bytes, sampleRate: 24_000)
                wav.append(Data(repeating: 0, count: bytes))
                try wav.write(to: url)
                audioURL = url
            }
            try seed(model.store, historyCount: historyCount, audioURL: audioURL)
            if let index = arguments.firstIndex(of: "--section"), arguments.indices.contains(index + 1),
               arguments[index + 1] == AppSection.dictionary.rawValue {
                try seedDictionaryInsights(model.store)
            }
            if arguments.contains("--details-preview") { try seedDetails(model.store) }
            let profileCount = arguments.firstIndex(of: "--profile-count")
                .flatMap { arguments.indices.contains($0 + 1) ? Int(arguments[$0 + 1]) : nil }
                .map { min(max($0, 0), 20_000) }
            if arguments.contains("--profile-preview") || profileCount != nil { try seedProfile(model.store, count: profileCount) }
            if arguments.contains("--fallback-preview") { try seedFallbacks(model.store) }
            if arguments.contains("--usage-accuracy-preview") {
                for api in [UsageAPI.deepSeekCleanup, .openAIFile] {
                    try model.store.insertUsage(UsageEvent(api: api, model: "fixture", costUSD: nil, succeeded: false))
                }
            }
            if arguments.contains("--meetings-preview") {
                let meeting = MeetingRecord(title: "Atelier de jardinage", userNotes: "Choisir les semis pour le printemps.")
                try model.store.upsertMeeting(meeting)
                let take = MeetingTake(directory: model.meetingDirectory)
                try model.store.registerMeetingAudio(take.id, meetingID: meeting.id)
                let stream = try WAVStream(url: take.url, sampleRate: 16_000)
                stream.append(Data(repeating: 0, count: 32_000))
                stream.close()
            }
            model.reload()
        } catch {
            print("Aperçu impossible : \(error.localizedDescription)")
            return
        }
        if !performanceProbe, let index = arguments.firstIndex(of: "--section"),
           arguments.indices.contains(index + 1) {
            let raw = arguments[index + 1]
            if raw == "history" {
                model.selectedSection = .home
            } else if raw == "usage" {
                model.settings.statsTab = .usage
                model.selectedSection = .profile
            } else if let section = AppSection(rawValue: raw) {
                model.selectedSection = section
            }
        }
        if audioPreview, let record = model.history.first(where: { $0.audioPath != nil }) {
            model.selectedSection = .home
            model.play(record)
            model.historyPlayer.stop()
        }
        if arguments.contains("--fallback-preview") || arguments.contains("--usage-accuracy-preview") {
            model.settings.statsTab = .usage
            model.selectedSection = .profile
        }
        if arguments.contains("--profile-preview") {
            model.settings.statsTab = .profile
            model.selectedSection = .profile
        }
        if arguments.contains("--remote-keys-preview") {
            KeySourceRow.previewCommand = "ssh mon-serveur 'cat ~/.secrets/{name}'"
        }
        if arguments.contains("--providers-advanced") { ProvidersView.previewAdvanced = true }
        // `--cleanup-choice gpt-5.6-luna` : modèle de correction choisi ; `--disable-keys openai,xai` : ces clés fictives
        // coupées, après que les relais ont été retenus (alertes de Fournisseurs).
        if let index = arguments.firstIndex(of: "--cleanup-choice"), arguments.indices.contains(index + 1),
           let choice = CleanupChoice(rawValue: arguments[index + 1]) {
            model.settings.cleanupChoice = choice
        }
        if let index = arguments.firstIndex(of: "--disable-keys"), arguments.indices.contains(index + 1) {
            model.settleRelays()
            model.settings.disabledKeys.formUnion(arguments[index + 1].split(separator: ",").map(String.init))
        }
        if arguments.contains("--keys-preview") || arguments.contains("--customer-preview"),
           !arguments.contains("--local-model-url") {
            TextModelDirectory.shared.usePreviewListings(previewModelListings)
        }
        if arguments.contains("--history-filter-preview") {
            model.historyFilter = HistoryFilter(title: "Application Wispad", dictations: Set(model.history.prefix(60).map(\.id)))
            model.selectedSection = .home
        }
        // « --local-model-url http://127.0.0.1:18434/v1 » : modèle local branché sur ce serveur.
        if let index = arguments.firstIndex(of: "--local-model-url"), arguments.indices.contains(index + 1) {
            model.settings.localModelURL = arguments[index + 1]
        }
        if arguments.contains("--profile-topics-preview") {
            model.selectedSection = .profile
            model.settings.profileCards.brain = true
            model.settings.profileTopicsEnabled = true
            model.settings.profilePortraitEnabled = true
            let ids = model.history.map(\.id)
            func slice(_ start: Int, _ count: Int) -> [String] { Array(ids.dropFirst(start).prefix(count)) }
            let topic = { (name: String, category: String, keywords: [String], start: Int, count: Int) in
                TopicAnalysis.Topic(name: name, category: category, keywords: keywords, dictations: slice(start, count))
            }
            ProfileTopicsController.shared.inject(TopicAnalysis(
                topics: [
                    topic("Application Wispad", "Code", ["build", "GitHub", "tests"], 0, 60),
                    topic("Déploiement Vercel", "Code", ["deploy", "branche"], 20, 30),
                    topic("Pull requests", "Code", ["relecture", "merge"], 40, 24),
                    topic("Voyage à Lyon", "Voyages", ["train", "hôtel", "gare"], 60, 40),
                    topic("Réservations", "Voyages", ["hôtel", "weekend"], 80, 18),
                    topic("Recettes", "Cuisine", ["chocolat", "beurre"], 100, 35),
                    topic("Liste de courses", "Cuisine", ["farine", "œufs"], 115, 22),
                    topic("Devis et factures", "Travail", ["client", "devis", "budget"], 140, 50),
                    topic("Relances clients", "Travail", ["septembre", "relance"], 160, 20)
                ],
                analyzedAt: Date().addingTimeInterval(-3_600), dictationCount: ids.count,
                newestDictation: model.history.dropFirst(5).first?.createdAt, service: "DeepSeek deepseek-flash", costUSD: 0.0123,
                portrait: "Tu passes l'essentiel de ton temps sur ton application et ses mises en ligne. Entre deux livraisons, tu gères devis et clients. Et tu prépares déjà ton prochain week-end à Lyon."
            ))
        }
        if arguments.contains("--profile-brain") { model.settings.profileCards.brain = true }
        if arguments.contains("--profile-topics-intro") {
            model.selectedSection = .profile
            model.settings.profileCards.brain = true
            model.settings.profileTopicsEnabled = true
            BrainSection.previewMode = .topics
        }
        if let index = arguments.firstIndex(of: "--profile-hide"), arguments.indices.contains(index + 1) {
            for name in arguments[index + 1].split(separator: ",") {
                if let card = ProfileCard(rawValue: String(name)) { model.settings.profileCards[card] = false }
            }
        }
        if arguments.contains("--blur-recent") { model.settings.blurRecentDictations = true }
        // `--glass-bubble` : style Verre, pour voir ses réglages et leur aperçu ; `--glass-variant clear|regular` et
        // `--glass-appearance light|dark|system` choisissent le verre.
        if arguments.contains("--glass-bubble") { model.settings.bubbleStyle = .glass }
        if let index = arguments.firstIndex(of: "--glass-variant"), arguments.indices.contains(index + 1),
           let variant = GlassVariant(rawValue: arguments[index + 1]) {
            model.settings.bubbleGlass.variant = variant
        }
        if let index = arguments.firstIndex(of: "--glass-appearance"), arguments.indices.contains(index + 1),
           let appearance = GlassAppearance(rawValue: arguments[index + 1]) {
            model.settings.bubbleGlass.appearance = appearance
        }
        // `--bubble-size 1.4` : taille de la bulle de dictée.
        if let index = arguments.firstIndex(of: "--bubble-size"), arguments.indices.contains(index + 1),
           let size = Double(arguments[index + 1]), AppSettings.bubbleSizeRange.contains(size) {
            model.settings.bubbleSize = size
        }
        if let index = arguments.firstIndex(of: "--settings-tab"), arguments.indices.contains(index + 1),
           let tab = SettingsTab(rawValue: arguments[index + 1]) {
            model.settings.settingsTab = tab
        }
        if arguments.contains("--previous-versions-preview") {
            let disk = DiskImageAsset(url: ReleaseCheck.releasesURL.appendingPathComponent("download/Wispad.dmg"))
            model.previousReleases = ["0.7.4", "0.7.3", "0.7.2"].enumerated().map { offset, text in
                ReleaseInfo(version: SemanticVersion(text)!, tag: "v" + text, notes: "", pageURL: ReleaseCheck.releasesURL,
                            diskImage: disk, publishedAt: Date(timeIntervalSince1970: 1_793_400_000 - Double(offset) * 86_400))
            }
        }
        if let index = arguments.firstIndex(of: "--period"), arguments.indices.contains(index + 1),
           let period = StatsPeriod(rawValue: arguments[index + 1]) {
            model.settings.homePeriod = period
            model.settings.usagePeriod = period
        }
        // `--onboarding-step welcome|permissions|microphone|provider|shortcut|trial|finish`
        // `[--onboarding-state done|failed|progress]` : premier lancement à cette étape, avec un état fictif.
        // Aucune autorisation n'est demandée ni lue, aucun micro ouvert, aucune touche écoutée.
        if let index = arguments.firstIndex(where: { $0 == "--onboarding-step" || $0 == "--onboarding" }),
           arguments.indices.contains(index + 1) {
            let step = OnboardingStep(rawValue: arguments[index + 1]) ?? .welcome
            var state = OnboardingController.PreviewState.done
            if let stateIndex = arguments.firstIndex(of: "--onboarding-state"), arguments.indices.contains(stateIndex + 1) {
                state = OnboardingController.PreviewState(rawValue: arguments[stateIndex + 1]) ?? .done
            }
            model.settings.onboardingCompleted = false
            model.onboarding = OnboardingController.preview(model: model, step: step, state: state)
        } else {
            model.settings.onboardingCompleted = true
            model.onboarding = nil
        }
        // `--relay` : DeepSeek mis de côté, pour voir l'état des services et la ligne de relais.
        if arguments.contains("--relay") {
            model.health.record(ServiceHealth.deepSeek, succeeded: false)
            model.health.record(ServiceHealth.deepSeek, succeeded: false)
        }
        if arguments.contains("--dictionary-phrases") {
            for value in ["Visual Studio Code", "Observatoire des aurores boréales", "Merci pour ton retour. Nous préparerons ensemble la prochaine étape, en prenant le temps de vérifier chaque détail.", String(repeating: "Une expression longue reste entièrement lisible. ", count: 8)] {
                try? model.store.addTerm(value, origin: .user)
            }
            model.reloadDictionary()
        }
        if arguments.contains("--banner") {
            model.statusBanner = "Ajouté au dictionnaire : Seedance."
        }
        if arguments.contains("--balance-preview") {
            model.previewBalances(
                deepSeek: MoneyFormat.usd(4.12),
                account: XAIAccountStatus(teamID: "team-preview", keyName: "wispad", blocked: false),
                billing: XAIBilling(
                    remainingUSD: 8.43, cycleSpentUSD: 0.0018,
                    recentByKey: [.init(name: "wispad", usd: 4.69), .init(name: "wispad-test", usd: 1.98)],
                    recentByService: [.init(name: "Speech-to-Text (WebSocket)", usd: 3.42), .init(name: "Speech-to-Text", usd: 1.60),
                                      .init(name: "grok-4.7", usd: 1.34), .init(name: "grok-4.20-0309-non-reasoning", usd: 0.28)],
                    lastTopUp: .init(date: Date().addingTimeInterval(-6 * 86_400), usd: 5, automatic: true)
                )
            )
            model.settings.statsTab = .usage
            model.selectedSection = .profile
        }
        if let index = arguments.firstIndex(of: "--shortcut-preview"), arguments.indices.contains(index + 1) {
            previewShortcuts(model, state: arguments[index + 1])
        }
        let renderedRows = HistoryProbeRenderCount()
        let rowDidRender: HistoryRowRenderCallback?
        if performanceProbe {
            rowDidRender = { @MainActor @Sendable id in renderedRows.record(id) }
        } else {
            rowDidRender = nil
        }
        let profileProbe = arguments.contains("--profile-probe")
        // La sonde mesure une vraie ouverture : la fenêtre part de l'Accueil.
        if profileProbe { model.selectedSection = .home }
        let window = MainWindow.make(model: model, offscreen: offscreen, historyRowDidRender: rowDidRender,
                                    interactionPreviewHover: arguments.contains("--hover-preview"),
                                    reduceMotion: arguments.contains("--reduce-motion") ? true : nil,
                                    systemGlass: !arguments.contains("--no-glass"))
        if let index = arguments.firstIndex(of: "--size"), arguments.indices.contains(index + 1) {
            let parts = arguments[index + 1].split(separator: "x").compactMap { Double($0) }
            if parts.count == 2 { window.setContentSize(NSSize(width: parts[0], height: parts[1])) }
        }
        if offscreen {
            // Jamais visible : si macOS ramenait la fenêtre sur un écran, on la retire et on quitte.
            guard !NSScreen.screens.contains(where: { $0.frame.intersects(window.frame) }) else { exit(2) }
            window.orderFrontRegardless()
            guard !NSScreen.screens.contains(where: { $0.frame.intersects(window.frame) }) else {
                window.orderOut(nil)
                exit(2)
            }
        } else {
            app.setActivationPolicy(.regular)
            window.makeKeyAndOrderFront(nil)
            app.activate()
        }
        print("PREVIEW offscreen=\(offscreen) active=\(app.isActive) onScreen=\(NSScreen.screens.contains { $0.frame.intersects(window.frame) })")
        print("WINDOW \(window.windowNumber)")
        fflush(stdout)
        if profileProbe {
            runProfileProbe(model: model, window: window, directory: directory)
        } else if performanceProbe {
            var scrollSteps = 240
            if let index = arguments.firstIndex(of: "--scroll-steps"),
               arguments.indices.contains(index + 1), let steps = Int(arguments[index + 1]) {
                scrollSteps = min(max(steps, 0), 5_000)
            }
            runPerformanceProbe(model: model, window: window, directory: directory, renderedRows: renderedRows,
                                scrollSteps: scrollSteps, allSections: arguments.contains("--sections-probe"))
        } else if let index = arguments.firstIndex(of: "--snapshot"), arguments.indices.contains(index + 1) {
            let path = arguments[index + 1]
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                snapshot(window, to: URL(fileURLWithPath: path))
                if arguments.contains("--privacy-text-preview") {
                    do {
                        try privacyTextSnapshots(to: URL(fileURLWithPath: path))
                    } catch {
                        print("PRIVACY_TEXT_RENDER failed")
                        try? FileManager.default.removeItem(at: directory)
                        exit(2)
                    }
                }
                if arguments.contains("--report-preview"), let record = model.history.first {
                    reportSnapshot(record: record, model: model, to: URL(fileURLWithPath: path))
                }
                if let index = arguments.firstIndex(of: "--model-picker"), arguments.indices.contains(index + 1),
                   let kind = ModelPickerKind(rawValue: arguments[index + 1]) {
                    var keyEntry: KeyEntryHost?
                    if let form = arguments.firstIndex(of: "--picker-key-form"), arguments.indices.contains(form + 1) {
                        keyEntry = .picker(arguments[form + 1])
                    }
                    modelPickerSnapshot(model: model, kind: kind, expanded: arguments.contains("--expand-models"),
                                        keyEntry: keyEntry, to: URL(fileURLWithPath: path))
                }
                if arguments.contains("--profile-cards-preview") {
                    profileCardsSnapshot(model: model, to: URL(fileURLWithPath: path))
                }
                // `--update-preview` : fenêtre de mise à jour avec deux versions à rattraper ; `--installed-preview` :
                // nouveautés de la version installée ; `--completed-preview` : fenêtre rouverte après la relance, qui
                // finit l'avancement. Notes d'exemple, rien n'est demandé à GitHub.
                // `--footer-preview` : pied de la barre latérale, à jour, nouvelle version, build de développement.
                if arguments.contains("--footer-preview") {
                    footerSnapshot(model: model, to: URL(fileURLWithPath: path))
                }
                if arguments.contains("--update-preview") || arguments.contains("--installed-preview")
                    || arguments.contains("--completed-preview") {
                    updateSnapshot(model: model, installed: !arguments.contains("--update-preview"),
                                   completed: arguments.contains("--completed-preview"), to: URL(fileURLWithPath: path))
                }
                // « --config-import-preview » : fenêtre d'import d'une configuration fictive (réglages et termes).
                if arguments.contains("--config-import-preview") {
                    configurationImportSnapshot(model: model, to: URL(fileURLWithPath: path))
                }
                model.historyPlayer.close()
                try? FileManager.default.removeItem(at: directory)
                exit(0)
            }
        }
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { _ in
            MainActor.assumeIsolated { model.historyPlayer.close() }
            try? FileManager.default.removeItem(at: directory)
            exit(0)
        }
        app.run()
    }

    /// Raccourcis fictifs de Réglages › Raccourci : choisis par l'utilisateur (↺ visible), la plus longue
    /// combinaison possible, raccourci désactivé, ou les deux enregistrements en cours avec une combinaison refusée.
    /// Rien n'est écouté : seul l'affichage change.
    private static func previewShortcuts(_ model: AppModel, state: String) {
        let control = ModifierMask.control, option = ModifierMask.option
        switch state {
        case "custom":
            model.settings.keyCode = 49
            model.settings.modifierFlags = option
            model.settings.pasteLastShortcut = PasteShortcut(keyCode: 35, modifiers: control | ModifierMask.shift)
        case "long":
            model.settings.pasteLastShortcut = PasteShortcut(
                keyCode: PasteShortcut.vKeyCode, modifiers: control | option | ModifierMask.shift | ModifierMask.command)
        case "disabled":
            model.settings.pasteLastShortcut.enabled = false
        case "recording":
            model.isRecordingShortcut = true
            model.isRecordingPasteShortcut = true
            let copy = PasteShortcut(keyCode: 8, modifiers: ModifierMask.command)
            model.pasteShortcutProblem = PasteShortcutText.message(for: .reserved(.copy), shortcut: KeyLabels.describe(copy))
        default:
            break
        }
    }

    /// ImageRenderer prend en charge ce composant purement SwiftUI, contrairement au cache NSHostingView.
    private static func privacyTextSnapshots(to url: URL) throws {
        let dark = NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        for hidden in [false, true] {
            let content = RecentDictationText(text: "Une dictée fictive pour vérifier les contours doux du flou et le retour au texte.", blurred: hidden)
                .frame(width: 360, alignment: .leading)
                .padding(20)
                .background(Theme.card)
                .environment(\.colorScheme, dark ? .dark : .light)
                .environment(\.interactionPreviewReduceMotion, true)
            let renderer = ImageRenderer(content: content)
            renderer.scale = 2
            guard let image = renderer.cgImage,
                  let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
                throw CocoaError(.fileWriteUnknown)
            }
            let output = url.deletingPathExtension().appendingPathExtension(hidden ? "blur.png" : "visible.png")
            try data.write(to: output)
            print("PRIVACY_TEXT_RENDER hidden=\(hidden) path=\(output.path)")
        }
    }

    /// Mesure la préparation du contenu sur le fil principal, hors création des données.
    /// Le délai entre visites laisse les animations précédentes finir, mais n'entre pas dans les temps.
    /// Le résultat inclut la prochaine mise à jour SwiftUI et le layout/display forcé ; il ne mesure pas
    /// le moment où le compositeur présente la dernière image d'une animation.
    private static func runPerformanceProbe(model: AppModel, window: NSWindow, directory: URL,
                                            renderedRows: HistoryProbeRenderCount, scrollSteps: Int,
                                            allSections: Bool = false) {
        // `--sections-probe` : chaque écran deux fois (première ouverture, puis retour), sans défilement.
        let sections: [AppSection] = allSections ? AppSection.allCases + AppSection.allCases : [.home, .profile, .home]
        func measure(_ index: Int) {
            guard let view = window.contentView else {
                try? FileManager.default.removeItem(at: directory)
                exit(0)
            }
            guard index < sections.count else {
                if allSections {
                    reloadProbe(model: model) {
                        try? FileManager.default.removeItem(at: directory)
                        exit(0)
                    }
                    return
                }
                runScrollProbe(model: model, view: view, renderedRows: renderedRows, steps: allSections ? 0 : scrollSteps) {
                    try? FileManager.default.removeItem(at: directory)
                    exit(0)
                }
                return
            }
            let section = sections[index]
            renderedRows.reset()
            let start = ContinuousClock.now
            model.selectedSection = section
            DispatchQueue.main.async {
                view.layoutSubtreeIfNeeded()
                view.displayIfNeeded()
                let duration = start.duration(to: .now).components
                let milliseconds = Double(duration.seconds) * 1_000 + Double(duration.attoseconds) / 1e15
                print("PERFORMANCE records=\(model.history.count) visit=\(index + 1) section=\(section.rawValue) selection_layout_display_ms=\(String(format: "%.2f", milliseconds)) native_views=\(nativeViewCount(view)) row_count=\(renderedRows.count)")
                fflush(stdout)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { measure(index + 1) }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { measure(0) }
    }

    /// Fin de dictée simulée, fenêtre ouverte sur Réglages : une dictée et un appel ajoutés, historique et consommation
    /// relus. Mesure le temps processeur du fil principal pendant la demi-seconde qui suit (mises à jour SwiftUI des
    /// écrans gardés comprises) : deux fois Wispad au premier plan, deux fois après son passage en arrière-plan
    /// (on dicte dans une autre app : seul l'écran affiché reste construit).
    private static func reloadProbe(model: AppModel, completion: @escaping @MainActor @Sendable () -> Void) {
        func cpu() -> Double { Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)) / 1e6 }
        func round(_ index: Int) {
            guard index < 4 else { completion(); return }
            if index == 2 { NotificationCenter.default.post(name: NSApplication.didResignActiveNotification, object: NSApp) }
            let start = cpu()
            try? model.store.insert(DictationRecord(finalText: "Dictée fictive de la sonde.", rawText: "Dictée fictive de la sonde.",
                                                    durationSeconds: 2, wordCount: 5, provider: ProviderID.xai.rawValue, model: "fixture",
                                                    targetApp: "Slack", insertionStatus: InsertionStatus.inserted.rawValue))
            try? model.store.insertUsage(UsageEvent(api: .xaiStreaming, model: "fixture", costUSD: 0.0001, succeeded: true))
            model.reload()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                print("PERFORMANCE reload=\(index + 1) app=\(index < 2 ? "active" : "background") section=\(model.selectedSection.rawValue) main_cpu_ms=\(String(format: "%.1f", cpu() - start))")
                fflush(stdout)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { round(index + 1) }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { round(0) }
    }

    /// Trois ouvertures du Profil, séparées par l'Accueil. Chaque ouverture mesure, sur le fil principal, le temps entre
    /// le choix de la section et l'image où le contenu du Profil est affiché (mise à jour SwiftUI, layout et affichage
    /// forcés à chaque tour), et note si l'écran d'attente est apparu avant.
    private static func runProfileProbe(model: AppModel, window: NSWindow, directory: URL) {
        let visits: [AppSection] = [.profile, .home, .profile, .home, .profile]
        let state = ProfileProbeState()
        // Calcul seul, sur ce fil, avec les cartes du moment : ce qu'une ouverture attendrait sans le calcul gardé.
        let request = ProfileRequest(model: model)
        let records = model.records(in: request.period)
        let computeStart = ContinuousClock.now
        _ = ProfileSnapshot.compute(request, records: records)
        let compute = computeStart.duration(to: .now).components
        print("PERFORMANCE profile records=\(model.history.count) brain=\(request.brain) compute_ms=\(String(format: "%.1f", Double(compute.seconds) * 1_000 + Double(compute.attoseconds) / 1e15))")
        ProfileRenderingObserver.didShow = { content in
            if content { state.content = true } else { state.waiting = true }
        }
        func finish() {
            try? FileManager.default.removeItem(at: directory)
            exit(0)
        }
        func visit(_ index: Int) {
            guard let view = window.contentView, index < visits.count else { return finish() }
            let section = visits[index]
            state.content = false
            state.waiting = false
            let start = ContinuousClock.now
            model.selectedSection = section
            func poll() {
                view.layoutSubtreeIfNeeded()
                view.displayIfNeeded()
                let elapsed = start.duration(to: .now)
                guard section != .profile || state.content || elapsed > .seconds(120) else {
                    DispatchQueue.main.async { poll() }
                    return
                }
                if section == .profile {
                    let parts = elapsed.components
                    let milliseconds = Double(parts.seconds) * 1_000 + Double(parts.attoseconds) / 1e15
                    print("PERFORMANCE profile records=\(model.history.count) visit=\(index / 2 + 1) content_ms=\(String(format: "%.1f", milliseconds)) waiting_screen=\(state.waiting ? "yes" : "no")")
                    fflush(stdout)
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { visit(index + 1) }
            }
            DispatchQueue.main.async { poll() }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { visit(0) }
    }

    /// Défilement simulé de l'historique, sans souris ni écran : la vue de défilement avance de 60 points par étape,
    /// une étape par tour de boucle, vers le bas puis vers le haut (lignes déjà vues). Chaque étape mesure la mise à jour
    /// SwiftUI, le layout et l'affichage forcés ; une étape de plus de 16,7 ms aurait manqué une image à 60 Hz.
    /// `row_evaluations` compte les passages dans le corps des lignes, `row_count` les lignes distinctes.
    private static func runScrollProbe(model: AppModel, view: NSView, renderedRows: HistoryProbeRenderCount,
                                       steps: Int, completion: @escaping @MainActor @Sendable () -> Void) {
        guard steps > 0, let scrollView = largestScrollView(in: view), let document = scrollView.documentView else {
            print("PERFORMANCE scroll=unavailable")
            fflush(stdout)
            completion()
            return
        }
        let clip = scrollView.contentView
        let stepHeight: CGFloat = 60
        // La hauteur estimée du document change pendant que les lignes paresseuses se construisent.
        func maxOffset() -> CGFloat { max(document.frame.height - clip.bounds.height, 0) }
        // Le haut du document est à y = 0 dans une vue retournée (cas de SwiftUI), à y = max sinon.
        func origin(forOffset offset: CGFloat) -> CGFloat { document.isFlipped ? offset : maxOffset() - offset }
        let directions: [(name: String, sign: CGFloat)] = [("down", 1), ("up", -1)]
        let state = ScrollProbeState()

        func run(direction: Int, step: Int) {
            guard direction < directions.count else {
                completion()
                return
            }
            if step == 0 {
                renderedRows.reset()
                state.durations.removeAll(keepingCapacity: true)
            }
            guard step < steps else {
                let durations = state.durations
                let sorted = durations.sorted()
                let total = durations.reduce(0, +)
                let p95 = sorted.isEmpty ? 0 : sorted[min(sorted.count - 1, Int(Double(sorted.count) * 0.95))]
                let mean = durations.isEmpty ? 0 : total / Double(durations.count)
                let fields: [String] = [
                    "records=\(model.history.count)",
                    "scroll=\(directions[direction].name)",
                    "steps=\(durations.count)",
                    "offset=\(Int(state.offset))",
                    "total_ms=\(String(format: "%.2f", total))",
                    "mean_ms=\(String(format: "%.2f", mean))",
                    "p95_ms=\(String(format: "%.2f", p95))",
                    "max_ms=\(String(format: "%.2f", sorted.last ?? 0))",
                    "over_16ms=\(durations.filter { $0 > 1_000 / 60 }.count)",
                    "row_evaluations=\(renderedRows.evaluations)",
                    "row_count=\(renderedRows.count)",
                ]
                print("PERFORMANCE " + fields.joined(separator: " "))
                fflush(stdout)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { run(direction: direction + 1, step: 0) }
                return
            }
            state.offset = min(max(state.offset + directions[direction].sign * stepHeight, 0), maxOffset())
            let start = ContinuousClock.now
            clip.scroll(to: NSPoint(x: clip.bounds.origin.x, y: origin(forOffset: state.offset)))
            scrollView.reflectScrolledClipView(clip)
            DispatchQueue.main.async {
                view.layoutSubtreeIfNeeded()
                view.displayIfNeeded()
                let duration = start.duration(to: .now).components
                state.durations.append(Double(duration.seconds) * 1_000 + Double(duration.attoseconds) / 1e15)
                run(direction: direction, step: step + 1)
            }
        }
        run(direction: 0, step: 0)
    }

    private static func largestScrollView(in view: NSView) -> NSScrollView? {
        var best: NSScrollView?
        func visit(_ view: NSView) {
            if let scroll = view as? NSScrollView,
               (scroll.documentView?.frame.height ?? 0) > (best?.documentView?.frame.height ?? 0) {
                best = scroll
            }
            view.subviews.forEach(visit)
        }
        visit(view)
        return best
    }

    private static func nativeViewCount(_ view: NSView) -> Int {
        1 + view.subviews.reduce(0) { $0 + nativeViewCount($1) }
    }

    /// Rendu de la fenêtre dans un PNG, sans passer par l'écran.
    /// Détail d'une dictée avec la saisie « Ce que tu as vraiment dit » ouverte, hors écran.
    private static func reportSnapshot(record: DictationRecord, model: AppModel, to url: URL) {
        let window = NSWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: 560, height: 480),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = NSHostingView(rootView: DictationDetailView(record: record, reporting: true).environment(model))
        window.orderFrontRegardless()
        guard !NSScreen.screens.contains(where: { $0.frame.intersects(window.frame) }) else {
            window.orderOut(nil)
            return
        }
        window.contentView?.layoutSubtreeIfNeeded()
        snapshot(window, to: url.deletingPathExtension().appendingPathExtension("report.png"))
        window.orderOut(nil)
    }

    /// Sélecteur de modèle ouvert, hors écran, à sa taille de feuille.
    private static func modelPickerSnapshot(model: AppModel, kind: ModelPickerKind, expanded: Bool, keyEntry: KeyEntryHost?,
                                            to url: URL) {
        let state = ProvidersSnapshot(model: model)
        let sheet = ModelPickerSheet(kind: kind, snapshot: state, keyEntry: .constant(keyEntry),
                                     previewExpanded: expanded ? Set(CleanupChoice.accounts) : [],
                                     previewHeight: kind.isCorrection ? (expanded ? 1_640 : 1_120) : nil)
        let window = NSWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: 640, height: 600),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = NSHostingView(rootView: sheet.environment(model).tint(Theme.accent))
        window.orderFrontRegardless()
        guard !NSScreen.screens.contains(where: { $0.frame.intersects(window.frame) }) else {
            window.orderOut(nil)
            return
        }
        window.setContentSize(window.contentView?.fittingSize ?? window.frame.size)
        window.contentView?.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        snapshot(window, to: url.deletingPathExtension().appendingPathExtension("picker.png"))
        window.orderOut(nil)
    }

    /// Listes de modèles fictives des aperçus, de la forme de celles des fournisseurs.
    private static let previewModelListings: [String: [String]] = [
        CleanupModel.deepSeekAccount: ["deepseek-flash", "deepseek-chat", "deepseek-reasoner"],
        ProviderID.openAI.rawValue: ["gpt-5.4-mini", "gpt-5.6-luna", "gpt-5.4", "gpt-5.4-nano", "gpt-4.1-mini", "gpt-4.1-nano",
                                     "gpt-4o-mini", "o3-mini", "gpt-5.4-pro", "gpt-4o-mini-transcribe", "text-embedding-3-small"],
        ProviderID.xai.rawValue: ["grok-4.20-0309-non-reasoning", "grok-4.7", "grok-4.7-fast-non-reasoning", "grok-4.6", "grok-3-mini"]
    ]

    /// Panneau « Personnaliser » du Profil, hors écran, rendu à sa taille.
    private static func profileCardsSnapshot(model: AppModel, to url: URL) {
        let window = NSWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: 340, height: 480),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = NSHostingView(rootView: ProfileCardsPanel().environment(model).tint(Theme.accent)
            .background(Color(nsColor: .windowBackgroundColor)))
        window.orderFrontRegardless()
        guard !NSScreen.screens.contains(where: { $0.frame.intersects(window.frame) }) else {
            window.orderOut(nil)
            return
        }
        window.setContentSize(window.contentView?.fittingSize ?? window.frame.size)
        window.contentView?.layoutSubtreeIfNeeded()
        snapshot(window, to: url.deletingPathExtension().appendingPathExtension("cards.png"))
        window.orderOut(nil)
    }

    /// Pied de la barre latérale dans trois états, rendu sans fenêtre, à la largeur de la barre.
    private static func footerSnapshot(model: AppModel, to url: URL) {
        func status(release: Bool, latest: String?) -> BuildStatus {
            var info: [String: Any] = ["CFBundleShortVersionString": "0.3.3"]
            if release { info[BuildKind.infoKey] = true } else { info[BuildStatus.commitInfoKey] = "4b3ca6d0" }
            let status = BuildStatus(info: info)
            if let latest, let version = SemanticVersion(latest) {
                status.apply(.release(ReleaseInfo(version: version, tag: "v" + latest, notes: "", pageURL: ReleaseCheck.releasesURL,
                                                  diskImage: nil)))
            }
            return status
        }
        model.settings.githubStarClicked = true
        let statuses = [status(release: true, latest: "0.3.3"), status(release: true, latest: "0.3.4"), status(release: false, latest: nil)]
        for scheme in [ColorScheme.dark, .light] {
            let board = VStack(alignment: .leading, spacing: 22) {
                ForEach(statuses.indices, id: \.self) { index in
                    ProjectFooter(status: statuses[index])
                }
            }
            .frame(width: Theme.sidebarWidth - 24)
            .padding(16)
            .background(scheme == .dark ? Color(white: 0.16) : Color(white: 0.95))
            .environment(model)
            .environment(\.colorScheme, scheme)
            .tint(Theme.accent)
            let renderer = ImageRenderer(content: board)
            renderer.scale = 2
            guard let image = renderer.nsImage, let tiff = image.tiffRepresentation,
                  let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else { continue }
            let file = url.deletingPathExtension().appendingPathExtension("footer-\(scheme == .dark ? "dark" : "light").png")
            try? png.write(to: file)
            print("SNAPSHOT \(file.path)")
        }
    }

    /// Fenêtre d'import hors écran, pour une configuration fictive : quelques réglages changés et des termes nouveaux.
    private static func configurationImportSnapshot(model: AppModel, to url: URL) {
        var settings = model.settings.exportedObject
        settings["bubbleStyle"] = "glass"
        settings["soundsVolume"] = 0.5
        settings["bubbleSize"] = 1.2
        settings["homePeriod"] = "days30"
        let file = ConfigurationFile(
            exportedAt: Date().addingTimeInterval(-3 * 3_600),
            origin: .init(version: "0.6.0", build: "33", platform: "macOS", system: "26.1"),
            notes: [], settings: settings,
            dictionary: model.dictionary.map(ConfigurationFile.Term.init)
                + ["Seedance", "OpenRouter", "Vercel", "Supabase", "RevenueCat"].map { ConfigurationFile.Term(term: $0, origin: .user) }
        )
        let window = NSWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: 520, height: 420),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = NSHostingView(rootView: ConfigurationImportSheet(pending: model.prepareImport(file))
            .environment(model).tint(Theme.accent)
            .background(Color(nsColor: .windowBackgroundColor)))
        window.orderFrontRegardless()
        guard !NSScreen.screens.contains(where: { $0.frame.intersects(window.frame) }) else {
            window.orderOut(nil)
            return
        }
        window.setContentSize(window.contentView?.fittingSize ?? window.frame.size)
        window.contentView?.layoutSubtreeIfNeeded()
        snapshot(window, to: url.deletingPathExtension().appendingPathExtension("import.png"))
        window.orderOut(nil)
    }

    /// Fenêtre de mise à jour hors écran, avec des notes d'exemple de la forme des vraies.
    private static func updateSnapshot(model: AppModel, installed: Bool, completed: Bool = false, to url: URL) {
        let current = BuildStatus.shared.version.flatMap(SemanticVersion.init) ?? SemanticVersion(major: 0, minor: 3, patch: 0)
        if completed {
            model.updateCompletedFrom = SemanticVersion(major: current.major, minor: current.minor,
                                                        patch: max(0, current.patch - 1)).description
        }
        func release(_ patch: Int, _ notes: String, daysAgo: Double) -> ReleaseInfo {
            let version = SemanticVersion(major: current.major, minor: current.minor, patch: current.patch + patch)
            return ReleaseInfo(version: version, tag: "v" + version.description, notes: notes, pageURL: ReleaseCheck.releasesURL,
                               diskImage: DiskImageAsset(url: ReleaseCheck.releasesURL, size: 8_600_000),
                               publishedAt: Date().addingTimeInterval(-daysAgo * 86_400))
        }
        let latest = release(installed ? 0 : 2, """
        La bulle de dictée se règle à ta taille.

        > Ancien conseil pour une mise à jour bloquée, réservé à GitHub.

        **Nouveau**
        - Réglages › Bulle › Taille de la bulle : de 80 % à 160 %. Le spectre et les boutons des mains libres grandissent avec elle.
        - Une nouvelle installation commence toujours avec la bulle en Noir profond.

        **Corrigé**
        - Ombre de la bulle : elle tient entière, sans rectangle sombre.

        SHA-256 de Wispad.dmg : 0000
        """, daysAgo: 0)
        let older = release(1, """
        Si tu sors du champ pendant que tu dictes, Wispad le voit et te garde le texte prêt.

        **Corrigé**
        - Curseur sorti du champ pendant la dictée : Wispad ne colle plus dans le vide et affiche la carte « Texte prêt à copier ».
        """, daysAgo: 1)
        let window = NSWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: 600, height: 600),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = NSHostingView(rootView: UpdateSheet(release: latest, releases: installed ? [latest] : [latest, older])
            .environment(model).tint(Theme.accent)
            .background(Color(nsColor: .windowBackgroundColor)))
        window.orderFrontRegardless()
        guard !NSScreen.screens.contains(where: { $0.frame.intersects(window.frame) }) else {
            window.orderOut(nil)
            return
        }
        window.contentView?.layoutSubtreeIfNeeded()
        if completed {
            // Ouverture : « Redémarrage » encore en cours ; puis, l'animation finie, les quatre étapes cochées.
            snapshot(window, to: url.deletingPathExtension().appendingPathExtension("update-completed-start.png"))
            RunLoop.main.run(until: Date().addingTimeInterval(1.2))
            window.contentView?.layoutSubtreeIfNeeded()
            snapshot(window, to: url.deletingPathExtension().appendingPathExtension("update-completed.png"))
            window.orderOut(nil)
            return
        }
        snapshot(window, to: url.deletingPathExtension().appendingPathExtension("update.png"))
        if !installed {
            // Installation en cours : vérification, installation, puis relance, chacune son image.
            for (phase, name) in [(UpdateInstaller.Phase.verifying, "update-progress"), (.installing, "update-installing"),
                                  (.relaunching, "update-relaunching")] {
                model.updater.previewPhase(phase)
                window.contentView?.layoutSubtreeIfNeeded()
                RunLoop.main.run(until: Date().addingTimeInterval(0.4))
                snapshot(window, to: url.deletingPathExtension().appendingPathExtension(name + ".png"))
            }
            model.updater.previewPhase(.idle)
        }
        window.orderOut(nil)
    }

    private static func snapshot(_ window: NSWindow, to url: URL) {
        guard let view = window.contentView,
              let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
        print("SNAPSHOT \(url.path)")
    }

    /// Clés fictives de l'aperçu, de la forme des vraies, fabriquées ici : aucune ne fonctionne.
    private static let previewKeys: [String: String] = [
        ProviderID.xai.rawValue: "xai-" + String(repeating: "p", count: 76) + "3f9a",
        ProviderID.openAI.rawValue: "sk-proj-" + String(repeating: "q", count: 56) + "k2Lm",
        CleanupModel.deepSeekAccount: "sk-" + String(repeating: "0", count: 28) + "c0de",
        APIKeys.typesafe: String(repeating: "t", count: 36) + "9d1c",
    ]

    private static let apps: [(name: String, bundle: String)] = [
        ("Slack", "com.tinyspeck.slackmacgap"),
        ("Cursor", "com.todesktop.230313mzl4w4u92"),
        ("Mail", "com.apple.mail"),
        ("Safari", "com.apple.Safari"),
        ("Notes", "com.apple.Notes"),
        ("Claude", "com.anthropic.claudefordesktop"),
    ]

    private static let texts = [
        "Salut, je regarde ça ce soir et je te fais un retour demain matin.",
        "Ajoute un test pour le cas où la clé API est vide, puis relance la suite complète.",
        "Merci pour l'envoi. Je confirme le rendez-vous de jeudi à 14 h au bureau.",
        "Peux-tu vérifier pourquoi le build échoue sur la branche principale depuis hier ?",
        "Idée : afficher le temps économisé directement dans la barre des menus.",
        "Rappelle-moi d'appeler le fournisseur pour la facture de septembre.",
        "Refactorise ce composant pour séparer l'affichage de la logique de chargement.",
        "On part sur la version deux, plus simple, et on garde l'ancienne derrière un réglage.",
    ]

    private static let statuses: [InsertionStatus] = [.inserted, .inserted, .inserted, .pasteSent, .inserted, .pending, .inserted, .transcriptionFailed]

    private static func seedFallbacks(_ store: HistoryStore) throws {
        // Échecs fictifs du service principal, avec leur cause, juste avant chaque bascule après échec.
        let causes: [APIFailureCause] = [.timeout, .serverError, .offline, .timeout, .rateLimited, .keyRejected, .timeout, .serverError, .timeout, .timeout]
        let now = Date()
        for index in 0..<10 {
            let stage: FallbackStage = index < 3 ? .transcription : (index < 8 ? .correction : .dictionary)
            let from: UsageAPI = stage == .transcription ? .xaiFile : (stage == .dictionary ? .typesafeJudge : .deepSeekCleanup)
            let to: UsageAPI = stage == .transcription ? .openAIFile : .openAICleanup
            let reason: FallbackReason = stage == .correction && index >= 6 ? .servicePaused : .requestFailed
            let at = now.addingTimeInterval(Double(-index * 300))
            if reason == .requestFailed {
                try store.insertUsage(UsageEvent(createdAt: at.addingTimeInterval(-2.5), api: from, model: "fixture", costUSD: nil,
                                                 latencyMs: 2_500, succeeded: false, failureCause: causes[index]))
            }
            try store.insertUsage(UsageEvent(
                createdAt: at,
                api: to,
                model: stage == .transcription ? "gpt-transcribe" : CleanupModel.openAIFallback,
                audioSeconds: stage == .transcription ? 12 : 0,
                costUSD: 0.0004,
                latencyMs: 450,
                succeeded: index != 7,
                fallback: APIFallback(fromAPI: from, stage: stage, reason: reason)
            ))
        }
        // Un délai sans aucun appel réussi autour (réseau peut-être coupé) : « incertain ».
        try store.insertUsage(UsageEvent(createdAt: now.addingTimeInterval(-7_200), api: .deepSeekCleanup, model: "fixture",
                                         costUSD: nil, latencyMs: 2_500, succeeded: false, failureCause: .timeout))
    }

    /// « --profile-preview » : quatre mois de dictées fictives sur quatre sujets, avec tics et mots mal entendus dans
    /// la transcription brute, pour le Profil et son cerveau. Avec `count`, autant de dictées de trois phrases, de la
    /// longueur moyenne des vraies (environ 250 caractères).
    private static func seedProfile(_ store: HistoryStore, count: Int? = nil) throws {
        let themes: [[(raw: String, final: String)]] = [
            [("euh je pousse le build sur github et le déploiement part sur vercel", "Je pousse le build sur GitHub et le déploiement part sur Vercel."),
             ("du coup les tests passent sur la branche principale avant le déploiement", "Les tests passent sur la branche principale avant le déploiement."),
             ("demande à cloud de relire la pull request et les tests", "Demande à Claude de relire la pull request et les tests."),
             ("le build casse sur github depuis la dernière pull request", "Le build casse sur GitHub depuis la dernière pull request.")],
            [("genre on réserve le train pour lyon et l'hôtel près de la gare", "On réserve le train pour Lyon et l'hôtel près de la gare."),
             ("le train pour lyon part vendredi et l'hôtel confirme la réservation", "Le train pour Lyon part vendredi et l'hôtel confirme la réservation."),
             ("en fait la réservation de l'hôtel est décalée au weekend", "La réservation de l'hôtel est décalée au weekend.")],
            [("tu vois la recette du gâteau au chocolat demande du beurre et des œufs", "La recette du gâteau au chocolat demande du beurre et des œufs."),
             ("euh ajoute chocolat beurre et farine à la liste des courses", "Ajoute chocolat, beurre et farine à la liste des courses."),
             ("la liste des courses pour la recette du dîner de samedi", "La liste des courses pour la recette du dîner de samedi.")],
            [("du coup la facture du client part demain avec le devis signé", "La facture du client part demain avec le devis signé."),
             ("relance le client pour le devis et la facture de septembre", "Relance le client pour le devis et la facture de septembre."),
             ("genre le client valide le devis si le budget tient", "Le client valide le devis si le budget tient.")]
        ]
        var generator = SeededGenerator(seed: 7)
        let now = Date()
        for index in 0..<(count ?? 220) {
            let theme = themes[index % themes.count]
            var pick = theme[Int.random(in: 0..<theme.count, using: &generator)]
            if count != nil {
                let more = (0..<2).map { _ in theme[Int.random(in: 0..<theme.count, using: &generator)] }
                pick = (([pick] + more).map(\.raw).joined(separator: " "), ([pick] + more).map(\.final).joined(separator: " "))
            }
            let day = Double(Int.random(in: 0..<120, using: &generator)) * (index % 5 == 0 ? 0.3 : 1)
            let hour = [9, 10, 11, 14, 15, 16, 18, 21][Int.random(in: 0..<8, using: &generator)]
            let date = Calendar.current.date(bySettingHour: hour, minute: Int.random(in: 0..<60, using: &generator), second: 0,
                                             of: now.addingTimeInterval(-day * 86_400)) ?? now
            let words = WordCount.count(pick.final)
            let app = apps[Int.random(in: 0..<apps.count, using: &generator)]
            try store.insert(DictationRecord(createdAt: min(date, now), finalText: pick.final, rawText: pick.raw,
                                             durationSeconds: Double(words) / 2.6, wordCount: words, provider: "xAI",
                                             model: "grok-voice-transcribe-2.0", targetApp: app.name, targetBundle: app.bundle,
                                             insertionStatus: InsertionStatus.inserted.rawValue))
        }
    }

    private static func seedDetails(_ store: HistoryStore) throws {
        guard let record = try store.dictations().first else { return }
        let calls = [
            UsageEvent(api: .xaiStreaming, model: record.model, costUSD: 0, latencyMs: 130, succeeded: false),
            UsageEvent(api: .xaiFile, model: record.model, costUSD: 0.001, latencyMs: 420),
            UsageEvent(api: .deepSeekCleanup, model: CleanupModel.deepSeek, costUSD: 0, latencyMs: 900, succeeded: false),
            UsageEvent(api: .openAICleanup, model: CleanupModel.openAIFallback, costUSD: 0.001, latencyMs: 800,
                       fallback: APIFallback(fromAPI: .deepSeekCleanup, stage: .correction, reason: .requestFailed))
        ]
        try store.saveTrace(DictationTrace(
            dictationID: record.id, createdAt: record.createdAt, origin: .toggle,
            timings: DictationTimings(microphoneMs: 130, firstAudioMs: 214, streamReadyMs: 320,
                                     transcriptionMs: 560, correctionMs: 1_800, insertionMs: 90, afterReleaseMs: 2_460),
            calls: calls.map(DictationAPICall.init), outcome: .inserted
        ))
        try store.saveTrace(DictationTrace(
            dictationID: record.id, createdAt: record.createdAt.addingTimeInterval(60), origin: .retry,
            timings: DictationTimings(transcriptionMs: 450, correctionMs: 810),
            calls: [DictationAPICall(UsageEvent(api: .xaiFile, model: record.model, costUSD: 0.001, latencyMs: 450))],
            outcome: .pending
        ))
        try store.saveTrace(DictationTrace(origin: .hold, outcome: .microphoneDenied))
        try store.updateStatus(id: record.id, status: InsertionStatus.pending.rawValue)
    }

    /// Données déterministes : un mois d'activité, plus dense ces derniers jours.
    private static func seed(_ store: HistoryStore, historyCount: Int? = nil, audioURL: URL? = nil) throws {
        let now = Date()
        var generator = SeededGenerator(seed: 42)
        let offsets: [Double]
        if let historyCount {
            // 20 000 maximum : les dates restent toutes dans la même journée.
            let latest = Calendar.current.startOfDay(for: now).addingTimeInterval(43_200)
            offsets = (0..<historyCount).map { now.timeIntervalSince(latest) + Double($0) }
        } else {
            offsets = (0..<46).map { index in
                let base = index < 14 ? Double(index) * 0.32 : 4.5 + Double(index - 14) * 0.8
                return base * 86_400 + Double.random(in: 600...20_000, using: &generator)
            }
        }
        for (index, offset) in offsets.enumerated() {
            let date = now.addingTimeInterval(-offset)
            let app = apps[Int.random(in: 0..<apps.count, using: &generator)]
            let text = historyCount == nil ? texts[index % texts.count] : Array(repeating: texts[index % texts.count], count: 6).joined(separator: " ")
            let status = statuses[index % statuses.count]
            let words = status == .transcriptionFailed ? 0 : WordCount.count(text) + Int.random(in: 0...40, using: &generator)
            let duration = Double(max(words, 12)) / Double.random(in: 2.4...3.4, using: &generator)
            try store.insert(DictationRecord(
                createdAt: date,
                finalText: status == .transcriptionFailed ? "" : text,
                rawText: text,
                durationSeconds: duration,
                wordCount: words,
                provider: "xAI",
                model: "grok-voice-transcribe-2.0",
                targetApp: app.name,
                targetBundle: app.bundle,
                usageCategory: UsageClassifier.classify(bundleIdentifier: app.bundle, appName: app.name).rawValue,
                insertionStatus: status.rawValue,
                audioPath: index % 3 == 0 ? (audioURL?.path ?? "/tmp/wispad-preview-\(index).wav") : nil
            ))
            try store.insertUsage(.transcription(
                provider: .xai,
                streaming: true,
                model: "grok-voice-transcribe-2.0",
                audioSeconds: duration,
                latencyMs: Int.random(in: 180...420, using: &generator),
                at: date
            ))
            let tokens = TokenUsage(input: Int.random(in: 500...1_200, using: &generator), cachedInput: 320, output: words + 20)
            try store.insertUsage(UsageEvent(
                createdAt: date.addingTimeInterval(1),
                api: .deepSeekCleanup,
                model: CleanupModel.deepSeek,
                tokens: tokens,
                costUSD: Pricing.tokenCost(model: CleanupModel.deepSeek, tokens: tokens, at: date),
                latencyMs: Int.random(in: 300...900, using: &generator)
            ))
        }
        // Toutes les origines : à la main, apprises (Jev, modèle de correction) et d'avant le suivi.
        let jev = DictionaryJudge(kind: .jev, provider: UsageAPI.typesafeJudge.provider, model: JevJudge.model)
        let deepSeek = DictionaryJudge(kind: .correctionModel, provider: "DeepSeek", model: CleanupModel.deepSeek)
        let openAI = DictionaryJudge(kind: .correctionModel, provider: "OpenAI", model: CleanupModel.openAIFallback)
        let terms: [(String, DictionaryOrigin)] = [
            ("SwiftUI", .user), ("RevenueCat", .user), ("Seedance", .learned(jev)), ("Grafana", .learned(deepSeek)),
            ("Kubernetes", .unknown), ("DeepSeek", .user), ("xAI", .unknown), ("Supabase", .learned(openAI)),
            ("Next.js", .unknown), ("PostgreSQL", .learned(jev)), ("Terraform", .user), ("Figma", .unknown)
        ]
        // Ce que la reconnaissance avait écrit, pour deux mots appris : l'un corrigé à la main, l'autre réparé souvent.
        let learnedFrom: [String: (heard: String, source: DictionarySource)] = [
            "Seedance": ("Sidance", .fieldCorrection), "Grafana": ("grafa na", .repeatedFix)
        ]
        for (term, origin) in terms {
            try store.addTerm(term, origin: origin, heard: learnedFrom[term]?.heard, source: learnedFrom[term]?.source)
        }
    }

    /// Dictées fictives de l'écran Dictionnaire : deux noms réparés par la correction dans deux dictées, une entrée
    /// écrite autrement dans les dictées, un nom écrit de deux façons, et quelques termes connus pour la colonne
    /// « Dictées ».
    private static func seedDictionaryInsights(_ store: HistoryStore) throws {
        let now = Date()
        let dictations: [(raw: String, final: String)] = [
            ("on branche sentri sur l'app mobile", "On branche Sentry sur l'app mobile."),
            ("j'ai vu l'erreur dans sentri ce matin", "J'ai vu l'erreur dans Sentry ce matin."),
            ("les mails partent avec ri send", "Les mails partent avec Resend."),
            ("il faut une clé ri send pour la prod", "Il faut une clé Resend pour la prod."),
            ("La build part sur TestFlight ce soir.", "La build part sur TestFlight ce soir."),
            ("Les testeurs ont reçu TestFlight hier.", "Les testeurs ont reçu TestFlight hier."),
            ("On attend la revue TestFlight.", "On attend la revue TestFlight."),
            ("Je relance Testflight demain.", "Je relance Testflight demain."),
            ("Le lien Testflight a expiré.", "Le lien Testflight a expiré."),
            ("Les événements arrivent dans PostHog.", "Les événements arrivent dans PostHog."),
            ("On suit le tunnel dans PostHog chaque lundi.", "On suit le tunnel dans PostHog chaque lundi."),
            ("Le tableau PostHog montre la rétention.", "Le tableau PostHog montre la rétention."),
            ("Le composant SwiftUI est prêt, la table vient de Supabase.", "Le composant SwiftUI est prêt, la table vient de Supabase."),
            ("La maquette Figma est à jour avec SwiftUI.", "La maquette Figma est à jour avec SwiftUI."),
        ]
        for (index, dictation) in dictations.enumerated() {
            try store.insert(DictationRecord(
                createdAt: now.addingTimeInterval(Double(-(index + 1) * 3_600)),
                finalText: dictation.final,
                rawText: dictation.raw,
                durationSeconds: 4,
                wordCount: WordCount.count(dictation.final),
                provider: "xAI",
                model: "grok-voice-transcribe-2.0",
                targetApp: "Notes",
                targetBundle: "com.apple.Notes",
                insertionStatus: InsertionStatus.inserted.rawValue
            ))
        }
        try store.addTerm("posthog", origin: .user)
    }
}

@MainActor
private final class ScrollProbeState {
    var durations: [Double] = []
    var offset: CGFloat = 0
}

@MainActor
private final class ProfileProbeState {
    var content = false
    var waiting = false
}

@MainActor
private final class HistoryProbeRenderCount {
    private var ids: Set<String> = []
    private(set) var evaluations = 0
    var count: Int { ids.count }

    func record(_ id: String) {
        ids.insert(id)
        evaluations += 1
    }

    func reset() {
        ids.removeAll(keepingCapacity: true)
        evaluations = 0
    }
}

private struct SeededGenerator: RandomNumberGenerator {
    var state: UInt64

    init(seed: UInt64) { state = seed }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var value = state
        value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
        value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
        return value ^ (value >> 31)
    }
}

#endif
