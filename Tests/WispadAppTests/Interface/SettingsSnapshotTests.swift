import LocalVoice
import SwiftUI
import Testing
@testable import WispadApp
@testable import WispadCore

@MainActor
@Suite("Images des réglages", .serialized)
struct SettingsSnapshotTests {
    @Test("Chaque volet se dessine, clair et sombre", arguments: [SettingsPane.general, .bubble])
    func panes(pane: SettingsPane) async throws {
        let model = try Demo.model()
        for dark in Snapshot.appearances {
            let image = await Snapshot.settled("reglages-\(pane.rawValue)-\(dark ? "sombre" : "clair")", size: CGSize(width: 664, height: 980), dark: dark,
                                               after: .milliseconds(200)) {
                SettingsPaneView(pane: pane).environment(model)
            }
            #expect(image != nil)
        }
    }

    @Test("Moteurs : sur ce Mac, en chemin, en ligne, sans clé")
    func engines() async throws {
        var mac = Snapshot.existing
        mac.voiceSource = .mac
        var moving = Snapshot.existing, relayed = Snapshot.existing
        moving.voiceMovesHere = true
        relayed.voiceRelay = AppSettings.voiceRelayMac
        let states: [(String, AppSettings, [String: String], @MainActor @Sendable (URL) -> VoiceEngine)] = [
            ("mac", mac, [:], { FakeVoice.engine(in: $0, ready: [.precise]) }),
            ("en-chemin", mac, [:], { FakeVoice.engine(in: $0, ready: [.fast], received: 630_000_000) }),
            ("arrete", mac, [:], { FakeVoice.engine(in: $0, error: .notEnoughSpace(2_100_000_000)) }),
            ("bascule", moving, Self.keys, { FakeVoice.engine(in: $0, received: 630_000_000) }),
            ("limite", moving, Self.keys, { FakeVoice.engine(in: $0, error: .metered) }),
            ("en-ligne", Snapshot.existing, Self.keys, { FakeVoice.engine(in: $0, ready: [.precise]) }),
            ("secours-ici", relayed, Self.keys, { FakeVoice.engine(in: $0, ready: [.precise]) }),
            ("sans-cle", Snapshot.existing, [:], { FakeVoice.engine(in: $0) }),
        ]
        for (name, settings, keys, voice) in states {
            let model = try Demo.model(settings, keys: keys, voice: voice)
            model.followVoice()
            for event in Self.spending { model.recordUsage(event) }
            model.settleRelays()
            for dark in Snapshot.appearances {
                let image = await Snapshot.settled("moteurs-\(name)-\(dark ? "sombre" : "clair")", size: CGSize(width: 664, height: 1_180), dark: dark,
                                                   after: .milliseconds(300)) {
                    SettingsPaneView(pane: .engines).environment(model)
                }
                #expect(image != nil)
            }
        }
    }

    @Test("Dictée : au repos, touche attendue, fn prise par macOS")
    func dictation() async throws {
        for (name, recording, fnUsage) in [("repos", false, 0), ("touche", true, 0), ("fn", false, 2)] {
            let model = try Demo.model()
            model.microphoneStatus = .authorized
            if recording { model.isRecordingShortcut = true }
            try await draw("dictee-\(name)", height: 1_060, model) { DictationPane(fnUsage: { fnUsage }) }
        }
    }

    @Test("Écriture : en français, sans relecture, en anglais")
    func writing() async throws {
        var english = Snapshot.existing
        english.language = .english
        english.dateFormat.order = .monthDayYear
        var french = Snapshot.existing
        french.language = .french
        var local = french
        local.cleanupEnabled = false
        local.speakerAgreement = .feminine
        var man = french
        man.speakerAgreement = .masculine
        for (name, settings) in [("relu", french), ("homme", man), ("sans-relecture", local), ("anglais", english)] {
            try await draw("ecriture-\(name)", height: 1_560, Demo.model(settings, keys: Self.keys)) { WritingPane() }
        }
    }

    @Test("Synchro : à choisir, à jour, en panne, coffre à créer")
    func sync() async throws {
        try await draw("synchro-aucune", height: 980, Demo.model()) { SyncPane() }
        for (name, failure) in [("a-jour", nil), ("en-panne", SyncTransportError.http(502, retryAfter: nil))] as [(String, SyncTransportError?)] {
            let model = try Demo.model(days: 3)
            let vault = MemoryVault(), key = SyncKey.generate()
            SyncFixtures.connect(model, to: vault, clock: TestClock(), key: key)
            model.sync.environment.now = { Date() }
            model.sync.config.deviceName = "Mac du salon"
            vault.fail(failure)
            await model.sync.syncNow(model: model)
            try await draw("synchro-\(name)", height: 1_060, model) { SyncPane() }
        }
    }

