import AppKit
import CryptoKit
import Foundation
import os
import Security
import WispadCore

/// Ce qui a arrêté une installation. L'app en place n'est jamais laissée à moitié remplacée.
enum UpdateFailure: Error, Equatable {
    /// Un autre Wispad ouvert installe déjà une mise à jour : rien n'est touché.
    case busy
    /// Téléchargement interrompu (réseau, serveur).
    case download
    /// Taille ou empreinte différente de celles annoncées par GitHub.
    case corrupted
    /// Disque d'installation impossible à ouvrir.
    case diskImage
    /// Pas de Wispad dans le disque.
    case missingApp
    /// Version du disque pas plus récente que celle qui tourne.
    case notNewer
    /// Retour en arrière : le disque ne contient pas la version demandée.
    case notRequested
    /// Version que ce Mac ne saurait pas ouvrir : macOS trop ancien, ou exécutable pour un autre processeur.
    case unsupported(MacObstacle)
    /// Signature invalide, absente, ou d'une autre équipe que l'app qui tourne.
    case signature
    /// Copie à côté de l'app impossible.
    case copy
    /// Remplacement impossible : l'ancienne version reste en place.
    case replace
    /// Nouvelle version en place, mais la relance n'a pas pu être préparée.
    case relaunch

    /// Nom court pour le journal, sans chemin ni donnée personnelle.
    var logName: String { String(describing: self) }
}

/// Frontières système de l'installation. Les tests les remplacent : aucun réseau, aucun disque monté, aucune app
/// remplacée ni relancée.
@MainActor
struct UpdateSystem {
    /// Paquet .app qui tourne.
    var appURL: () -> URL = { Bundle.main.bundleURL }
    /// Team ID de la signature de l'app qui tourne ; nil pour une signature locale.
    var teamID: () -> String? = { CodeSignature.currentTeamID() }
    var isWritable: (URL) -> Bool = { FileManager.default.isWritableFile(atPath: $0.path) }
    var isReadOnlyVolume: (URL) -> Bool = { UpdateTools.isReadOnlyVolume($0) }
    /// Dossiers Applications du Mac et du compte.
    var applications = URL(fileURLWithPath: "/Applications", isDirectory: true)
    var userApplications = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications", isDirectory: true)
    var exists: (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.path) }
    /// Dossier de travail temporaire (disque téléchargé, point de montage), effacé à la fin.
    var makeWorkspace: () throws -> URL = { try UpdateTools.makeWorkspace() }
    var download: (DiskImageAsset, URL, @escaping @Sendable (Double?) -> Void) async throws -> Void = {
        try await UpdateTools.download($0, to: $1, progress: $2)
    }
    /// Monte le disque (dans le dossier de travail) et rend son point de montage.
    var mount: (URL, URL) async throws -> URL = { try await UpdateTools.mount($0, under: $1) }
    var detach: (URL) async -> Void = { await UpdateTools.detach($0) }
    /// `CFBundleShortVersionString` d'un paquet .app, sans le charger.
    var bundleVersion: (URL) -> String? = { UpdateTools.bundleVersion($0) }
    /// macOS et processeurs que demande un paquet .app, lus dans le paquet lui-même.
    var requirement: (URL) -> MacRequirement = { UpdateTools.requirement(of: $0) }
    var mac: () -> HostMac = { HostMac.current }
    /// Signature Developer ID valide, de cette équipe, pour l'identifiant de Wispad.
    var verify: (URL, String) async -> Bool = { await UpdateTools.verify($0, teamID: $1) }
    var copy: (URL, URL) async throws -> Void = { try await UpdateTools.copy($0, to: $1) }
    /// Échange la copie et l'app : après l'appel, la copie contient l'ancienne version.
    var swap: (URL, URL) throws -> Void = { try UpdateTools.swap($0, into: $1) }
    /// Change le nom d'une copie cachée ; faux si elle n'a pas bougé.
    var move: (URL, URL) -> Bool = { UpdateTools.move($0, to: $1) }
    var remove: (URL) -> Void = { _ = try? FileManager.default.removeItem(at: $0) }
    /// Efface un paquet entier hors du fil principal : une dictée peut être en cours.
    var discard: (URL) async -> Void = { url in
        await UpdateTools.queue.run { _ = try? FileManager.default.removeItem(at: url) }
    }
    /// Verrou partagé par les instances de Wispad, le temps d'une installation ou du nettoyage du lancement : la
    /// fonction qui le rend, ou nil si un autre Wispad ouvert le tient. macOS le rend aussi quand Wispad est tué.
    var lock: () -> (() -> Void)? = { UpdateTools.lock(at: UpdateTools.lockURL) }
    /// Lance l'aide qui attend la fin de cette instance, ouvre la nouvelle, puis remet la copie de secours (nil : aucune)
    /// si la nouvelle ne démarre pas ; faux si l'aide n'a pas démarré.
    var relaunch: (URL, [String], URL?) -> Bool = { UpdateTools.relaunch($0, arguments: $1, backup: $2) }
    /// Ferme cette instance pour la relance. Ne rend la main que si macOS a refusé de la fermer.
    var terminate: @MainActor () async -> Void = { await UpdateTools.quitForRelaunch() }
    /// Arrêt forcé, quand macOS refuse de fermer l'app après le remplacement. Ne rend jamais la main hors des tests.
    var forceQuit: @MainActor () -> Void = { UpdateTools.forceQuit() }
    var open: @MainActor (URL) -> Void = { _ = NSWorkspace.shared.open($0) }
    /// Pause qui laisse voir une étape trop rapide pour l'œil (vérification, échange des noms, relance).
    var pause: (Duration) async -> Void = { try? await Task.sleep(for: $0) }
    /// Version qui a réussi son essai : elle n'est plus écartée des propositions.
    var forgetFailure: (String) -> Void = { UpdateTrial.forgetFailure(of: $0) }
    /// Fait quitter les autres Wispad ouverts ; faux si l'un d'eux reste.
    var quitOthers: @MainActor () async -> Bool = { await UpdateTools.quitOthers() }
    /// Prépare la réouverture, devant, d'une app rangée ailleurs ; faux si l'aide n'a pas démarré.
    var reopen: (URL, [String]) -> Bool = { UpdateTools.reopen($0, arguments: $1) }

    /// Où est l'app qui tourne.
    var location: AppLocation {
        let app = appURL()
        return AppLocation(app: app, applications: applications, userApplications: userApplications,
                           onReadOnlyVolume: isReadOnlyVolume(app),
                           isWritable: isWritable(app.deletingLastPathComponent()) && isWritable(app),
                           canUseApplications: isWritable(applications))
    }
}

