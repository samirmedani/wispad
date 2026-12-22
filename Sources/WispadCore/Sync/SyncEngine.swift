import Foundation

public enum SyncEngineError: Error, Equatable, Sendable {
    case vaultMismatch(expected: String, found: String)
    case incompatibleVersion(Int)
    case unreadableManifest
    /// Rien dans ce stockage : coffre jamais créé, mauvaise adresse, ou dossier cloud pas encore descendu.
    case noVault
    /// Le manifeste a disparu d'un coffre en service.
    case missingManifest
}

public struct SyncReport: Equatable, Sendable {
    public var pushedSequence: Int?
    public var pushedDictations = 0
    public var pushedTerms = 0
    public var pushedAPICalls = 0
    public var pulledDictations = 0
    public var pulledTerms = 0
    public var pulledAPICalls = 0
    /// Dictées supprimées sur un autre appareil : leur voix et leur signalement restent à effacer ici.
    public var deleted: [DeletedDictation] = []
    /// Appareils dont un lot manque ou ne se lit pas.
    public var gaps: [SyncGap] = []
    /// Réglages de cet appareil, partis dans ce passage.
    public var pushedSharedSettings: SyncSharedSettings?
    public var syncedAt = Date()

    public var totalPulled: Int { pulledDictations + pulledTerms + pulledAPICalls }
    public var totalPushed: Int { pushedDictations + pushedTerms + pushedAPICalls }
    /// Appareils dont la suite n'est pas encore reçue.
    public var waitingPeers: Int { gaps.filter { $0.kind != .skipped }.count }
}

/// Dictée effacée de la base, avec le fichier qu'elle portait.
public struct DeletedDictation: Equatable, Sendable {
    public var id: String
    public var audioPath: String?
}

/// Un trou dans ce qu'un autre appareil a envoyé.
public struct SyncGap: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        /// Lot absent ou illisible : attendu un jour.
        case missing
        /// Jamais arrivé en un jour : la suite est reçue sans lui.
        case skipped
        /// Écrit par une version plus récente, que celle-ci ne sait pas lire : jamais sauté.
        case newerVersion
    }
    public var kind: Kind
    /// Nom de l'appareil, s'il est connu ici.
    public var device: String?
}

/// Passage coupé par une erreur. Ce qu'il a reçu avant est déjà enregistré : à montrer, et rien d'autre à relire.
public struct SyncInterrupted: Error {
    public var partial: SyncReport
    public var underlying: any Error
}

/// Format du coffre : ses chemins et son manifeste.
public enum WispadSyncEngine {
    public static let manifestPath = "manifest.json"
    public static let devicesPrefix = "devices"
    public static let maxItemsPerDelta = 500
    private static let deltaSuffix = ".wsp.enc"

    public static func deltaPath(deviceId: String, sequence: Int) -> String {
        "\(devicesPrefix)/\(deviceId)/\(deltaName(sequence))"
    }

    static func deltaName(_ sequence: Int) -> String {
        String(format: "%06d", sequence) + deltaSuffix
    }

    /// Numéro du lot qui porte ce nom ; nil : ce n'est pas un lot (fichier d'un service cloud, copie en conflit).
    static func deltaSequence(_ name: String) -> Int? {
        guard name.hasSuffix(deltaSuffix), let sequence = Int(name.dropLast(deltaSuffix.count)), sequence > 0 else { return nil }
        return sequence
    }

    /// Vérifie que ce stockage contient bien le coffre de cette clé. N'écrit jamais rien.
    /// - Parameter isKnown: ce Mac a déjà trouvé ce coffre ici.
    public static func verify(transport: any SyncTransport, key: SyncKey, isKnown: Bool = false) async throws {
        guard let raw = try await transport.get(path: manifestPath) else {
            let isEmpty = try await !transport.entries(in: devicesPrefix, after: nil).contains(where: \.isFolder)
            throw isKnown || !isEmpty ? SyncEngineError.missingManifest : .noVault
        }
        guard let manifest = try? JSONDecoder().decode(SyncManifest.self, from: raw), manifest.format == SyncManifest.expectedFormat else {
            throw SyncEngineError.unreadableManifest
        }
        guard manifest.version <= SyncManifest.currentVersion else { throw SyncEngineError.incompatibleVersion(manifest.version) }
        guard manifest.vaultId == key.vaultID else {
            throw SyncEngineError.vaultMismatch(expected: key.vaultID, found: manifest.vaultId)
        }
    }

