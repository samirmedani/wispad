import AppKit
import CoreImage
import CryptoKit
import Foundation
import os
import WispadCore

/// Raccourci d'un dossier cloud déjà installé sur ce Mac (iCloud Drive, OneDrive, Dropbox, Google Drive).
struct DetectedCloudFolder: Identifiable, Equatable {
    var id: String { path }
    var name: String
    var path: String
    var symbol: String
}

/// Pilote la synchronisation texte seul chiffrée de bout en bout (BYOS, zéro serveur central).
@MainActor
@Observable
final class SyncController {
    enum ConnectionStatus: Equatable {
        case idle
        case testing
        case pending
        case ok
        /// Le stockage répond, sans aucun coffre.
        case empty
        case failed
    }

    /// Horloge, stockage et Mac, remplacés par les tests : jamais un vrai serveur.
    struct Environment {
        var now: @Sendable () -> Date = { Date() }
        var machineID: () -> String? = SyncLocalConfig.machineID
        var transport: (SyncStorage) throws -> any SyncTransport = { try $0.makeTransport() }
    }

    var config: SyncLocalConfig
    private(set) var isSyncing = false
    /// Panne en cours ; nil : tout va bien.
    private(set) var pause: SyncPause?
    private(set) var lastSyncedAt: Date?
    private(set) var lastError: String?
    private(set) var lastSummary: String?
    var connectionStatus: ConnectionStatus = .idle
    /// Coffre tout juste créé : le lien d'appairage, qui porte sa clé, n'a pas encore été copié.
    var shouldKeepKey = false

    /// Import d'un lien `wispad-sync://` ouvert depuis l'extérieur : toujours confirmé par l'utilisateur avant application.
    var pendingPairingURI: String?
    var pendingPairingSummary: String?

    /// nil : rien n'est lu ni écrit (tests).
    @ObservationIgnored private let file: SyncConfigFile?
    @ObservationIgnored var environment = Environment()
    @ObservationIgnored private var retry = SyncRetry()
    @ObservationIgnored private var pace = SyncPace()
    @ObservationIgnored private var outage: HistoryStore.SyncOutage?
    /// Coffre où l'historique de ce Mac a été envoyé.
    @ObservationIgnored private var knownVault: HistoryStore.SyncBinding?
    /// Coffre ouvert, gardé d'un passage à l'autre tant que le stockage et la clé ne changent pas.
    @ObservationIgnored private var opened: (storage: SyncStorage, key: SyncKey, vault: SyncVault)?
    /// Le seul réveil de la synchro ; nil avant `start` (tests) ou synchro désactivée.
    @ObservationIgnored private var wakeup: Task<Void, Never>?
    @ObservationIgnored private var started = false
    @ObservationIgnored private var activeSyncTask: Task<Void, Never>?
    /// Demande arrivée pendant un passage : il ne l'a peut-être pas prise en compte.
    @ObservationIgnored private var waiting: SyncRetry.Trigger?
    @ObservationIgnored private var applyingRemoteSettings = false
    nonisolated private static let storeQueue = BlockingQueue(label: "wispad.sync-state", qos: .utility)
    nonisolated private static let log = Logger.wispad("synchro")

    init(supportURL: URL, persists: Bool = true) {
        file = persists ? SyncConfigFile(url: supportURL.appendingPathComponent("sync-config.json")) : nil
        config = file?.load() ?? SyncLocalConfig()
        guard file?.wasDamaged == true else { return }
        lastError = String(localized: "Tes réglages de synchro étaient abîmés : vérifie-les. Une copie est gardée à côté.")
        saveConfig()
    }

    /// Reprend ce que la base sait : la panne commencée avant ce lancement, et le coffre auquel elle appartient. Avant tout
    /// changement de réglage : une base d'avant ce suivi appartient au coffre configuré à cet instant.
    func attach(_ store: HistoryStore) {
        settleIdentity(store)
        outage = (try? store.syncOutage()) ?? nil
        retry = SyncRetry(pausedSince: outage?.since)
        if let current = currentVault {
            let settingsAt = config.sharedSettingsDirty ? 0 : config.sharedSettingsUpdatedAt
            knownVault = (try? store.resumeSync(in: current, settingsAt: config.sharedSettingsAdopted ? settingsAt : nil)) ?? nil
        } else {
            knownVault = (try? store.syncBinding()) ?? nil
        }
    }