/// Installation en un clic d'une release : téléchargement du disque, vérification de la signature, copie à côté de
/// l'app, remplacement atomique hors dictée, puis relance. L'ancienne version reste à côté le temps de l'essai
/// (`UpdateTrial`). Réglages, clés, historique et dictionnaire vivent hors de l'app : rien n'y touche.
@MainActor
@Observable
final class UpdateInstaller {
    enum Phase: Equatable {
        case idle
        /// Part téléchargée, de 0 à 1 ; nil tant que la taille n'est pas connue.
        case downloading(Double?)
        case verifying
        /// Nouvelle version prête : elle remplace l'app dès que la dictée en cours est finie.
        case waitingForDictation
        case installing
        case relaunching
        case failed(UpdateFailure)
    }

    private(set) var phase: Phase = .idle

    #if DEBUG
    /// Aperçus hors écran seulement : l'avancement à montrer, sans rien télécharger.
    func previewPhase(_ phase: Phase) { self.phase = phase }
    #endif
    /// Release en cours d'installation, ou dont l'installation a échoué.
    private(set) var release: ReleaseInfo?
    /// Version précédente demandée dans Réglages (retour en arrière) ; nil pour une mise à jour.
    private(set) var target: SemanticVersion?
    @ObservationIgnored var system = UpdateSystem()
    @ObservationIgnored private var work: Task<Void, Never>?
    /// Chaque installation a son numéro : une installation annulée ne touche plus à l'état de la suivante.
    @ObservationIgnored private var attempt = 0
    private static let log = Logger.wispad("mise-a-jour")
    /// Durée minimale d'affichage de la vérification, de l'installation et de la relance : sans elle, l'échange de
    /// l'app, instantané, faisait sauter les étapes 3 et 4 et l'app se refermait sans qu'on les voie.
    static let stepDisplay: Duration = .milliseconds(600)

    var isBusy: Bool {
        switch phase {
        case .idle, .failed: return false
        case .downloading, .verifying, .waitingForDictation, .installing, .relaunching: return true
        }
    }

    /// Annulable tant que rien n'est remplacé.
    var canCancel: Bool {
        switch phase {
        case .downloading, .verifying, .waitingForDictation: return true
        case .idle, .installing, .relaunching, .failed: return false
        }
    }

    /// Ce qui empêche d'installer cette release ici ; nil si l'installation en un clic est possible.
    func obstacle(for release: ReleaseInfo, kind: BuildKind) -> UpdateInstallObstacle? {
        UpdateInstallRules.obstacle(kind: kind, release: release, location: system.location, teamID: system.teamID())
    }