    /// Crée un coffre dans un stockage vide. Sur demande de l'utilisateur seulement : une mauvaise adresse ou un dossier cloud
    /// pas encore descendu paraissent vides aussi, et y écrire un manifeste bloquerait les autres appareils.
    public static func createVault(transport: any SyncTransport, key: SyncKey) async throws {
        do {
            try await verify(transport: transport, key: key)
        } catch SyncEngineError.noVault {
            try await writeManifest(transport: transport, key: key)
        }
    }

    /// Réécrit le manifeste disparu d'un coffre, une fois sûr que cette clé en ouvre un lot.
    public static func repairVault(transport: any SyncTransport, key: SyncKey) async throws {
        do {
            return try await verify(transport: transport, key: key)
        } catch SyncEngineError.missingManifest, SyncEngineError.unreadableManifest {}
        for device in try await transport.entries(in: devicesPrefix, after: nil) where device.isFolder {
            let folder = "\(devicesPrefix)/\(device.name)"
            for lot in try await transport.entries(in: folder, after: nil) where deltaSequence(lot.name) != nil {
                let path = "\(folder)/\(lot.name)"
                guard let sealed = try await transport.get(path: path), (try? key.open(sealed, relativePath: path)) != nil else { break }
                return try await writeManifest(transport: transport, key: key)
            }
        }
        throw SyncEngineError.vaultMismatch(expected: key.vaultID, found: "")
    }

    private static func writeManifest(transport: any SyncTransport, key: SyncKey) async throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        try await transport.put(path: manifestPath, data: encoder.encode(SyncManifest(vaultId: key.vaultID)))
    }
}

