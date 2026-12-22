import Foundation
import os

/// Identité de l'app, en un seul endroit : identifiant, dossier de données, base et journaux.
enum AppIdentity {
    static let bundleID = "com.yatofix.wispad"
    /// « Wispad Dev », la version Debug (project.yml) : elle s'ouvre à côté de l'app installée.
    static let developmentBundleID = "com.yatofix.wispad.dev"
    /// Identifiants d'anciens prototypes : seules leurs traces sont encore effacées.
    static let formerBundleIDs = ["app.wispad.Wispad", "com.whispad.app"]
    static let displayName = "Wispad"
    /// Dossier dans ~/Library/Application Support.
    static let supportFolderName = supportFolderName(for: Bundle.main.bundleIdentifier)
    static let databaseName = "wispad.sqlite"

    /// Un essai de développement ne lit ni ne change jamais l'historique et les clés de l'app de tous les jours.
    static func supportFolderName(for bundleID: String?) -> String {
        bundleID == developmentBundleID ? "Wispad Dev" : "Wispad"
    }
}

extension Logger {
    /// Journal système de Wispad pour une catégorie. Jamais de texte dicté, de contexte ni de clé.
    static func wispad(_ category: String) -> Logger {
        Logger(subsystem: AppIdentity.bundleID, category: category)
    }
}

enum AppPaths {
    static func supportDirectory() throws -> URL {
        let root = try FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        let url = root.appendingPathComponent(AppIdentity.supportFolderName, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: url.appendingPathComponent("Audio", isDirectory: true), withIntermediateDirectories: true)
        return url
    }
}