    /// Lance l'installation en place. Si elle ne peut pas se faire ici (build de développement, dossier non
    /// modifiable, release sans disque, app sans signature Developer ID), la page de la release s'ouvre à la place.
    /// `beforeQuit` : ce qu'il reste à fermer juste avant la relance. Vrai si l'installation démarre.
    @discardableResult
    func install(_ release: ReleaseInfo, kind: BuildKind, installed: String,
                 target: SemanticVersion? = nil,
                 isIdle: @escaping @MainActor () -> Bool,
                 relaunchArguments: @escaping @MainActor () -> [String],
                 beforeQuit: @escaping @MainActor () -> Void = {}) -> Bool {
        guard !isBusy else { return false }
        if let blocker = obstacle(for: release, kind: kind) {
            Self.log.notice("installation en place impossible (\(String(describing: blocker), privacy: .public)) : page de la release")
            system.open(release.pageURL)
            return false
        }
        guard let asset = release.diskImage, let team = system.teamID() else { return false }
        attempt += 1
        let current = attempt
        let app = system.appURL()
        self.release = release
        self.target = target
        phase = .downloading(nil)
        // Une installation annulée finit de ranger (disque démonté, copie effacée) avant que la suivante commence.
        let previous = work
        work = Task { [weak self] in
            await previous?.value
            await self?.run(attempt: current, asset: asset, teamID: team, app: app, installed: installed,
                            release: release, target: target, isIdle: isIdle, relaunchArguments: relaunchArguments,
                            beforeQuit: beforeQuit)
        }
        return true
    }

    /// Annule pendant le téléchargement, la vérification ou l'attente de la fin d'une dictée : rien n'est remplacé.
    func cancel() {
        guard canCancel else { return }
        attempt += 1
        work?.cancel()
        phase = .idle
    }

    /// Fenêtre de mise à jour fermée après un échec : « Mettre à jour » est de nouveau proposé.
    func dismissFailure() {
        if case .failed = phase { phase = .idle }
    }

    /// Copie cachée laissée par une installation interrompue (Wispad quitté entre la copie et le remplacement) : effacée
    /// au lancement suivant. Jamais l'app elle-même, ni la copie qu'un autre Wispad ouvert est en train d'installer, ni
    /// l'ancienne version gardée pendant l'essai de celle-ci.
    func removeLeftovers() {
        guard let unlock = system.lock() else { return }
        defer { unlock() }
        let leftover = UpdateInstallRules.stagingURL(for: system.appURL())
        if system.exists(leftover) { system.remove(leftover) }
    }

    /// Cette version a marché une minute (`UpdateTrial.duration`) : l'ancienne, gardée pour revenir en arrière, est
    /// effacée. Renommée d'abord : un paquet à moitié effacé ne porte jamais le nom de secours.
    func concludeTrial() async {
        let app = system.appURL()
        let backup = UpdateInstallRules.backupURL(for: app)
        guard system.exists(backup), let unlock = system.lock() else { return }
        defer { unlock() }
        let discarded = UpdateInstallRules.stagingURL(for: app)
        system.remove(discarded)
        guard system.move(backup, discarded) else { return }
        if let version = system.bundleVersion(app) { system.forgetFailure(version) }
        await system.discard(discarded)
    }

    private func run(attempt current: Int, asset: DiskImageAsset, teamID: String, app: URL, installed: String,
                     release: ReleaseInfo, target: SemanticVersion?, isIdle: @MainActor () -> Bool,
                     relaunchArguments: @MainActor () -> [String],
                     beforeQuit: @MainActor () -> Void) async {
        let system = self.system
        guard !Task.isCancelled else { return finish(current, .idle) }
        // Un seul Wispad à la fois : la copie cachée est la même pour toutes ses instances, et un deuxième Wispad
        // ouvert l'effacerait ou la remplacerait pendant que le premier l'échange avec l'app.
        guard let unlock = system.lock() else { return finish(current, .failed(.busy)) }
        defer { unlock() }
        guard let workspace = try? system.makeWorkspace() else { return finish(current, .failed(.download)) }
        defer { system.remove(workspace) }
        let image = workspace.appendingPathComponent(ReleaseCheck.diskImageName)
        do {
            try await system.download(asset, image) { [weak self] fraction in
                _ = Task { @MainActor in self?.noteProgress(fraction, attempt: current) }
            }
        } catch {
            return finish(current, Task.isCancelled ? .idle : .failed((error as? UpdateFailure) ?? .download))
        }
        guard !Task.isCancelled else { return finish(current, .idle) }
        set(.verifying, attempt: current)
        let verifyingSince = ContinuousClock.now
        let volume: URL
        do {
            volume = try await system.mount(image, workspace)
        } catch {
            return finish(current, Task.isCancelled ? .idle : .failed(.diskImage))
        }
        let staged = UpdateInstallRules.stagingURL(for: app)
        var problem: UpdateFailure?
        if !Task.isCancelled {
            problem = await prepare(from: volume, app: app, teamID: teamID, installed: installed, target: target)
        }
        await system.detach(volume)
        if let problem {
            system.remove(staged)
            return finish(current, .failed(problem))
        }
        // Une vérification rapide reste visible un instant : chaque étape se voit passer.
        await system.pause(Self.remaining(since: verifyingSince))
        // La pause qui affiche « Installation » rend la main. Une nouvelle dictée a pu commencer entre les deux
        // contrôles. Aucun await avant l'échange final.
        repeat {
            while !Task.isCancelled, !isIdle() {
                set(.waitingForDictation, attempt: current)
                try? await Task.sleep(for: .milliseconds(300))
            }
            guard !Task.isCancelled else {
                system.remove(staged)
                return finish(current, .idle)
            }
            set(.installing, attempt: current)
            await system.pause(Self.stepDisplay)
        } while !isIdle()
        do {
            try system.swap(staged, app)
        } catch {
            system.remove(staged)
            return finish(current, .failed(.replace))
        }
        set(.relaunching, attempt: current)
        if target == nil {
            Self.log.notice("nouvelle version installée : relance")
        } else {
            Self.log.notice("version précédente installée : relance")
        }
        // La copie cachée contient maintenant l'ancienne version : gardée sous son nom de secours jusqu'à ce que la
        // nouvelle ait marché une minute.
        let backup = UpdateInstallRules.backupURL(for: app)
        let kept = system.move(staged, backup)
        if !kept { system.remove(staged) }
        // « Redémarrage » se voit avant la fermeture ; la nouvelle version le coche en rouvrant la fenêtre.
        await system.pause(Self.stepDisplay)
        system.remove(workspace)
        guard system.relaunch(app, relaunchArguments(), kept ? backup : nil) else { return finish(current, .failed(.relaunch)) }
        beforeQuit()
        await system.terminate()
        // Toujours là : macOS a refusé de fermer Wispad. Cette instance ne peut plus dicter (ses fichiers ont été
        // remplacés : macOS lui retire micro et accessibilité) ; arrêt forcé, l'aide ouvre la nouvelle version.
        Self.log.error("fermeture refusée : arrêt forcé")
        system.forceQuit()
        finish(current, .failed(.relaunch))
    }