    /// Données copiées depuis un autre Mac : celui-ci prend son identifiant et son nom, et l'autre devient un appareil dont
    /// tout est déjà reçu. Base occupée : au prochain lancement.
    private func settleIdentity(_ store: HistoryStore) {
        guard let machineID = environment.machineID() else { return }
        if config.isCopied(on: machineID) {
            guard (try? store.retireSyncIdentity(config.deviceId)) != nil else { return }
            config.deviceId = UUID().uuidString
            config.deviceName = SyncLocalConfig.defaultDeviceName()
            Self.log.notice("données venues d'un autre Mac : nouvel identifiant")
        } else if !config.machine.isEmpty {
            return
        }
        config.sign(on: machineID)
        saveConfig()
    }

    /// Coffre de la configuration enregistrée ; nil tant qu'elle est incomplète.
    private var currentVault: HistoryStore.SyncBinding? {
        guard let key = config.key, config.storage.isConfigured else { return nil }
        return HistoryStore.SyncBinding(vault: key.vaultID, place: config.storage.place)
    }

    /// Vrai si ce stockage est un autre coffre que celui de l'historique : tout y repartira de zéro, et l'écran le dit avant.
    func startsOver(in storage: SyncStorage) -> Bool {
        guard let knownVault, let key = config.key, storage.isConfigured else { return false }
        return !knownVault.isSame(as: HistoryStore.SyncBinding(vault: key.vaultID, place: storage.place))
    }

    /// Remplace le stockage d'un bloc : aucun passage ne part vers une adresse à moitié tapée.
    func save(_ storage: SyncStorage, model: AppModel) async {
        if startsOver(in: storage) {
            config.sharedSettingsAdopted = false
            config.foreignSettings = ""
        }
        config.storage = storage
        connectionStatus = .idle
        saveConfig()
        await forgetOutage(model.store)
        if config.enabled { await syncNow(model: model) }
    }

    /// Active ou coupe la synchro. Coupée, elle n'a plus de panne à signaler, ni au menu ni dans la bulle.
    func setEnabled(_ enabled: Bool, model: AppModel) async {
        if enabled, config.backend == .off { config.backend = .folder }
        config.enabled = enabled
        saveConfig()
        if enabled {
            if config.storage.isConfigured { await syncNow(model: model) }
            return
        }
        planNext(model)
        lastError = nil
        connectionStatus = .idle
        await forgetOutage(model.store)
    }

    var deviceIdentity: DeviceIdentity {
        let name = config.deviceName.trimmingCharacters(in: .whitespacesAndNewlines)
        return DeviceIdentity(
            deviceId: config.deviceId,
            deviceName: name.isEmpty ? SyncLocalConfig.defaultDeviceName() : name,
            platform: .macos
        )
    }

    func saveConfig() { file?.save(config) }

    /// Avant de quitter : la dernière configuration est sur le disque.
    func flushConfig() { file?.flush() }

    /// Lien d'appairage `wispad-sync://v1?data=...` pour connecter un iPhone, un PC Windows ou un autre Mac.
    func pairingURI() -> String? {
        guard let key = try? SyncKey(base64URL: config.syncKeyBase64URL) else { return nil }
        let pairing: SyncPairingConfig
        switch config.backend {
        case .off:
            return nil
        case .folder:
            let path = config.folderPath.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !path.isEmpty else { return nil }
            let hint = URL(fileURLWithPath: path).lastPathComponent
            pairing = SyncPairingConfig(syncKey: key.base64URL, backend: .folder, folderHint: hint.isEmpty ? "WispadSync" : hint)
        case .s3:
            let s3 = config.storage.effectiveS3Config
            guard s3.isConfigured else { return nil }
            pairing = SyncPairingConfig(syncKey: key.base64URL, backend: .s3, s3: s3)
        case .webdav:
            guard config.webdav.isConfigured else { return nil }
            pairing = SyncPairingConfig(syncKey: key.base64URL, backend: .webdav, webdav: config.webdav)
        }
        return try? pairing.pairingURI()
    }

    /// Copie le lien d'appairage en marquant le presse-papiers comme confidentiel et transitoire
    /// (ignoré par les gestionnaires d'historique de presse-papiers).
    func copyPairingURI(_ uri: String) {
        let pb = NSPasteboard.general
        pb.clearContents()
        let item = NSPasteboardItem()
        item.setString(uri, forType: .string)
        item.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
        item.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.TransientType"))
        pb.writeObjects([item])
    }

