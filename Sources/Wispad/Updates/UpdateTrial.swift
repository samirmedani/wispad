import Foundation
import WispadCore

/// Essai d'une nouvelle version : l'ancienne reste à côté de l'app, sous un nom caché (`UpdateInstallRules.backupURL`),
/// jusqu'à ce que la nouvelle ait marché une minute. La présence de cette copie est l'essai lui-même : chaque processus
/// la voit, et elle survit à une coupure du Mac.
///
/// L'aide de relance (`UpdateTools.relaunchScript`), partie de l'ancienne version, surveille l'ouverture de la nouvelle
/// jusqu'à ce que celle-ci ait lancé sa propre veille (`sign`) ; `CrashWatch` prend alors la suite. Une fin qui n'est
/// pas une fermeture normale remet l'ancienne version en place. C'est elle qui le fait, lancée depuis sa copie cachée
/// (`Wispad --restore`) : la nouvelle ne sait peut-être même pas démarrer, et macOS ne laisse modifier Wispad qu'à un
/// programme de la même équipe.
enum UpdateTrial {
    /// Marche sans incident au bout de laquelle l'ancienne version est effacée.
    static let duration: Duration = .seconds(60)
    private static let failedKey = "wispad.update.failed"

    static func isOpen(for app: URL = Bundle.main.bundleURL) -> Bool {
        FileManager.default.fileExists(atPath: UpdateInstallRules.backupURL(for: app).path)
    }

    // MARK: - Relais entre les deux veilles

    /// Témoin que la nouvelle version laisse à l'aide de relance : sa propre veille tourne.
    static var witnessURL: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("WispadUpdate.relais")
    }

    static func sign(_ witness: URL = witnessURL) {
        FileManager.default.createFile(atPath: witness.path, contents: nil)
    }

    /// Commun aux deux veilles, qui définissent `backup` et `app` : l'ancienne version se remet en place, puis se rouvre
    /// en arrière-plan en sachant ce qui a échoué.
    static let restoreFunction = """
        restore() {
          failed=$("$backup/Contents/MacOS/Wispad" --restore "$app" 2>/dev/null) || return 1
          /usr/bin/open -g "$app" --args --background --reverted "$failed"
        }
        """

    // MARK: - Retour en arrière

    /// `Wispad --restore <app>` : code de sortie, la version écartée étant écrite sur la sortie ; nil pour tout autre
    /// lancement.
    static func run(_ arguments: [String]) -> Int32? {
        guard arguments.count == 3, arguments[1] == "--restore" else { return nil }
        guard let failed = restore(Bundle.main.bundleURL, to: URL(fileURLWithPath: arguments[2], isDirectory: true)) else { return 1 }
        print(failed)
        return 0
    }

    /// Remet `backup` à la place de `app`, efface la version qui a échoué et la note. Rend cette version, ou nil si rien
    /// n'a bougé : ce n'est pas la copie de secours de cette app, elle n'est plus intacte, ou un autre Wispad installe.
    static func restore(_ backup: URL, to app: URL, defaults: UserDefaults = .standard,
                        isIntact: (URL) -> Bool = { CodeSignature.isSignedLikeThisApp($0) },
                        lock: () -> (() -> Void)? = { UpdateTools.lock(at: UpdateTools.lockURL) }) -> String? {
        let expected = UpdateInstallRules.backupURL(for: app)
        guard backup.resolvingSymlinksInPath().path == expected.resolvingSymlinksInPath().path,
              isOpen(for: app), let unlock = lock() else { return nil }
        defer { unlock() }
        guard isIntact(expected) else { return nil }
        let failed = UpdateTools.bundleVersion(app) ?? ""
        // Nom de travail d'abord : `swap` se sert du nom de secours sur un volume qui ne sait pas échanger deux noms.
        let staged = UpdateInstallRules.stagingURL(for: app)
        try? FileManager.default.removeItem(at: staged)
        guard UpdateTools.move(expected, to: staged) else { return nil }
        do {
            if FileManager.default.fileExists(atPath: app.path) {
                try UpdateTools.swap(staged, into: app)
            } else {
                try FileManager.default.moveItem(at: staged, to: app)
            }
        } catch {
            _ = UpdateTools.move(staged, to: expected)
            return nil
        }
        try? FileManager.default.removeItem(at: staged)
        if !failed.isEmpty { defaults.set(failed, forKey: failedKey) }
        defaults.synchronize()
        return failed
    }

    // MARK: - Version écartée

    /// Version qui n'a pas marché sur ce Mac : plus jamais proposée seule, encore trouvée par une recherche à la main.
    static func failedVersion(defaults: UserDefaults = .standard) -> SemanticVersion? {
        defaults.string(forKey: failedKey).flatMap(SemanticVersion.init)
    }

    /// Version que la personne quitte parce qu'elle ne démarre pas (`StartupRescue`).
    static func noteFailure(of version: String, defaults: UserDefaults = .standard) {
        defaults.set(version, forKey: failedKey)
    }

    /// Cette version vient de réussir son essai : elle n'est plus écartée.
    static func forgetFailure(of version: String, defaults: UserDefaults = .standard) {
        guard let version = SemanticVersion(version), version == failedVersion(defaults: defaults) else { return }
        defaults.removeObject(forKey: failedKey)
    }

    /// Version écartée, dite à l'ancienne par la veille qui la rouvre ; vide si elle était illisible, nil pour un
    /// lancement ordinaire.
    static func revertedVersion(in arguments: [String]) -> String? {
        guard let index = arguments.firstIndex(of: "--reverted") else { return nil }
        let next = arguments.indices.contains(index + 1) ? arguments[index + 1] : ""
        return SemanticVersion(next)?.description ?? ""
    }

    /// Ce que la bulle dit au retour de l'ancienne version.
    static func revertedMessage(failed: String, installed: String?) -> String {
        let current = installed ?? "—"
        return failed.isEmpty
            ? String(localized: "La nouvelle version ne démarrait pas sur ce Mac : Wispad est revenu à la \(current)")
            : String(localized: "La \(failed) ne démarrait pas sur ce Mac : Wispad est revenu à la \(current)")
    }
}
