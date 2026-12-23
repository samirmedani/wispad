import AppKit
import Foundation
import UniformTypeIdentifiers
import WispadCore

extension UTType {
    /// Type déclaré par Info.plist. Du JSON, lisible partout, mais que Wispad seul se propose d'ouvrir : avec le type
    /// JSON lui-même, il s'ajoutait au menu « Ouvrir avec » de tous les fichiers JSON du Mac.
    static let wispadConfiguration = UTType(exportedAs: "com.yatofix.wispad.configuration", conformingTo: .json)
}

// MARK: - Réglages exportés

extension AppSettings {
    /// Réglages propres à un appareil, jamais exportés et jamais remplacés par un import : le micro, l'ouverture à
    /// la connexion, les clés coupées, la voix sur ce Mac, le serveur de modèle local, l'état du premier lancement et de
    /// la navigation.
    static let deviceOnlyKeys: Set<String> = [
        "microphoneUID", "launchAtLogin", "disabledKeys", "localModelURL", "onboardingCompleted", "onboardingResume",
        "limitedMode", "updateRemindedVersion", "settingsPane", "mainTab", "showInDock", "voiceSource", "voiceMovesHere",
        "voiceOfferAnswered", "voiceModelChoice", "voiceFixes",
    ]

    /// Réglages à exporter, clé par clé, sans ceux de l'appareil.
    var exportedObject: [String: Any] {
        Self.encodedObject(self).filter { !Self.deviceOnlyKeys.contains($0.key) }
    }

    /// Ces réglages, auxquels ceux du fichier s'appliquent par-dessus ; ceux de l'appareil restent. Un réglage du
    /// fichier illisible ici (version plus récente, autre plateforme) garde sa valeur actuelle.
    func applying(_ imported: [String: Any]) -> AppSettings {
        var merged = Self.encodedObject(self)
        let current = merged
        for (key, value) in imported where !Self.deviceOnlyKeys.contains(key) {
            merged[key] = value
        }
        guard var result = Self.decodedObject(merged) else { return self }
        // Valeur importée illisible : la lecture tolérante l'a remplacée par le défaut ; on garde la valeur actuelle.
        let reread = Self.encodedObject(result)
        var restored = reread
        for (key, value) in imported where !Self.deviceOnlyKeys.contains(key) {
            if let now = reread[key], !StoredJSON.same(now, value), let previous = current[key] { restored[key] = previous }
        }
        if !StoredJSON.same(restored, reread), let fixed = Self.decodedObject(restored) { result = fixed }
        return result
    }

    /// Nombre de réglages que l'import changerait.
    func changes(applying imported: [String: Any]) -> Int {
        let before = Self.encodedObject(self), after = Self.encodedObject(applying(imported))
        return after.filter { key, value in !(before[key].map { StoredJSON.same($0, value) } ?? false) }.count
    }
}

// MARK: - Import en attente

/// Un fichier de configuration lu, montré avant d'être appliqué.
struct ConfigurationImport: Identifiable {
    let id = UUID()
    var file: ConfigurationFile
    var settingsChanges: Int
    var newTerms: [ConfigurationFile.Term]
}

extension AppModel {
    /// Configuration de cet appareil : réglages (sans ceux de l'appareil) et dictionnaire, jamais les clés.
    func exportConfiguration(now: Date = Date()) -> ConfigurationFile {
        let info = Bundle.main.infoDictionary
        let system = ProcessInfo.processInfo.operatingSystemVersion
        let origin = ConfigurationFile.Origin(
            version: info?["CFBundleShortVersionString"] as? String ?? "",
            build: info?["CFBundleVersion"] as? String ?? "",
            platform: "macOS",
            system: "\(system.majorVersion).\(system.minorVersion)" + (system.patchVersion > 0 ? ".\(system.patchVersion)" : "")
        )
        let settings = self.settings.exportedObject
        let terms = dictionary.sorted { $0.createdAt < $1.createdAt }.map(ConfigurationFile.Term.init)
        let notes = ConfigurationText.notes(exportedAt: now, origin: origin, settings: settings.count, terms: terms.count)
        return ConfigurationFile(exportedAt: now, origin: origin, notes: notes, settings: settings, dictionary: terms)
    }

    /// Prépare l'import d'un fichier : ce qu'il changerait, montré avant d'appliquer.
    func prepareImport(_ file: ConfigurationFile) -> ConfigurationImport {
        ConfigurationImport(file: file, settingsChanges: settings.changes(applying: file.settings),
                            newTerms: file.newTerms(comparedTo: dictionary.map(\.term)))
    }

    /// Choisit un fichier de configuration (accueil, Réglages).
    func chooseConfiguration() {
        let panel = NSOpenPanel()
        // Les exports d'avant la 1.0 sont en « .json ».
        panel.allowedContentTypes = [.wispadConfiguration, .json]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        openConfiguration(at: url)
    }