    /// Vérifie la nouvelle version dans le disque, la copie à côté de l'app, puis revérifie la copie (c'est elle qui
    /// sera installée). Nil si tout est bon. Retour en arrière (`target`) : exactement la version demandée, plus
    /// ancienne, avec les mêmes vérifications de signature.
    private func prepare(from volume: URL, app: URL, teamID: String, installed: String,
                         target: SemanticVersion?) async -> UpdateFailure? {
        let system = self.system
        let staged = UpdateInstallRules.stagingURL(for: app)
        let backup = UpdateInstallRules.backupURL(for: app)
        let candidate = volume.appendingPathComponent(AppIdentity.displayName + ".app", isDirectory: true)
        guard let version = system.bundleVersion(candidate) else { return .missingApp }
        if let target {
            guard UpdateInstallRules.isRequestedPrevious(version, target: target, installed: installed) else {
                return .notRequested
            }
        } else {
            guard UpdateInstallRules.isNewer(version, than: installed) else { return .notNewer }
        }
        // Avant la copie : installée, une version que macOS refuse d'ouvrir laisserait ce Mac sans Wispad.
        if let obstacle = system.mac().obstacle(to: system.requirement(candidate)) { return .unsupported(obstacle) }
        guard await system.verify(candidate, teamID) else { return .signature }
        system.remove(staged)
        // Essai encore en cours : réussi, puisqu'on installe depuis lui. Sa copie laisse la place à la suivante,
        // renommée d'abord : un paquet à moitié effacé ne porte jamais le nom de secours.
        if system.exists(backup), system.move(backup, staged) { system.remove(staged) }
        do {
            try await system.copy(candidate, staged)
        } catch {
            return .copy
        }
        guard await system.verify(staged, teamID) else { return .signature }
        return nil
    }

    private func set(_ next: Phase, attempt current: Int) {
        guard attempt == current, phase != next else { return }
        phase = next
    }

    /// Ce qui reste à montrer d'une étape commencée à `since` ; zéro si elle a déjà duré assez.
    private static func remaining(since: ContinuousClock.Instant) -> Duration {
        max(.zero, stepDisplay - (ContinuousClock.now - since))
    }

    private func noteProgress(_ fraction: Double?, attempt current: Int) {
        guard attempt == current, case .downloading = phase else { return }
        phase = .downloading(fraction)
    }

    private func finish(_ current: Int, _ next: Phase) {
        guard attempt == current else { return }
        phase = next
        if case .failed(let failure) = next {
            Self.log.error("mise à jour impossible : \(failure.logName, privacy: .public)")
        }
    }
}

/// Outils système de l'installation, hors du fil principal.
enum UpdateTools {
    /// File des appels qui attendent pendant l'installation (disque relu en entier, signature, `hdiutil` et `ditto`
    /// attendus jusqu'à leur fin, plusieurs secondes) : jamais sur un fil de Swift concurrency, que les minuteries d'une
    /// dictée faite pendant le téléchargement partagent. L'installation les demande l'une après l'autre.
    static let queue = BlockingQueue(label: "wispad.mise-a-jour")