    @Test("Synchro : champs S3 et WebDAV, import")
    func syncForms() async throws {
        for backend in [SyncBackendKind.s3, .webdav] {
            let draft = SyncStorage(backend: backend)
            try await draw("synchro-champs-\(backend.rawValue)", height: 640, Demo.model()) {
                StorageChoice(draft: .constant(draft), title: "Test", save: { _ in }).padding(32)
            }
        }
        let model = try Demo.model()
        var faster = model.settings
        faster.typingWPM = 62
        var file = try Demo.model(faster).exportConfiguration()
        file.dictionary += ["Ravenswood", "Éloïse", "Terraform"].map { ConfigurationFile.Term(term: $0) }
        let pending = model.prepareImport(file)
        try await draw("synchro-import", width: 500, height: 400, model) { ConfigurationImportSheet(pending: pending) }
    }

    @Test("Confidentialité : tout reste ici, ou qui reçoit quoi")
    func privacy() async throws {
        var mac = Snapshot.existing
        mac.voiceSource = .mac
        mac.cleanupEnabled = false
        try await draw("confidentialite-mac", height: 1_100, Demo.model(mac)) { PrivacyPane() }
        try await draw("confidentialite-en-ligne", height: 1_100, Demo.model(keys: Self.keys)) { PrivacyPane() }
    }

    @Test("À propos : à jour, version disponible")
    func about() async throws {
        for (name, latest) in [("a-jour", "1.0.0"), ("disponible", "1.1.0")] {
            let status = Self.status(latest: latest)
            await status.checkNow()
            let model = try Demo.model()
            model.previousReleases = Self.releases
            try await draw("a-propos-\(name)", height: 860, model) { AboutPane(status: status) }
        }
    }

    @Test("Mise à jour : proposée, en cours, arrêtée, déjà installée")
    func update() async throws {
        let phases: [(String, UpdateInstaller.Phase)] = [("proposee", .idle), ("en-cours", .downloading(0.42)), ("arretee", .failed(.download))]
        let status = Self.status(latest: "1.1.0")
        for (name, phase) in phases {
            let model = try Demo.model()
            model.updater.previewPhase(phase)
            try await draw("mise-a-jour-\(name)", width: 600, height: 620, model) {
                UpdatePage(release: Self.releases[0], releases: Array(Self.releases.prefix(2)), status: status)
            }
        }
        try await draw("mise-a-jour-installee", width: 600, height: 620, Demo.model()) {
            UpdatePage(release: Self.releases[2], releases: [Self.releases[2]], status: status)
        }
    }

    @Test("Secours du lancement : arrêts répétés, données illisibles")
    func rescue() async throws {
        let model = try Snapshot.model()
        for (name, reason) in [("arrets", .unfinishedLaunches), ("donnees", .unreadableData("L'historique n'a pas pu être ouvert."))] as [(String, StartupRescue.Reason)] {
            try await draw("secours-\(name)", width: 520, height: 230, model) { StartupRescueView(rescue: StartupRescue(version: "1.0.0", reason: reason)) }
        }
    }

    private func draw(_ name: String, width: CGFloat = 664, height: CGFloat, _ model: AppModel, @ViewBuilder _ screen: () -> some View) async throws {
        for dark in Snapshot.appearances {
            let image = await Snapshot.settled("\(name)-\(dark ? "sombre" : "clair")", size: CGSize(width: width, height: height), dark: dark,
                                               after: .milliseconds(300)) { screen().environment(model) }
            #expect(image != nil)
        }
    }

    /// Wispad 1.0, face à cette dernière version publiée.
    private static func status(latest: String) -> BuildStatus {
        let status = BuildStatus(info: ["CFBundleShortVersionString": "1.0.0", "WispadRelease": true], defaults: UserDefaults(suiteName: TestPreferences.suite("apercu"))!)
        let release = releases.first { $0.version == SemanticVersion(latest) } ?? releases[0]
        status.fetchLatest = { .release(release) }
        status.fetchHistory = { nil }
        return status
    }

    static let releases: [ReleaseInfo] = [
        release("1.1.0", days: 1, """
            Les listes se font toutes seules, et le micro suit ton casque.

            ### Nouveau
            - **Listes imbriquées** : une énumération dans une énumération garde ses niveaux.
            - **Casque** : débranché en pleine phrase, la dictée continue sur le micro du Mac.

            ### Corrigé
            - Le texte arrive aussi dans un champ qui vient de s'ouvrir.
            """),
        release("1.0.1", days: 9, """
            ### Corrigé
            - **Raccourci** : ⌃⌥ droits sont reconnus sur un clavier externe.
            - La bulle suit l'écran où tu écris.
            """),
        release("1.0.0", days: 20, """
            Un nouveau Wispad.

            ### Nouveau
            - **Sur ton Mac** : ta voix devient du texte sans connexion ni compte.
            """),
    ]

    private static func release(_ version: String, days: Double, _ notes: String) -> ReleaseInfo {
        ReleaseInfo(version: SemanticVersion(version)!, tag: "v" + version, notes: notes, pageURL: ReleaseCheck.releasesURL,
                    diskImage: DiskImageAsset(url: ReleaseCheck.releasesURL, size: 14_200_000, sha256: String(repeating: "0", count: 64)),
                    publishedAt: Date().addingTimeInterval(-days * 86_400))
    }