    /// Ouvre un fichier (Réglages › Importer, Finder, agent) : il est montré avant tout changement ; un fichier qui
    /// n'est pas une configuration de Wispad est signalé, rien ne change.
    func openConfiguration(at url: URL) {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url) else {
            statusBanner = String(localized: "Impossible de lire ce fichier.")
            return
        }
        do {
            pendingConfigurationImport = prepareImport(try ConfigurationFile.read(data))
        } catch {
            statusBanner = String(localized: "Ce fichier n'est pas une configuration de Wispad.")
        }
    }

    /// Applique un import : réglages par-dessus ceux de l'appareil, termes absents ajoutés avec leur origine.
    @discardableResult
    func applyImport(_ pending: ConfigurationImport, settings applySettings: Bool, dictionary applyDictionary: Bool) -> (settings: Int, terms: Int) {
        var changed = 0
        if applySettings {
            let updated = settings.applying(pending.file.settings)
            changed = settings.changes(applying: pending.file.settings)
            settings = updated
            saveSettings()
            // Sans application (tests), rien à repeindre.
            if NSApp != nil { AppearanceSwitcher.apply(updated.appearance, animated: true) }
            settleRelays()
        }
        var added = 0
        if applyDictionary {
            for term in pending.file.newTerms(comparedTo: dictionary.map(\.term)) {
                let stored = persist("import du dictionnaire") {
                    try store.addTerm(term.term, origin: term.origin, heard: term.heard, source: term.source,
                                      createdAt: term.addedAt ?? Date())
                }
                if stored { added += 1 }
            }
            reloadDictionary()
        }
        pendingConfigurationImport = nil
        statusBanner = ConfigurationText.imported(settings: changed, terms: added)
        return (changed, added)
    }

    /// Prompt à coller dans un agent (Codex, Claude Code…) : il installe Wispad sur l'autre appareil et applique la
    /// configuration, que le prompt contient. Jamais de clé : l'agent les demande une par une.
    func agentPrompt(for file: ConfigurationFile) throws -> String {
        let json = String(decoding: try file.encoded(), as: UTF8.self)
        return ConfigurationText.agentPrompt(origin: file.origin, exportedAt: file.exportedAt, json: json)
    }
}

// MARK: - Textes

enum ConfigurationText {
    static func fileName(_ date: Date = Date()) -> String {
        "Wispad-configuration-\(date.formatted(.iso8601.year().month().day())).wispad"
    }

    static func dateLine(_ date: Date) -> String {
        date.formatted(.dateTime.day().month(.wide).year().hour().minute().locale(appLocale))
    }

    static func originLine(_ origin: ConfigurationFile.Origin, exportedAt: Date) -> String {
        let platform = origin.platform.isEmpty ? "" : " " + String(localized: "sur \(origin.platform) \(origin.system)")
        return String(localized: "Exportée le \(dateLine(exportedAt)) depuis \(origin.app) \(origin.version)") + platform
    }

    static func notes(exportedAt: Date, origin: ConfigurationFile.Origin, settings: Int, terms: Int) -> [String] {
        [
            String(localized: "Configuration de Wispad.") + " " + originLine(origin, exportedAt: exportedAt) + ".",
            String(localized: "Contenu : \(settings) réglages (voix, relecture, écriture, raccourcis, sons, bulle, apparence) et \(terms) termes du dictionnaire."),
            String(localized: "Jamais inclus : les clés API, l'historique des dictées et l'audio. Les clés s'ajoutent sur chaque appareil."),
            String(localized: "Propres à chaque appareil, non inclus : le micro, l'ouverture à la connexion, les clés coupées et le modèle local."),
            String(localized: "Pour l'importer : Wispad › Réglages › Synchro › Importer, ou ouvre ce fichier avec Wispad."),
        ]
    }

    static func imported(settings: Int, terms: Int) -> String {
        let settingsText = settings == 1 ? String(localized: "1 réglage changé") : String(localized: "\(settings) réglages changés")
        let termsText = terms == 1 ? String(localized: "1 terme ajouté") : String(localized: "\(terms) termes ajoutés")
        return String(localized: "Configuration importée : \(settingsText), \(termsText).")
    }

    static func agentPrompt(origin: ConfigurationFile.Origin, exportedAt: Date, json: String) -> String {
        let fence = "```"
        return """
        \(String(localized: "Configure Wispad, l'app de dictée vocale, sur cet appareil avec ma configuration ci-dessous."))

        1. \(String(localized: "Installe Wispad s'il ne l'est pas : télécharge la dernière version sur https://github.com/samirmedani/wispad/releases/latest (Wispad.dmg pour macOS), puis place l'app dans Applications."))
        2. \(String(localized: "Enregistre la configuration ci-dessous, telle quelle, dans un fichier wispad-configuration.wispad."))
        3. \(String(localized: "Ouvre ce fichier avec Wispad (sur macOS : open -a Wispad wispad-configuration.wispad) et laisse-moi confirmer l'import dans la fenêtre qui s'ouvre."))
        4. \(String(localized: "Les clés API ne font pas partie de la configuration : demande-les-moi une par une et ajoute-les dans Wispad › Réglages › Moteurs. Ne les écris dans aucun fichier."))
        5. \(String(localized: "Vérifie avec moi les autorisations de Wispad (micro et accessibilité), puis fais une dictée d'essai."))

        \(originLine(origin, exportedAt: exportedAt)) :

        \(fence)json
        \(json)
        \(fence)
        """
    }
}