    /// Génère une image nette de QR code (CoreImage) sans dépendance externe.
    static func qrImage(from string: String, dimension: CGFloat = 180) -> NSImage? {
        guard let filter = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        filter.setValue(Data(string.utf8), forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let output = filter.outputImage else { return nil }
        let scale = max(1, floor(dimension / max(1, output.extent.width)))
        let scaled = output.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let rep = NSCIImageRep(ciImage: scaled)
        let image = NSImage(size: rep.size)
        image.addRepresentation(rep)
        return image
    }

    /// Prépare l'import d'un lien `wispad-sync://` ouvert depuis l'extérieur et demande confirmation.
    func stagePairingImport(_ raw: String) {
        guard let pairing = SyncPairingConfig.parse(uri: raw) else {
            lastError = String(localized: "Lien d'appairage invalide ou incomplet.")
            return
        }
        pendingPairingURI = raw
        switch pairing.backend {
        case .folder:
            let hint = pairing.folderHint ?? "WispadSync"
            pendingPairingSummary = String(localized: "Dossier local ou cloud (« \(hint) »)")
        case .s3:
            let host = pairing.s3.flatMap { URL(string: $0.endpoint)?.host } ?? "S3"
            let bucket = pairing.s3?.bucket ?? ""
            pendingPairingSummary = String(localized: "Stockage S3/R2 : \(host) (bucket \(bucket))")
        case .webdav:
            let host = pairing.webdav.flatMap { URL(string: $0.url)?.host } ?? "WebDAV"
            pendingPairingSummary = String(localized: "Serveur WebDAV : \(host)")
        case .off:
            pendingPairingSummary = String(localized: "Désactivation de la synchronisation")
        }
    }

    func confirmPendingPairing(model: AppModel) {
        guard let raw = pendingPairingURI else { return }
        pendingPairingURI = nil
        pendingPairingSummary = nil
        if applyPairingURI(raw) {
            model.statusBanner = String(localized: "Synchronisation configurée : synchronisation lancée.")
            // Un lien peut aussi couper la synchro : aucun dossier trouvé sur ce Mac.
            Task { await setEnabled(config.enabled, model: model) }
        }
    }

    func cancelPendingPairing() {
        pendingPairingURI = nil
        pendingPairingSummary = nil
    }

    /// Importe un lien `wispad-sync://v1?data=...` collé ou confirmé par l'utilisateur.
    @discardableResult
    func applyPairingURI(_ raw: String) -> Bool {
        guard let pairing = SyncPairingConfig.parse(uri: raw) else {
            lastError = String(localized: "Lien d'appairage invalide ou incomplet.")
            return false
        }
        config.backend = pairing.backend
        config.replaceKey(with: pairing.syncKey)
        switch pairing.backend {
        case .off:
            config.enabled = false
        case .folder:
            if config.folderPath.isEmpty, let first = Self.detectedCloudFolders().first {
                config.folderPath = first.path
            }
            // Ne pas activer si aucun dossier n'a encore été choisi.
            config.enabled = !config.folderPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .s3:
            if let s3 = pairing.s3 {
                config.s3 = s3
                if let host = URL(string: s3.endpoint)?.host?.lowercased(),
                   host.hasSuffix(".r2.cloudflarestorage.com"),
                   let account = host.split(separator: ".").first {
                    config.cloudflareAccountId = String(account)
                    config.useCustomS3Endpoint = false
                } else {
                    config.useCustomS3Endpoint = true
                }
            }
            config.enabled = config.storage.effectiveS3Config.isConfigured
        case .webdav:
            if let dav = pairing.webdav {
                config.webdav = dav
            }
            config.enabled = config.webdav.isConfigured
        }
        lastError = nil
        connectionStatus = .idle
        saveConfig()
        return true
    }

    /// Essaie ce stockage, même pas encore enregistré. N'y écrit rien.
    func testConnection(_ storage: SyncStorage) async {
        connectionStatus = .testing
        do {
            try await WispadSyncEngine.verify(transport: environment.transport(storage), key: config.key ?? .generate(), isKnown: isKnown(storage))
            connectionStatus = .ok
            lastError = nil
        } catch {
            let failure = failure(error, in: storage)
            connectionStatus = failure == .noVault ? .empty : .failed
            lastError = failure == .noVault ? nil : SyncPause.cause(failure)
        }
    }

    /// Crée un coffre dans le stockage enregistré, et son dossier au besoin, avec la clé de ce Mac ou une neuve.
    func createVault(model: AppModel) async {
        if config.backend == .folder, let folder = config.storage.folder { Self.prepareFolder(folder) }
        let key = config.key ?? .generate()
        // Écrite avant le coffre : il ne peut pas exister sans elle.
        if key != config.key { config.replaceKey(with: key.base64URL) }
        saveConfig()
        await build(model) { try await WispadSyncEngine.createVault(transport: $0, key: key) }
        shouldKeepKey = pause == nil
    }

    /// Réécrit le manifeste disparu de ce coffre.
    func repairVault(model: AppModel) async {
        guard let key = config.key else { return }
        await build(model) { try await WispadSyncEngine.repairVault(transport: $0, key: key) }
    }

    private func build(_ model: AppModel, _ work: (any SyncTransport) async throws -> Void) async {
        do {
            try await work(environment.transport(config.storage))
            await syncNow(model: model)
        } catch {
            await noteFailure(error, model: model)
        }
    }

    private func isKnown(_ storage: SyncStorage) -> Bool { knownVault?.place == storage.place }

    /// Dossier pas encore créé, là où aucun coffre n'a été vu : un coffre à créer, pas un disque débranché.
    private func failure(_ error: any Error, in storage: SyncStorage) -> SyncFailure {
        let failure = SyncFailure(error)
        guard failure == .folderMissing, let folder = storage.folder, !isKnown(storage), Self.canCreateFolder(folder) else { return failure }
        return .noVault
    }

    /// Note un réglage partagé changé ici, avec sa date. Faux si rien n'a changé : un réglage reçu d'un autre appareil n'est
    /// jamais renvoyé.
    /// - Parameter byUser: faux si le bloc a changé sans toi, enrichi par une mise à jour de l'app. Daté juste après les
    ///   réglages qu'il complète, il ne l'emporte jamais sur un changement fait entre-temps sur un autre appareil.
    @discardableResult
    func noteSettingsChanged(_ settings: AppSettings, byUser: Bool = true) -> Bool {
        guard !applyingRemoteSettings, let json = Self.encodeSharedSettingsJSON(from: settings) else { return false }
        let digest = Self.sha256Hex(json)
        guard digest != config.sharedSettingsHash else { return false }
        let isFirst = config.sharedSettingsHash.isEmpty
        config.sharedSettingsHash = digest
        // Toujours après les réglages qu'il remplace, même reçus d'un appareil dont l'horloge avance.
        config.sharedSettingsUpdatedAt = max(byUser || isFirst ? Date().timeIntervalSince1970 : 0, config.sharedSettingsUpdatedAt + 0.001)
        if !isFirst { config.sharedSettingsDirty = true }
        saveConfig()
        return !isFirst
    }

    // MARK: Quand passer

    /// Au lancement : premier passage, puis un réveil programmé à la fois. Le retour du réseau et le réveil du Mac
    /// donnent un essai.
    func start(model: AppModel) {
        guard !started else { return }
        started = true
        let wake: @Sendable () -> Void = { [weak self, weak model] in
            Task { @MainActor in
                guard let self, let model else { return }
                await self.attempt(.wake, model: model)
            }
        }
        NetworkStatus.shared.whenBack(wake)
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { _ in wake() }
        Task {
            // Reçus avant une fermeture : à appliquer même sans réseau.
            await applyReceivedSettings(to: model)
            await syncNow(model: model, automatic: true)
        }
    }

    /// Quelque chose est à envoyer : il part avec ce qui change dans les secondes qui suivent. En panne, il attend avec le
    /// reste : l'essai prévu n'est pas avancé.
    func scheduleSyncIfEnabled(model: AppModel) {
        guard config.enabled, config.storage.isConfigured else { return }
        guard pause == nil else {
            Task { await refreshPending(model.store) }
            return
        }
        pace.changed(now: environment.now())
        planNext(model)
    }

    /// `automatic` faux : l'utilisateur l'a demandé, l'attente d'une panne ne compte pas.
    func syncNow(model: AppModel, automatic: Bool = false) async {
        await attempt(automatic ? .timer : .user, model: model)
    }

    /// Prochain passage ; nil : aucun sans l'utilisateur.
    var nextPass: Date? {
        guard config.enabled else { return nil }
        return pause == nil ? pace.next : pause?.nextAttempt
    }

    private func planNext(_ model: AppModel) {
        wakeup?.cancel()
        wakeup = nil
        guard started, config.enabled, config.storage.isConfigured else { return }
        let now = environment.now()
        // Sans essai prévu (accès refusé…), seul le rappel de la bulle peut encore demander un réveil.
        let reminder = pause.flatMap { pause in
            outage?.announced == false ? max(pause.since.addingTimeInterval(SyncPause.reminderDelay), now.addingTimeInterval(60)) : nil
        }
        guard let date = [nextPass, reminder].compactMap(\.self).min() else { return }
        let delay = max(1, date.timeIntervalSince(now))
        wakeup = Task { @MainActor [weak self, weak model] in
            // Horloge continue : l'heure passée pendant le sommeil du Mac sonne à son réveil.
            try? await Task.sleep(for: .seconds(delay), tolerance: .seconds(min(30, delay / 10)), clock: .continuous)
            guard !Task.isCancelled, let self, let model else { return }
            self.wakeup = nil
            self.remindOfOutage(model)
            await self.attempt(.timer, model: model)
            if self.wakeup == nil { self.planNext(model) }
        }
    }

    /// Un passage, si l'état de la panne le permet à cette demande.
    func attempt(_ trigger: SyncRetry.Trigger, model: AppModel) async {
        if let active = activeSyncTask {
            if waiting != .user { waiting = trigger }
            await active.value
            return
        }
        guard config.enabled else { return }
        guard config.storage.isConfigured else {
            if trigger == .user { lastError = SyncPause.cause(.incompleteConfiguration) }
            return
        }
        guard retry.allows(trigger, now: environment.now()) else { return }
        if trigger == .wake, pause == nil, !pace.wakes(now: environment.now()) { return }
        // Hors ligne : aucune requête. Un dossier, lui, se lit sans réseau.
        if trigger != .user, config.backend != .folder, !model.dependencies.isOnline() {
            await noteFailure(URLError(.notConnectedToInternet), model: model)
            return
        }
        let vault: SyncVault
        do {
            vault = try openVault()
        } catch {
            await noteFailure(error, model: model)
            return
        }
        let device = deviceIdentity
        let store = model.store

        isSyncing = true
        pace.began()
        if trigger == .user { lastError = nil }
        let target = currentVault
        let task = Task { @MainActor [weak self, weak model] in
            defer {
                self?.isSyncing = false
                self?.activeSyncTask = nil
            }
            do {
                // Un passage coupé en a peut-être reçu : ils comptent avant ceux d'ici.
                if let model { await self?.applyReceivedSettings(to: model) }
                let shared = model.flatMap { self?.settingsToShare($0) }
                let report = try await vault.sync(store: store, device: device, settings: shared)
                guard let self, let model else { return }
                self.knownVault = target
                self.pace.passed(moved: report.totalPulled > 0 || report.pushedSequence != nil, now: self.environment.now())
                self.noteSharedSettingsSent(report)
                await self.applyReceivedSettings(to: model)
                self.show(report, in: model)
                self.lastSyncedAt = report.syncedAt
                self.lastError = nil
                self.lastSummary = Self.formatReport(report)
                self.connectionStatus = report.waitingPeers > 0 ? .pending : .ok
                await self.noteSuccess(store)
            } catch {
                guard let self, let model else { return }
                // Rien d'autre à relire : sans réception, l'historique et tous ses calculs restent valables.
                if let partial = (error as? SyncInterrupted)?.partial {
                    self.noteSharedSettingsSent(partial)
                    self.show(partial, in: model)
                }
                await self.applyReceivedSettings(to: model)
                if self.recallKey(for: error) {
                    self.waiting = .user
                } else if self.config.enabled { // Coupée pendant ce passage : son échec n'intéresse plus personne.
                    await self.noteFailure(error, model: model)
                }
            }
        }
        activeSyncTask = task
        await task.value
        if let trigger = waiting {
            waiting = nil
            if trigger == .user || pause == nil { await attempt(trigger, model: model) }
        }
        planNext(model)
    }

    /// Retour dans un coffre quitté plus tôt : sa clé est restée dans le fichier.
    private func recallKey(for error: any Error) -> Bool {
        guard case SyncEngineError.vaultMismatch(_, let found)? = (error as? SyncInterrupted)?.underlying,
              let key = config.previousKeys.last(where: { (try? SyncKey(base64URL: $0))?.vaultID == found }) else { return false }
        config.replaceKey(with: key)
        saveConfig()
        return true
    }

    private func settingsToShare(_ model: AppModel) -> SyncSharedSettings? {
        guard config.syncSharedSettings else { return nil }
        learnForeignSettings(for: model)
        guard let json = Self.encodeSharedSettingsJSON(from: model.settings, keeping: Self.object(config.foreignSettings)) else { return nil }
        noteSettingsChanged(model.settings, byUser: false)
        return SyncSharedSettings(updatedAt: config.sharedSettingsUpdatedAt, fieldsJSON: json)
    }

    /// Une mise à jour connaît enfin un réglage gardé de côté : la valeur du coffre s'applique, pas celle d'origine.
    private func learnForeignSettings(for model: AppModel) {
        let foreign = Self.object(config.foreignSettings)
        let known = Self.sharedSettingsObject(from: model.settings)
        let learned = foreign.filter { known[$0.key] != nil }
        guard !learned.isEmpty else { return }
        keepForeign(foreign.filter { known[$0.key] == nil })
        model.settings = model.settings.applying(learned)
        model.saveSettings()
    }

    private func keepForeign(_ settings: [String: Any]) {
        config.foreignSettings = settings.isEmpty ? "" : Self.json(settings) ?? ""
    }

    private func noteSharedSettingsSent(_ report: SyncReport) {
        guard let sent = report.pushedSharedSettings else { return }
        config.sharedSettingsAdopted = true
        if config.sharedSettingsUpdatedAt == sent.updatedAt { config.sharedSettingsDirty = false }
        saveConfig()
    }

    /// Applique les réglages reçus, puis les retire de la base : une fermeture entre les deux les applique au lancement
    /// suivant. Partage coupé, ils y attendent.
    private func applyReceivedSettings(to model: AppModel) async {
        let store = model.store
        guard config.syncSharedSettings, let received = await Self.storeQueue.run({ (try? store.receivedSettings()) ?? nil }) else { return }
        if received.joins || received.settings.updatedAt > config.sharedSettingsUpdatedAt { applySharedSettings(received.settings, to: model) }
        await Self.storeQueue.run { try? store.forgetReceivedSettings(received) }
    }

    private func openVault() throws -> SyncVault {
        // Sans clé, seul ce que contient le stockage se verra : coffre à créer, ou à rejoindre. Celle-ci n'est jamais gardée.
        let key = config.key ?? .generate(), storage = config.storage
        if let opened, opened.storage == storage, opened.key == key { return opened.vault }
        let vault = SyncVault(key: key, transport: try environment.transport(storage), place: storage.place, now: environment.now)
        opened = (storage, key, vault)
        return vault
    }

    /// Relit seulement les listes qui ont reçu quelque chose.
    private func show(_ report: SyncReport, in model: AppModel) {
        if report.pulledDictations > 0 { model.reloadHistory() }
        if report.pulledTerms > 0 { model.reloadDictionary() }
        if report.pulledAPICalls > 0 { model.reloadUsage() }
        model.discardFiles(of: report.deleted)
    }

    // MARK: Panne

    private func noteFailure(_ error: any Error, model: AppModel) async {
        let failure = failure(error, in: config.storage)
        let change = retry.failed(failure, retryAfter: SyncTransportError.requestedDelay(error), now: environment.now())
        guard let state = retry.pause else { return }
        // Le journal ne garde que les changements d'état : une panne de plusieurs jours y tient en deux lignes.
        if change != nil { Self.log.notice("synchro en pause : \(failure.label, privacy: .public)") }
        if outage?.since != state.since {
            outage = HistoryStore.SyncOutage(since: state.since)
            await keep(outage, in: model.store)
        }
        pause = SyncPause(failure: failure, pending: pause?.pending ?? 0, nextAttempt: state.nextAttempt, since: state.since)
        await refreshPending(model.store)
        lastSummary = nil
        lastError = SyncPause.cause(failure)
        connectionStatus = .failed
        remindOfOutage(model)
        planNext(model)
    }

    private func noteSuccess(_ history: HistoryStore) async {
        if case .resumed(let attempts)? = retry.succeeded() {
            Self.log.notice("synchro rétablie après \(attempts, privacy: .public) essai(s)")
        }
        await forgetOutage(history)
    }

    private func forgetOutage(_ history: HistoryStore) async {
        retry = SyncRetry()
        pause = nil
        guard outage != nil else { return }
        outage = nil
        await keep(nil, in: history)
    }

    private func keep(_ outage: HistoryStore.SyncOutage?, in history: HistoryStore) async {
        await Self.storeQueue.run { try? history.setSyncOutage(outage) }
    }

    /// Éléments en attente, comptés hors du fil principal.
    private func refreshPending(_ history: HistoryStore) async {
        guard let count = await Self.storeQueue.run({ try? history.pendingSyncCount() }), pause != nil else { return }
        if pause?.pending != count { pause?.pending = count }
    }

    /// Passé un jour de panne, la bulle le dit une fois, jamais pendant une dictée ni à la place d'un autre message.
    private func remindOfOutage(_ model: AppModel) {
        guard let pause, outage?.announced == false, let text = pause.reminder(now: environment.now()),
              model.coordinator.phase == .idle, model.coordinator.notice == nil else { return }
        outage?.announced = true
        let noted = outage
        Task { await keep(noted, in: model.store) }
        model.coordinator.announce(text, relay: false, info: true, seconds: 6)
    }

    /// Détecte les dossiers de synchronisation cloud courants sur macOS pour une configuration en un clic.
    static func detectedCloudFolders(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> [DetectedCloudFolder] {
        let fm = FileManager.default
        var found: [DetectedCloudFolder] = []
        var seenPaths: Set<String> = []

        func appendCandidate(name: String, base: URL, symbol: String) {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: base.path, isDirectory: &isDir), isDir.boolValue else { return }
            let target = base.appendingPathComponent("WispadSync", isDirectory: true).path
            if seenPaths.insert(target).inserted {
                found.append(DetectedCloudFolder(name: name, path: target, symbol: symbol))
            }
        }

        // iCloud Drive
        appendCandidate(
            name: "iCloud Drive",
            base: home.appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs", isDirectory: true),
            symbol: "icloud"
        )

        // CloudStorage dynamique (OneDrive-*, Dropbox*, GoogleDrive-*)
        let cloudStorage = home.appendingPathComponent("Library/CloudStorage", isDirectory: true)
        if let items = try? fm.contentsOfDirectory(at: cloudStorage, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) {
            for item in items.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                let name = item.lastPathComponent
                if name.hasPrefix("OneDrive") {
                    appendCandidate(name: "OneDrive", base: item, symbol: "cloud")
                } else if name.hasPrefix("Dropbox") {
                    appendCandidate(name: "Dropbox", base: item, symbol: "shippingbox")
                } else if name.hasPrefix("GoogleDrive") {
                    let myDriveEn = item.appendingPathComponent("My Drive", isDirectory: true)
                    let myDriveFr = item.appendingPathComponent("Mon Drive", isDirectory: true)
                    let base = fm.fileExists(atPath: myDriveEn.path) ? myDriveEn : (fm.fileExists(atPath: myDriveFr.path) ? myDriveFr : item)
                    appendCandidate(name: "Google Drive", base: base, symbol: "externaldrive.connected.to.line.below")
                }
            }
        }
        return found
    }