    static func makeWorkspace() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("WispadUpdate-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    static func download(_ asset: DiskImageAsset, to destination: URL, progress: @escaping @Sendable (Double?) -> Void) async throws {
        try await DiskImageDownload(destination: destination, progress: progress).run(asset.url)
        try await check(destination, asset: asset)
    }

    /// `checkDownload` hors du fil principal : le disque reçu est lu en entier.
    static func check(_ file: URL, asset: DiskImageAsset) async throws {
        try await queue.run {
            try UpdateTools.checkDownload(file, asset: asset)
        }
    }

    /// Taille et empreinte SHA-256 annoncées par GitHub : un fichier tronqué ou modifié s'arrête ici.
    static func checkDownload(_ file: URL, asset: DiskImageAsset) throws {
        if let size = asset.size {
            let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
            guard (attributes[.size] as? NSNumber)?.int64Value == size else { throw UpdateFailure.corrupted }
        }
        if let expected = asset.sha256 {
            let data = try Data(contentsOf: file, options: .mappedIfSafe)
            let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            guard digest == expected else { throw UpdateFailure.corrupted }
        }
    }

    /// Disque monté en lecture seule, invisible dans le Finder, sans ouverture automatique, dans le dossier de travail :
    /// `hdiutil attach` (macOS 14 à 27), sinon `diskutil image attach`, son remplaçant, s'il échoue ou disparaît
    /// (`hdiutil attach` est signalé obsolète depuis macOS 27). Les deux rendent le même plist.
    static func mount(_ image: URL, under directory: URL) async throws -> URL {
        let hdiutil = await run("/usr/bin/hdiutil", ["attach", "-nobrowse", "-readonly", "-noautoopen", "-plist",
                                                     "-mountrandom", directory.path, image.path])
        if hdiutil.status == 0, let point = UpdateInstallRules.mountPoints(fromPlist: hdiutil.output).first {
            return URL(fileURLWithPath: point, isDirectory: true)
        }
        let volume = directory.appendingPathComponent("volume", isDirectory: true)
        let diskutil = await run("/usr/sbin/diskutil", ["image", "attach", "--plist", "--readOnly", "--nobrowse",
                                                        "--mountPoint", volume.path, image.path])
        guard diskutil.status == 0, let point = UpdateInstallRules.mountPoints(fromPlist: diskutil.output).first else {
            throw UpdateFailure.diskImage
        }
        return URL(fileURLWithPath: point, isDirectory: true)
    }

    /// `hdiutil detach`, forcé au besoin, sinon `diskutil eject`.
    static func detach(_ mountPoint: URL) async {
        if await run("/usr/bin/hdiutil", ["detach", mountPoint.path, "-quiet"]).status == 0 { return }
        if await run("/usr/bin/hdiutil", ["detach", mountPoint.path, "-quiet", "-force"]).status == 0 { return }
        _ = await run("/usr/sbin/diskutil", ["eject", mountPoint.path])
    }

    /// `ditto` garde tout du paquet : liens, attributs, signature.
    static func copy(_ source: URL, to destination: URL) async throws {
        guard await run("/usr/bin/ditto", [source.path, destination.path]).status == 0 else { throw UpdateFailure.copy }
    }

    static func bundleVersion(_ app: URL) -> String? {
        info(of: app)?["CFBundleShortVersionString"] as? String
    }

    /// `LSMinimumSystemVersion`, et les processeurs de l'exécutable : ce que LaunchServices regarde avant d'ouvrir l'app.
    static func requirement(of app: URL) -> MacRequirement {
        let info = info(of: app)
        let executable = (info?["CFBundleExecutable"] as? String).map { app.appendingPathComponent("Contents/MacOS/" + $0) }
        let found = executable.flatMap { CFBundleCopyExecutableArchitecturesForURL($0 as CFURL) as? [Int] } ?? []
        var processors: Set<MacProcessor> = []
        if found.contains(NSBundleExecutableArchitectureARM64) { processors.insert(.appleSilicon) }
        if found.contains(NSBundleExecutableArchitectureX86_64) { processors.insert(.intel) }
        return MacRequirement(system: (info?["LSMinimumSystemVersion"] as? String).flatMap { MacOSVersion($0) },
                              processors: processors)
    }