    @Test("Autorisations : le chemin exact pour ce qui manque")
    func permissions() async throws {
        let states: [(String, KeyboardPermissions)] = [
            ("accordees", .all), ("aucune", KeyboardPermissions()), ("quelques-apps", KeyboardPermissions(access: .someApps)),
            ("sourde", KeyboardPermissions(access: .everywhere, listenRefused: true)),
        ]
        for (name, keyboard) in states {
            let model = try Snapshot.model(permissions: PermissionReading(microphone: keyboard.access == .none ? .notDetermined : .authorized,
                                                                          keyboard: keyboard, launchAtLogin: false))
            model.plainShortcut = keyboard.access == .everywhere ? nil : PlainShortcut.standard
            for dark in Snapshot.appearances {
                let image = await Snapshot.settled("autorisations-\(name)-\(dark ? "sombre" : "clair")", size: CGSize(width: 664, height: 620), dark: dark,
                                                   after: .milliseconds(200)) {
                    PermissionsPane(guide: .overrides, labels: Snapshot.isEnglish ? .english : .french, follows: false).environment(model)
                }
                #expect(image != nil)
            }
        }
    }

    @Test("Autorisations : l'aide-mémoire posé sur Réglages Système")
    func guideCard() async throws {
        let labels: SystemLabels = Snapshot.isEnglish ? .english : .french
        for dark in Snapshot.appearances {
            let image = await Snapshot.settled("aide-memoire-\(dark ? "sombre" : "clair")", size: CGSize(width: 356, height: 330), dark: dark,
                                               after: .milliseconds(200)) {
                GuideCard(steps: ControlGuide.overrides.steps(labels)) {}
            }
            #expect(image != nil)
        }
        let frame = GuidePanel.frame(of: CGSize(width: 356, height: 300), in: CGRect(x: 0, y: 70, width: 1440, height: 800))
        #expect(frame == CGRect(x: 1068, y: 86, width: 356, height: 300))
    }

    static let keys = ["xai": "xai-fixture-0123456789abcd3f9a", "openai": "sk-proj-fixture0123456789b71c", "deepseek": "sk-fixture-0123456789ab42d8"]

    static let spending: [UsageEvent] = [
        .transcription(provider: .xai, streaming: true, model: "grok-voice-transcribe-2.0", audioSeconds: 11_520, at: Date().addingTimeInterval(-86_400)),
        UsageEvent(createdAt: Date().addingTimeInterval(-3_600), api: .deepSeekCleanup, model: CleanupModel.deepSeek, costUSD: 0.38, latencyMs: 920),
    ]

    @Test("La maquette de la bulle rend la place où on la pose")
    func sketch() {
        let sketch = ScreenSketch(size: CGSize(width: 600, height: 390), screen: CGSize(width: 1512, height: 982))
        let token = CGSize(width: 98, height: 25)
        for anchor in [OverlayAnchor(x: 0.5, y: 0), OverlayAnchor(x: 0, y: 1), OverlayAnchor(x: 1, y: 0.5), OverlayAnchor(x: 0.31, y: 0.44)] {
            let frame = sketch.frame(for: anchor, token: token)
            #expect(sketch.usable.insetBy(dx: -0.5, dy: -0.5).contains(frame))
            let back = sketch.anchor(bottomCenter: CGPoint(x: frame.midX, y: frame.maxY), token: token)
            #expect(abs(back.x - anchor.x) < 0.021 && abs(back.y - anchor.y) < 0.021)
        }
        // Lâchée hors de l'écran, elle reste au bord ; près du centre, elle s'y cale.
        #expect(sketch.anchor(bottomCenter: CGPoint(x: -400, y: 5_000), token: token) == OverlayAnchor(x: 0, y: 0))
        #expect(ScreenSketch.snapped(0.512, steps: 12) == 0.5 && ScreenSketch.snapped(0.54, steps: 12) == 0.54)
    }

    @Test("Poser la bulle déplace la vraie bulle, et le double clic la rend à sa place")
    func placing() throws {
        let model = try Snapshot.model()
        model.placeBubble(.bubble, at: BubbleSpot.top.anchor)
        #expect(BubbleSpot(model.settings.overlayPlacement.anchor(for: .dictation)) == .top)
        #expect(BubbleSpot.choices(for: BubbleSpot.top.anchor).contains(.custom) == false)
        model.placeBubble(.messages, at: OverlayAnchor(x: 0.2, y: 0.3))
        #expect(model.settings.overlayPlacement.anchor(for: .info) == model.settings.overlayPlacement.anchor(for: .alerts))
        #expect(BubbleSpot.choices(for: OverlayAnchor(x: 0.2, y: 0.3)).last == .custom)
        model.placeBubble(.bubble, at: nil)
        #expect(BubbleSpot(model.settings.overlayPlacement.anchor(for: .dictation)) == .bottom)
    }
}
