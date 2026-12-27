import Foundation

/// Réglages d'un test. Donné par un chemin, leur fichier va dans le dossier temporaire, que macOS vide seul ; donné par un
/// simple nom, il restait pour toujours dans les préférences du Mac, même effacé (17 500 fichiers, 26 décembre 2026).
enum TestPreferences {
    static func suite(_ name: String) -> String {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("wispad-reglages-de-test", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appendingPathComponent("\(name)-\(UUID().uuidString)").path
    }
}