    /// Info.plist lu dans le fichier : `Bundle` garderait celui de la version remplacée.
    private static func info(of app: URL) -> [String: Any]? {
        guard let data = try? Data(contentsOf: app.appendingPathComponent("Contents/Info.plist")) else { return nil }
        return try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any]
    }

    static func verify(_ app: URL, teamID: String) async -> Bool {
        await queue.run {
            CodeSignature.satisfies(app, bundleID: AppIdentity.bundleID, teamID: teamID)
        }
    }

    static func isReadOnlyVolume(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.volumeIsReadOnlyKey]))?.volumeIsReadOnly == true
    }

    /// Retire la quarantaine de tout le paquet. Sans cela, macOS redemanderait d'approuver la copie et l'ouvrirait encore
    /// depuis un dossier protégé ; l'original, lui, a déjà été approuvé. `ditto --noqtn` la laisse (essayé, macOS 27).
    static func clearQuarantine(_ app: URL) {
        let content = FileManager.default.enumerator(at: app, includingPropertiesForKeys: nil)
        for case let item as URL in [app] + (content?.allObjects ?? []) {
            _ = item.withUnsafeFileSystemRepresentation { $0.map { removexattr($0, "com.apple.quarantine", XATTR_NOFOLLOW) } }
        }
    }

    /// Échange atomique de deux dossiers du même volume (`renamex_np`, APFS). Repli, seulement sur un volume qui ne
    /// sait pas échanger deux noms (HFS+, exFAT, partage réseau) : deux renommages, l'ancienne app remise en place si
    /// le second échoue. Dans les deux cas, `staged` contient ensuite l'ancienne version. Sur un volume qui sait
    /// échanger, un échange raté (disque plein, droits retirés, copie disparue) ne déplace jamais l'app.
    static func swap(_ staged: URL, into app: URL, exchange: (URL, URL) -> Bool = UpdateTools.exchangeNames,
                     canSwap: (URL) -> Bool? = UpdateTools.volumeCanSwap) throws {
        if exchange(staged, app) { return }
        guard canSwap(app.deletingLastPathComponent()) != true else { throw UpdateFailure.replace }
        let fileManager = FileManager.default
        // Copie disparue : rien ne prendrait la place de l'app, qui ne bouge pas.
        guard fileManager.fileExists(atPath: staged.path) else { throw UpdateFailure.replace }
        let backup = UpdateInstallRules.backupURL(for: app)
        try? fileManager.removeItem(at: backup)
        try fileManager.moveItem(at: app, to: backup)
        do {
            try fileManager.moveItem(at: staged, to: app)
        } catch {
            try? fileManager.moveItem(at: backup, to: app)
            throw error
        }
        try? fileManager.moveItem(at: backup, to: staged)
    }

    static func move(_ source: URL, to destination: URL) -> Bool {
        (try? FileManager.default.moveItem(at: source, to: destination)) != nil
    }

    /// `renamex_np` avec `RENAME_SWAP` : vrai si les deux noms ont été échangés d'un coup.
    static func exchangeNames(_ staged: URL, _ app: URL) -> Bool {
        staged.withUnsafeFileSystemRepresentation { (from: UnsafePointer<CChar>?) -> Bool in
            app.withUnsafeFileSystemRepresentation { (to: UnsafePointer<CChar>?) -> Bool in
                guard let from, let to else { return false }
                return renamex_np(from, to, UInt32(RENAME_SWAP)) == 0
            }
        }
    }

    /// Le volume de ce dossier sait-il échanger deux noms d'un coup (APFS) ? Nil si macOS ne le dit pas.
    static func volumeCanSwap(_ folder: URL) -> Bool? {
        (try? folder.resourceValues(forKeys: [.volumeSupportsSwapRenamingKey]))?.volumeSupportsSwapRenaming
    }

    /// Verrou de l'installation : un fichier du dossier temporaire de l'utilisateur, commun à toutes ses instances.
    static var lockURL: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("WispadUpdate.lock")
    }

    /// Prend le verrou sans attendre (`flock`) : la fonction qui le rend, ou nil si un autre Wispad le tient. macOS le
    /// rend aussi à la fin du processus, même tué. Un fichier de verrou impossible à créer (disque plein) ne bloque
    /// rien : le verrou est alors sans effet, comme avant qu'il existe.
    static func lock(at url: URL) -> (() -> Void)? {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let descriptor = open(url.path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { return {} }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
            let held = errno == EWOULDBLOCK
            close(descriptor)
            return held ? nil : {}
        }
        return { _ = close(descriptor) }
    }

    /// Petite aide : attend la fin de cette instance (60 s au plus), puis ouvre la nouvelle version ; LaunchServices
    /// peut mettre un instant à la voir. Chemin et arguments passés à part, jamais dans le texte de la commande.
    /// `backup` : ancienne version à remettre si la nouvelle ne démarre pas (`UpdateTrial`).
    static func relaunch(_ app: URL, arguments: [String], backup: URL? = nil) -> Bool {
        // Témoin d'une mise à jour précédente : il ferait croire que la nouvelle version veille déjà.
        try? FileManager.default.removeItem(at: UpdateTrial.witnessURL)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = relaunchCommand(pid: ProcessInfo.processInfo.processIdentifier, app: app,
                                            arguments: arguments, backup: backup)
        do {
            try process.run()
            return true
        } catch {
            return false
        }
    }

    /// Arguments de `/bin/sh` pour l'aide : le script, toujours le même, puis ses paramètres. Le shell ne lit comme du
    /// code que le script ; numéro du processus, chemins et arguments n'en sont que les paramètres ($1, $2…).
    static func relaunchCommand(pid: Int32, app: URL, arguments: [String], backup: URL? = nil,
                                witness: URL = UpdateTrial.witnessURL) -> [String] {
        ["-c", relaunchScript, "wispad-relance", String(pid), app.path, backup?.path ?? "", witness.path] + arguments
    }

    /// Avec une copie de secours, l'aide reste jusqu'à ce que la nouvelle version veille elle-même (témoin), qu'elle ait
    /// effacé la copie (une 0.9, qui ne connaît pas l'essai) ou qu'elle tourne depuis deux minutes. Trois ouvertures
    /// refusées par macOS, ou aucun Wispad pendant vingt secondes d'affilée : l'ancienne version revient.
    static let relaunchScript = UpdateTrial.restoreFunction + """

        pid=$1; app=$2; backup=$3; witness=$4; shift 4
        i=0
        while /bin/kill -0 "$pid" 2>/dev/null && [ "$i" -lt 300 ]; do /bin/sleep 0.2; i=$((i + 1)); done
        refused=1
        for attempt in 1 2 3; do
          /usr/bin/open -g "$app" --args "$@" && refused=0 && break
          /bin/sleep 2
        done
        [ -d "$backup" ] || exit "$refused"
        uid=$(/usr/bin/id -u)
        absent=0
        i=0
        while [ "$refused" -eq 0 ] && [ "$absent" -lt 20 ]; do
          if [ -e "$witness" ] || [ ! -d "$backup" ] || [ "$i" -ge 120 ]; then exit 0; fi
          if /usr/bin/pgrep -u "$uid" -x Wispad >/dev/null; then absent=0; else absent=$((absent + 1)); fi
          /bin/sleep 1
          i=$((i + 1))
        done
        restore
        """

    /// Attend la fin de cette instance, puis ouvre l'app devant : demandé par un clic, à la différence d'une mise à jour.
    /// Sans cette attente, `open` ne ferait que réactiver celle qui se ferme.
    static func reopen(_ app: URL, arguments: [String] = []) -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = reopenCommand(pid: ProcessInfo.processInfo.processIdentifier, app: app, arguments: arguments)
        return (try? process.run()) != nil
    }

    static func reopenCommand(pid: Int32, app: URL, arguments: [String]) -> [String] {
        let script = """
            pid=$1; app=$2; shift 2
            while /bin/kill -0 "$pid" 2>/dev/null; do /bin/sleep 0.2; done
            exec /usr/bin/open "$app" --args "$@"
            """
        return ["-c", script, "wispad-reouverture", String(pid), app.path] + arguments
    }

    /// Demande aux autres Wispad ouverts de quitter, dix secondes au plus.
    @MainActor
    static func quitOthers() async -> Bool {
        // Jamais depuis un processus de test, qui fermerait le Wispad de la personne.
        guard Bundle.main.bundleIdentifier == AppIdentity.bundleID else { return true }
        let others = NSRunningApplication.runningApplications(withBundleIdentifier: AppIdentity.bundleID)
            .filter { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }
        others.forEach { $0.terminate() }
        for _ in 0..<50 where others.contains(where: { !$0.isTerminated }) { try? await Task.sleep(for: .milliseconds(200)) }
        return others.allSatisfy(\.isTerminated)
    }

    /// Ferme Wispad pour la relance, une fois les feuilles retirées de l'écran ; la fermeture est redemandée jusqu'à
    /// trois fois. Ne rend la main que si elle a été refusée chaque fois (feuille ou fenêtre modale restée ouverte).
    @MainActor
    static func quitForRelaunch() async {
        for attempt in 0..<3 {
            if NSApp.modalWindow != nil { NSApp.abortModal() }
            try? await Task.sleep(for: .milliseconds(attempt == 0 ? 400 : 700))
            NSApp.terminate(nil)
        }
    }

    /// Arrêt sans la fermeture d'AppKit, que macOS a refusée : le délégué range comme à une fermeture normale (son du
    /// Mac rétabli, dictée annulée), les réglages sont écrits, puis le processus s'arrête.
    @MainActor
    static func forceQuit() {
        NotificationCenter.default.post(name: NSApplication.willTerminateNotification, object: NSApp)
        UserDefaults.standard.synchronize()
        exit(0)
    }

    /// Lance un outil du système et attend sa fin, hors du fil principal : code de sortie et sortie standard.
    static func run(_ tool: String, _ arguments: [String]) async -> (status: Int32, output: Data) {
        await queue.run { () -> (status: Int32, output: Data) in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: tool)
            process.arguments = arguments
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = FileHandle.nullDevice
            do {
                try process.run()
            } catch {
                return (status: -1, output: Data())
            }
            let output = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return (status: process.terminationStatus, output: output)
        }
    }
}