/// Moteur local-first de synchronisation E2EE BYOS, gardé d'un passage à l'autre et recréé quand la clé ou le stockage
/// change :
/// - chaque appareil écrit uniquement dans `devices/<deviceId>/<seq:06>.wsp.enc` (zéro conflit d'écriture) ;
/// - il demande directement le lot suivant de chaque autre appareil, sans jamais relire la liste du coffre : au repos, une
///   requête par appareil, plus la liste des appareils ;
/// - il suit uniquement les mutations locales via `sync_outbox` (zéro boucle d'écho, zéro perte par dérive d'horloge) ;
/// - il exécute toutes les lectures/écritures SQLite hors du pool coopératif Swift (`BlockingQueue`) ;
/// - un lot manquant ou abîmé d'un appareil ne bloque ni les autres appareils ni l'envoi local, et la suite de cet appareil
///   passe devant lui au bout d'un jour.
public actor SyncVault {
    /// Le manifeste ne change presque jamais : relu au premier passage, après un échec ou un doute, puis de temps en temps.
    static let manifestPeriod: TimeInterval = 6 * 3_600
    /// La liste des lots d'un appareil n'apprend qu'une chose de plus que son lot suivant : un trou dans la suite. C'est aussi
    /// le temps laissé à un lot pour arriver.
    static let listPeriod: TimeInterval = 24 * 3_600

    private let key: SyncKey
    private let transport: any SyncTransport
    private let binding: HistoryStore.SyncBinding
    private let now: @Sendable () -> Date
    private var manifestReadAt: Date?
    private var ownLotsRead = false
    private static let storeQueue = BlockingQueue(label: "wispad.sync.store", qos: .utility)

    /// - Parameter place: empreinte de l'emplacement du stockage, pour reconnaître le coffre d'un lancement à l'autre.
    public init(key: SyncKey, transport: any SyncTransport, place: String = "", now: @escaping @Sendable () -> Date = { Date() }) {
        self.key = key
        self.transport = transport
        self.now = now
        binding = HistoryStore.SyncBinding(vault: key.vaultID, place: place)
    }

    /// Un passage complet : recevoir, puis envoyer. Coupé en route, lève `SyncInterrupted`.
    /// - Parameter settings: réglages partagés de cet appareil, datés de leur dernier changement ici ; nil : rien à partager.
    public func sync(store: HistoryStore, device: DeviceIdentity, settings: SyncSharedSettings? = nil) async throws -> SyncReport {
        var report = SyncReport(syncedAt: now())
        do {
            if manifestReadAt.map({ now().timeIntervalSince($0) >= Self.manifestPeriod }) ?? true {
                let known = try await Self.storeQueue.run { try store.syncBinding() }
                try await WispadSyncEngine.verify(transport: transport, key: key, isKnown: known?.isSame(as: binding) == true)
                try await settle(store, from: known, own: device.deviceId)
                manifestReadAt = now()
            }
            try await receive(&report, store: store, device: device)
            try await send(&report, store: store, device: device, settings: settings)
            return report
        } catch {
            manifestReadAt = nil
            throw SyncInterrupted(partial: report, underlying: error)
        }
    }

    /// La numérotation, les appareils connus et la boîte d'envoi ne valent que dans le coffre où ils ont commencé. Dans un
    /// autre, tout repart de zéro, une fois ce coffre joint : ce Mac y attendrait des lots qui n'y seront jamais, et les
    /// autres attendraient les siens.
    private func settle(_ store: HistoryStore, from known: HistoryStore.SyncBinding?, own: String) async throws {
        guard let known, known.isSame(as: binding) else {
            return try await Self.storeQueue.run { [binding] in try store.startSync(in: binding) }
        }
        guard !known.proven else { return }
        // Stockage changé sous une version qui ne le remarquait pas : l'historique d'avant n'y est jamais arrivé. Les numéros
        // continuent quand même : un appareil passé ici en même temps attend la suite, pas un nouveau départ.
        var isComplete = true
        let last = try await Self.storeQueue.run { try store.syncCursor(for: own) }
        if last > 0, case .absent = try await lot(1, of: own) { isComplete = false }
        try await Self.storeQueue.run { [binding, isComplete] in try store.confirmSync(in: binding, isComplete: isComplete) }
    }

    // MARK: Recevoir

    private func receive(_ report: inout SyncReport, store: HistoryStore, device: DeviceIdentity) async throws {
        let peers = try await transport.entries(in: WispadSyncEngine.devicesPrefix, after: nil)
            .filter { $0.isFolder && $0.name != device.deviceId }.map(\.name).sorted()
        for peer in peers { try await read(peer, into: &report, store: store) }
    }

    /// Lots de cet appareil pas encore reçus, dans l'ordre.
    private func read(_ peer: String, into report: inout SyncReport, store: HistoryStore) async throws {
        var state = try await Self.storeQueue.run { try store.syncPeer(peer) }
        var next = try await lot(state.receivedThrough + 1, of: peer)
        while case .delta(let delta) = next {
            state.receivedThrough += 1
            state.gapSince = nil
            try await apply(delta, from: peer, sequence: state.receivedThrough, peer: state, into: &report, store: store)
            next = try await lot(state.receivedThrough + 1, of: peer)
        }
        // Rien de lisible à ce numéro : la fin de la suite, ou un trou.
        let known = state, date = now()
        switch next {
        case .newer: state.gapSince = nil
        case .delta, .absent: break
        case .damaged, .notReady:
            // Fichier à moitié écrit, ou coffre remplacé par un autre : le manifeste le dira au prochain passage.
            if case .damaged = next { manifestReadAt = nil }
            if state.gapSince == nil { (state.gapSince, state.listedAt) = (date, date) }
        }
        if state.listedAt.map({ date.timeIntervalSince($0) >= Self.listPeriod }) ?? true {
            state.listedAt = date
            try await readAroundHoles(of: peer, &state, mayGoOn: next.isHole, into: &report, store: store)
        }
        if state != known { try await Self.storeQueue.run { [state] in try store.noteSyncPeer(peer, state) } }

        let kind: SyncGap.Kind? = if case .newer = next { .newerVersion } else if state.gapSince != nil { .missing } else if state.skipped.isEmpty { nil } else { .skipped }
        if let kind {
            report.gaps.append(SyncGap(kind: kind, device: try await Self.storeQueue.run { try store.syncDeviceName(peer) }))
        }
    }

    /// Une fois par jour, avec la liste des lots de cet appareil : voit un trou, reçoit un lot arrivé en retard, et passe
    /// devant celui qui manque depuis un jour. Chaque lot se suffit (versions et suppressions datées) : l'ordre n'y change
    /// rien, et celui qui finit par arriver s'applique sans rien défaire.
    private func readAroundHoles(of peer: String, _ state: inout HistoryStore.SyncPeer, mayGoOn: Bool, into report: inout SyncReport,
                                 store: HistoryStore) async throws {
        let present = try await sequences(of: peer, after: min(state.skipped.first ?? .max, state.receivedThrough + 1) - 1)
        for sequence in present where state.skipped.contains(sequence) {
            guard case .delta(let delta) = try await lot(sequence, of: peer) else { continue }
            state.skipped.remove(sequence)
            try await apply(delta, from: peer, sequence: sequence, peer: state, into: &report, store: store)
        }
        guard mayGoOn else { return }
        if state.gapSince != nil {
            for sequence in present where sequence > state.receivedThrough {
                guard case .delta(let delta) = try await lot(sequence, of: peer) else { continue }
                state.skipped.insert(integersIn: state.receivedThrough + 1..<sequence)
                state.receivedThrough = sequence
                try await apply(delta, from: peer, sequence: sequence, peer: state, into: &report, store: store)
            }
        }
        state.gapSince = present.contains { $0 > state.receivedThrough } ? state.gapSince ?? now() : nil
    }

    private enum Lot {
        case delta(SyncDelta)
        case absent
        /// Présent, resté dans le cloud.
        case notReady
        case damaged
        /// Écrit par une version plus récente.
        case newer(Int)

        /// Faux : la suite attend une mise à jour de l'app, pas un fichier.
        var isHole: Bool { if case .newer = self { false } else { true } }
    }

    private func lot(_ sequence: Int, of device: String) async throws -> Lot {
        let path = WispadSyncEngine.deltaPath(deviceId: device, sequence: sequence)
        do {
            guard let sealed = try await transport.get(path: path) else { return .absent }
            guard let json = try? key.open(sealed, relativePath: path) else { return .damaged }
            let delta = try? JSONDecoder().decode(SyncDelta.self, from: json)
            guard let version = delta?.version ?? (try? JSONDecoder().decode(SyncDelta.Format.self, from: json))?.version else { return .damaged }
            guard version <= SyncDelta.currentVersion else { return .newer(version) }
            return delta.map { .delta($0) } ?? .damaged
        } catch SyncTransportError.notDownloaded {
            return .notReady
        }
    }

    /// Seule liste de lots : celle d'un appareil, au premier contact, une fois par jour ou quand un numéro est pris.
    private func sequences(of device: String, after last: Int) async throws -> [Int] {
        try await transport.entries(in: "\(WispadSyncEngine.devicesPrefix)/\(device)", after: WispadSyncEngine.deltaName(last))
            .compactMap { $0.isFolder ? nil : WispadSyncEngine.deltaSequence($0.name) }
            .filter { $0 > last }.sorted()
    }

    /// Une transaction SQLite par lot : son contenu et la position de lecture avancent ensemble.
    private func apply(_ delta: SyncDelta, from device: String, sequence: Int, peer: HistoryStore.SyncPeer? = nil,
                       into report: inout SyncReport, store: HistoryStore) async throws {
        let changes = try await Self.storeQueue.run { try store.applyRemoteDelta(delta, peerDeviceID: device, sequence: sequence, peer: peer) }
        report.pulledDictations += changes.dictations
        report.pulledTerms += changes.terms
        report.pulledAPICalls += changes.apiCalls
        report.deleted += changes.deleted
    }

    // MARK: Envoyer

    private func send(_ report: inout SyncReport, store: HistoryStore, device: DeviceIdentity, settings local: SyncSharedSettings?) async throws {
        let (known, received) = try await Self.storeQueue.run { (try store.syncSettingsDate(), try store.receivedSettings()) }
        var settings = local
        if let known {
            // Seulement s'ils ont changé ici depuis les derniers que le coffre contient. Un appareil qui rejoint prend ceux
            // du coffre : les siens n'y vont pas.
            if settings?.updatedAt ?? 0 <= known || received?.joins == true { settings = nil }
        } else if report.waitingPeers > 0 {
            // Un lot manque : il porte peut-être les réglages de ce coffre. Ceux d'ici attendent, plutôt que de s'imposer.
            settings = nil
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]

        while true {
            let waiting = try await Self.storeQueue.run { try store.pendingSyncCount() }
            guard waiting > 0 || settings != nil || !ownLotsRead else { return }
            let sequence = try await freeSequence(&report, store: store, own: device.deviceId)
            // Lue après nos propres lots : ce qui était déjà parti n'y est plus.
            let batch = try await Self.storeQueue.run {
                try store.pendingSyncBatch(localDevice: device, limit: WispadSyncEngine.maxItemsPerDelta)
            }
            guard !batch.isEmpty || settings != nil else { return }

            let date = now().timeIntervalSince1970
            let delta = SyncDelta(
                deviceId: device.deviceId,
                deviceName: device.deviceName,
                devicePlatform: device.platform.rawValue,
                sequence: sequence,
                createdAt: date,
                dictations: batch.dictations,
                dictionary: batch.dictionary,
                refusals: batch.refusals,
                sharedSettings: settings,
                apiCalls: batch.apiCalls.isEmpty ? nil : batch.apiCalls
            )
            let path = WispadSyncEngine.deltaPath(deviceId: device.deviceId, sequence: sequence)
            try await transport.put(path: path, data: key.seal(encoder.encode(delta), relativePath: path))
            try await Self.storeQueue.run { [settings] in
                try store.confirmSyncPush(batch, settings: settings, device: device.deviceId, sequence: sequence, at: date)
            }

            report.pushedSequence = sequence
            if settings != nil { report.pushedSharedSettings = settings }
            report.pushedDictations += batch.dictations.count
            report.pushedTerms += batch.dictionary.count
            report.pushedAPICalls += batch.apiCalls.count
            settings = nil
        }
    }

    /// Numéro du prochain lot de cet appareil. Un numéro déjà pris n'est jamais réécrit : ceux qui l'ont lu ne le reliront
    /// pas. Il l'est après une base perdue ou restaurée d'une copie, ou un envoi reçu dont la réponse s'est perdue ; ces lots
    /// sont alors relus comme ceux d'un autre, et la suite reprend après eux. Demandé avant chaque envoi, et une fois par
    /// lancement. Un lot illisible à ce numéro n'a servi à personne : il est remplacé.
    private func freeSequence(_ report: inout SyncReport, store: HistoryStore, own: String) async throws -> Int {
        var last = try await Self.storeQueue.run { try store.syncCursor(for: own) }
        switch try await lot(last + 1, of: own) {
        case .absent, .damaged: break
        case .notReady: throw SyncTransportError.notDownloaded
        case .newer(let version): throw SyncEngineError.incompatibleVersion(version)
        case .delta:
            for sequence in try await sequences(of: own, after: last) {
                switch try await lot(sequence, of: own) {
                case .delta(let delta):
                    try await apply(delta, from: own, sequence: sequence, into: &report, store: store)
                    last = sequence
                case .notReady: throw SyncTransportError.notDownloaded
                case .newer(let version): throw SyncEngineError.incompatibleVersion(version)
                case .absent, .damaged: continue
                }
            }
        }
        ownLotsRead = true
        return last + 1
    }
}