    /// Réglages jamais synchronisés en plus de ceux de l'appareil (`AppSettings.deviceOnlyKeys`) : la période affichée,
    /// et ce qu'un Mac resté en 0.9 envoie encore.
    static let navigationKeys: Set<String> = Set(["statisticsSpan"] + AppSettings.retiredKeys)

    /// Réglages partagés avec les autres appareils : tous ceux d'un export de configuration, sans la navigation.
    /// Les huit clés lues par Wispad 0.9.0 (`language`, `cleanupEnabled`, `structureDictation`, `autoParagraphs`,
    /// `selectionCommands`, `speakerAgreement`, `tones`, `typingWPM`) en font partie, au même format.
    static func sharedSettingsObject(from settings: AppSettings) -> [String: Any] {
        settings.exportedObject.filter { !navigationKeys.contains($0.key) }
    }

    /// - Parameter foreign: réglages que cette version ne connaît pas, gardés dans le bloc envoyé.
    static func encodeSharedSettingsJSON(from settings: AppSettings, keeping foreign: [String: Any] = [:]) -> String? {
        json(sharedSettingsObject(from: settings).merging(foreign) { own, _ in own })
    }

    private static func object(_ json: String) -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any] ?? [:]
    }

    private static func json(_ object: [String: Any]) -> String? {
        guard JSONSerialization.isValidJSONObject(object),
              let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// Réglages reçus d'un autre appareil, appliqués par-dessus ceux-ci comme un import de configuration : ceux de
    /// l'appareil et la navigation restent, une valeur illisible ici (autre plateforme, version plus récente) garde la
    /// valeur actuelle, une clé inconnue est gardée pour être renvoyée.
    func applySharedSettings(_ remote: SyncSharedSettings, to model: AppModel) {
        guard let object = (try? JSONSerialization.jsonObject(with: Data(remote.fieldsJSON.utf8))) as? [String: Any] else {
            return
        }
        applyingRemoteSettings = true
        defer { applyingRemoteSettings = false }

        let incoming = object.filter { !Self.navigationKeys.contains($0.key) }
        if model.settings.changes(applying: incoming) > 0 {
            let updated = model.settings.applying(incoming)
            model.settings = updated
            model.saveSettings()
            // Sans application (tests), rien à repeindre.
            if NSApp != nil { AppearanceSwitcher.apply(updated.appearance, animated: true) }
            model.settleRelays()
        }

        let known = AppSettings.deviceOnlyKeys.union(Self.sharedSettingsObject(from: model.settings).keys)
        let foreign = Self.object(config.foreignSettings).merging(incoming) { _, new in new }.filter { !known.contains($0.key) }
        keepForeign(foreign)

        // Synchronise l'empreinte et l'horodatage locaux pour éviter toute boucle d'écho.
        if let json = Self.encodeSharedSettingsJSON(from: model.settings) {
            config.sharedSettingsHash = Self.sha256Hex(json)
        }
        config.sharedSettingsUpdatedAt = remote.updatedAt
        config.sharedSettingsDirty = false
        config.sharedSettingsAdopted = true
        saveConfig()
    }

    /// Crée le dossier choisi s'il manque. Seul endroit où il est créé : la synchro ne le recrée jamais, sinon un coffre vide
    /// prendrait sa place quand un disque ou un partage est déconnecté.
    static func prepareFolder(_ url: URL) {
        if canCreateFolder(url) { try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: false) }
    }

    /// Vrai si ce dossier manque et que son dossier parent existe (dossier cloud, disque ou partage branché).
    private static func canCreateFolder(_ url: URL) -> Bool {
        var parentIsDirectory: ObjCBool = false
        return !FileManager.default.fileExists(atPath: url.path)
            && FileManager.default.fileExists(atPath: url.deletingLastPathComponent().path, isDirectory: &parentIsDirectory)
            && parentIsDirectory.boolValue
    }

    private static func sha256Hex(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// nil : rien n'a bougé, « À jour » suffit.
    private static func formatReport(_ report: SyncReport) -> String? {
        let counts: String? = switch (report.totalPulled, report.totalPushed) {
        case (0, 0): nil
        case (let received, 0): String(localized: "Reçu : \(received).")
        case (0, let sent): String(localized: "Envoyé : \(sent).")
        case (let received, let sent): String(localized: "Reçu : \(received), envoyé : \(sent).")
        }
        guard let gap = report.gaps.first(where: { $0.kind != .skipped }) ?? report.gaps.first else { return counts }
        let device = gap.device ?? String(localized: "un autre appareil")
        return switch gap.kind {
        case .missing: String(localized: "Il manque un fichier de « \(device) ». S'il n'arrive pas d'ici un jour, la suite sera reçue sans lui.")
        case .newerVersion: String(localized: "« \(device) » a une version plus récente de Wispad. Mets ce Mac à jour pour recevoir la suite.")
        case .skipped: [counts, String(localized: "Un fichier de « \(device) » n'est jamais arrivé : des dictées de cet appareil peuvent manquer ici.")]
            .compactMap(\.self).joined(separator: " ")
        }
    }
}