/// Téléchargement du disque de la release, avec sa progression. URLSession efface le fichier reçu à la fin du rappel :
/// il est déplacé tout de suite à sa place.
final class DiskImageDownload: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let destination: URL
    private let progress: @Sendable (Double?) -> Void
    private let result = AsyncResult<Void>()
    private let lock = NSLock()
    private var session: URLSession?
    private var reported: Double = -1

    init(destination: URL, progress: @escaping @Sendable (Double?) -> Void) {
        self.destination = destination
        self.progress = progress
    }

    func run(_ url: URL) async throws {
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            let configuration = Network.configuration()
            configuration.timeoutIntervalForRequest = 60
            configuration.timeoutIntervalForResource = 30 * 60
            let session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
            lock.withLock { self.session = session }
            var request = URLRequest(url: url)
            request.setValue(AppIdentity.displayName, forHTTPHeaderField: "User-Agent")
            session.downloadTask(with: request).resume()
            try await result.value()
        } onCancel: {
            self.cancel()
        }
    }

    func cancel() {
        let session = lock.withLock { self.session }
        session?.invalidateAndCancel()
        result.resolve(.failure(CancellationError()))
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard totalBytesExpectedToWrite > 0 else { return }
        let fraction = min(1, Double(totalBytesWritten) / Double(totalBytesExpectedToWrite))
        // Un pour cent à la fois : la fenêtre n'est pas redessinée à chaque paquet.
        let changed = lock.withLock { () -> Bool in
            guard fraction - reported >= 0.01 || (fraction >= 1 && reported < 1) else { return false }
            reported = fraction
            return true
        }
        if changed { progress(fraction) }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard (downloadTask.response as? HTTPURLResponse)?.statusCode == 200 else {
            result.resolve(.failure(UpdateFailure.download))
            return
        }
        do {
            try? FileManager.default.removeItem(at: destination)
            try FileManager.default.moveItem(at: location, to: destination)
            result.resolve(.success(()))
        } catch {
            result.resolve(.failure(error))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        session.finishTasksAndInvalidate()
        // Sans erreur, le fichier a déjà été rangé (ou refusé) juste avant : ce résultat-ci ne compte plus.
        result.resolve(.failure(error ?? UpdateFailure.download))
    }
}

