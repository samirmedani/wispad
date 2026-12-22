import Foundation

/// Seule porte de Wispad vers le réseau : rien de ce qui passe ne touche le disque, ni requête (elle porte une clé), ni
/// réponse (elle porte le texte dicté), ni cookie.
///
/// `URLSession.shared` et la configuration par défaut gardent les deux, en clair, dans le dossier Caches de l'app :
/// `scripts/check.sh` les refuse.
public enum Network {
    public static let session = URLSession(configuration: configuration())

    public static func configuration() -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.waitsForConnectivity = false
        return configuration
    }

    /// Au lancement, avant toute requête : le cache partagé de macOS n'écrit plus rien, et celui que des versions
    /// antérieures ont rempli (clés et textes en clair, jusqu'à la 0.9.11) est effacé.
    /// - Returns: le nombre d'éléments effacés.
    @discardableResult
    public static func forgetTraces(bundleIDs: [String], library: URL? = nil) -> Int {
        URLCache.shared = URLCache(memoryCapacity: 0, diskCapacity: 0)
        let files = FileManager.default
        guard let library = library ?? files.urls(for: .libraryDirectory, in: .userDomainMask).first else { return 0 }
        var removed = 0
        for id in bundleIDs where !id.isEmpty {
            let caches = library.appendingPathComponent("Caches/\(id)")
            let storages = library.appendingPathComponent("HTTPStorages")
            let traces = ["Cache.db", "Cache.db-wal", "Cache.db-shm", "fsCachedData"].map { caches.appendingPathComponent($0) }
                + [storages.appendingPathComponent("\(id).binarycookies")]
            for trace in traces where (try? files.removeItem(at: trace)) != nil { removed += 1 }
        }
        return removed
    }
}