/// Signature de code : Team ID de l'app qui tourne, et contrôle d'une nouvelle version avant de l'installer.
enum CodeSignature {
    /// Team ID de la signature de l'app qui tourne ; nil pour une signature locale (ad hoc) ou absente.
    static func currentTeamID() -> String? {
        var codeRef: SecCode?
        guard SecCodeCopySelf([], &codeRef) == errSecSuccess, let code = codeRef else { return nil }
        var staticRef: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &staticRef) == errSecSuccess, let staticCode = staticRef else { return nil }
        var informationRef: CFDictionary?
        let flags = SecCSFlags(rawValue: UInt32(kSecCSSigningInformation))
        guard SecCodeCopySigningInformation(staticCode, flags, &informationRef) == errSecSuccess,
              let information = informationRef else { return nil }
        let team = (information as NSDictionary)[kSecCodeInfoTeamIdentifier as String] as? String
        return team.flatMap { UpdateInstallRules.isTeamID($0) ? $0 : nil }
    }

    /// Vrai si l'app à cet emplacement est un Wispad intact, de la même équipe que celui-ci.
    static func isSignedLikeThisApp(_ app: URL) -> Bool {
        currentTeamID().map { satisfies(app, bundleID: AppIdentity.bundleID, teamID: $0) } ?? false
    }

    /// Vrai si l'app à cet emplacement est intacte (toutes architectures, code imbriqué compris, validation stricte)
    /// et signée Developer ID par la même équipe, avec le même identifiant (`UpdateInstallRules.requirement`).
    static func satisfies(_ app: URL, bundleID: String, teamID: String) -> Bool {
        guard let text = UpdateInstallRules.requirement(bundleID: bundleID, teamID: teamID) else { return false }
        var requirementRef: SecRequirement?
        guard SecRequirementCreateWithString(text as CFString, [], &requirementRef) == errSecSuccess,
              let requirement = requirementRef else { return false }
        var staticRef: SecStaticCode?
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &staticRef) == errSecSuccess,
              let staticCode = staticRef else { return false }
        let flags = SecCSFlags(rawValue: UInt32(kSecCSCheckAllArchitectures) | UInt32(kSecCSCheckNestedCode)
                               | UInt32(kSecCSStrictValidate))
        return SecStaticCodeCheckValidity(staticCode, flags, requirement) == errSecSuccess
    }
}
