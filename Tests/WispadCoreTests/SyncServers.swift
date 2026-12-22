import Foundation
@testable import WispadCore

extension WispadSyncEngine {
    /// Un passage d'une app qui vient de se lancer : elle ne sait encore rien du coffre. Il est créé avant s'il n'existe pas.
    static func sync(store: HistoryStore, device: DeviceIdentity, key: SyncKey, transport: any SyncTransport,
                     settings: SyncSharedSettings? = nil) async throws -> SyncReport {
        try? await createVault(transport: transport, key: key)
        return try await SyncVault(key: key, transport: transport).sync(store: store, device: device, settings: settings)
    }
}

/// Heure d'un test, avancée à la main.
final class ManualClock: @unchecked Sendable {
    private let lock = NSLock()
    private var date = Date(timeIntervalSince1970: 1_800_000_000)
    var now: Date { lock.withLock { date } }
    func advance(minutes: Double) { lock.withLock { date += minutes * 60 } }
}

/// Stockage d'essai qui compte ce qu'on lui demande, et les lignes de liste qu'il doit rendre.
protocol CountedStorage: AnyObject, Sendable {
    /// « GET devices/a/000001.wsp.enc », dans l'ordre.
    var requests: [String] { get }
    var listedLines: Int { get }
    var transport: any SyncTransport { get }
    func forgetRequests()
    func seed(_ files: [String: Data]) throws
}

/// Faux serveur en mémoire, branché à la place du réseau.
class FakeServer: CountedStorage, @unchecked Sendable {
    enum Trouble {
        /// Reçu et rangé, mais la réponse n'arrive jamais.
        case lostAnswer
        /// Redirigé vers la page de connexion d'un portail.
        case portal
    }
    struct Reply {
        var log: String
        var status = 200
        var body = Data()
        var lines = 0
    }

    private let lock = NSLock()
    fileprivate var stored: [String: Data] = [:]
    fileprivate var folders: Set<String> = []
    private var log: [String] = []
    private var lines = 0
    private var trouble: ((URLRequest) -> Trouble?)?

    private let manifest: Data?

    /// - Parameter key: clé du coffre déjà créé dans ce stockage ; nil : stockage vide.
    init(key: SyncKey? = nil) {
        manifest = key.map { try! JSONEncoder().encode(SyncManifest(vaultId: $0.vaultID)) }
        seed([:])
    }

    var files: [String: Data] { lock.withLock { stored } }
    var requests: [String] { lock.withLock { log } }
    var listedLines: Int { lock.withLock { lines } }
    var transport: any SyncTransport { fatalError("à définir") }

    func forgetRequests() { lock.withLock { log = []; lines = 0 } }
    func trouble(_ match: ((URLRequest) -> Trouble?)?) { lock.withLock { trouble = match } }
    func seed(_ files: [String: Data]) {
        lock.withLock {
            stored = files
            if let manifest, stored[WispadSyncEngine.manifestPath] == nil { stored[WispadSyncEngine.manifestPath] = manifest }
            makeFolders()
        }
    }
    /// Efface un dossier et tout ce qu'il contient, comme quelqu'un le ferait à la main.
    func erase(_ folder: String) {
        lock.withLock {
            stored = stored.filter { !$0.key.hasPrefix(folder + "/") }
            folders = folders.filter { $0 != folder && !$0.hasPrefix(folder + "/") }
        }
    }

    func answer(_ request: URLRequest) async throws -> (Data, URLResponse) {
        try lock.withLock {
            let trouble = trouble?(request)
            if trouble == .portal {
                let login = HTTPURLResponse(url: URL(string: "https://portail.exemple.invalid/login")!, statusCode: 200, httpVersion: nil, headerFields: nil)!
                return (Data("<html>Connexion</html>".utf8), login)
            }
            let reply = handle(request)
            log.append(reply.log)
            lines += reply.lines
            if trouble == .lostAnswer { throw URLError(.timedOut) }
            return (reply.body, HTTPURLResponse(url: request.url!, statusCode: reply.status, httpVersion: nil, headerFields: nil)!)
        }
    }

    func handle(_ request: URLRequest) -> Reply { Reply(log: "?", status: 500) }

    fileprivate func makeFolders() {
        for path in stored.keys {
            let parts = path.split(separator: "/").dropLast()
            for count in 0...parts.count { folders.insert(parts.prefix(count).joined(separator: "/")) }
        }
    }

    /// Ce qui est posé directement dans `folder` : nom, et vrai pour un dossier.
    fileprivate func children(of folder: String) -> [(name: String, isFolder: Bool)] {
        let prefix = folder.isEmpty ? "" : folder + "/"
        let direct = { (path: String) in path.hasPrefix(prefix) && path != folder && !path.dropFirst(prefix.count).contains("/") }
        return folders.filter { !$0.isEmpty && direct($0) }.map { (String($0.dropFirst(prefix.count)), true) }
            + stored.keys.filter(direct).map { (String($0.dropFirst(prefix.count)), false) }
    }
}

final class FakeWebDAV: FakeServer, @unchecked Sendable {
    /// Chemin annoncé dans les listes : un relais devant le serveur peut en changer le début.
    var announcedRoot = "/dav/coffre"
    private lazy var shared = WebDAVSyncTransport(
        config: WebDAVSyncConfig(url: "https://nas.exemple.invalid/dav/coffre", username: "essai", password: "essai"),
        transport: { [unowned self] in try await answer($0) })
    override var transport: any SyncTransport { shared }

    override func handle(_ request: URLRequest) -> Reply {
        let path = request.url!.path.replacingOccurrences(of: "/dav/coffre", with: "").trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let parent = path.split(separator: "/").dropLast().joined(separator: "/")
        switch request.httpMethod {
        case "PROPFIND":
            guard request.value(forHTTPHeaderField: "Depth") == "1" else { return Reply(log: "LIST tout", status: 403, lines: stored.count) }
            guard folders.contains(path) else { return Reply(log: "LIST \(path)", status: 404) }
            let children = children(of: path)
            let rows = ([(path, true)] + children.map { (path.isEmpty ? $0.name : "\(path)/\($0.name)", $0.isFolder) }).map { row, isFolder in
                "<D:response><D:href>\(announcedRoot)/\(row)\(isFolder ? "/" : "")</D:href><D:propstat><D:prop><D:resourcetype>"
                    + (isFolder ? "<D:collection/>" : "") + "</D:resourcetype></D:prop></D:propstat></D:response>"
            }
            return Reply(log: "LIST \(path)", status: 207, body: Data("<D:multistatus xmlns:D=\"DAV:\">\(rows.joined())</D:multistatus>".utf8),
                         lines: rows.count)
        case "GET":
            return Reply(log: "GET \(path)", status: stored[path] == nil ? 404 : 200, body: stored[path] ?? Data())
        case "PUT":
            guard folders.contains(parent) else { return Reply(log: "PUT \(path)", status: 409) }
            stored[path] = request.httpBody
            return Reply(log: "PUT \(path)", status: 201)
        case "MKCOL":
            guard folders.insert(path).inserted else { return Reply(log: "MKCOL \(path)", status: 405) }
            return Reply(log: "MKCOL \(path)", status: 201)
        default:
            return Reply(log: "\(request.httpMethod ?? "") \(path)", status: 405)
        }
    }
}

final class FakeS3: FakeServer, @unchecked Sendable {
    private lazy var shared = S3SyncTransport(
        config: S3SyncConfig(endpoint: "https://s3.exemple.invalid", bucket: "seau", prefix: "coffre", accessKeyId: "essai", secretAccessKey: "essai"),
        transport: { [unowned self] in try await answer($0) })
    override var transport: any SyncTransport { shared }

    override func handle(_ request: URLRequest) -> Reply {
        let key = request.url!.path.replacingOccurrences(of: "/seau", with: "").trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let path = key.replacingOccurrences(of: "coffre/", with: "")
        guard key.isEmpty else {
            if request.httpMethod == "PUT" { stored[path] = request.httpBody; makeFolders(); return Reply(log: "PUT \(path)") }
            return Reply(log: "GET \(path)", status: stored[path] == nil ? 404 : 200, body: stored[path] ?? Data())
        }
        let query = Dictionary(uniqueKeysWithValues: URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!.queryItems!.map { ($0.name, $0.value ?? "") })
        let prefix = query["prefix"] ?? ""
        guard query["delimiter"] == "/", prefix.hasSuffix("/") else { return Reply(log: "LIST tout", lines: stored.count) }
        let folder = String(prefix.dropLast()).replacingOccurrences(of: "coffre/", with: "")
        let start = query["continuation-token"] ?? query["start-after"] ?? ""
        let rows = children(of: folder).map { (key: prefix + $0.name + ($0.isFolder ? "/" : ""), isFolder: $0.isFolder) }
            .filter { $0.key > start }.sorted { $0.key < $1.key }
        let page = rows.prefix(1_000)
        let xml = page.map { $0.isFolder ? "<CommonPrefixes><Prefix>\($0.key)</Prefix></CommonPrefixes>" : "<Contents><Key>\($0.key)</Key></Contents>" }
        return Reply(log: "LIST \(folder)", body: Data("""
            <ListBucketResult><Name>seau</Name><Prefix>\(prefix)</Prefix><IsTruncated>\(rows.count > page.count)</IsTruncated>\
            <NextContinuationToken>\(page.last?.key ?? "")</NextContinuationToken>\(xml.joined())</ListBucketResult>
            """.utf8), lines: page.count)
    }
}

/// Vrai dossier local, dont les demandes sont comptées.
final class CountedFolder: CountedStorage, SyncTransport, @unchecked Sendable {
    let root: URL
    private let folder: FolderSyncTransport
    private let lock = NSLock()
    private var log: [String] = []
    private var lines = 0

    init(key: SyncKey) throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("wispad-coffre-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        folder = FolderSyncTransport(rootURL: root)
        try seed([WispadSyncEngine.manifestPath: JSONEncoder().encode(SyncManifest(vaultId: key.vaultID))])
    }
    deinit { try? FileManager.default.removeItem(at: root) }

    var requests: [String] { lock.withLock { log } }
    var listedLines: Int { lock.withLock { lines } }
    var transport: any SyncTransport { self }
    func forgetRequests() { lock.withLock { log = []; lines = 0 } }
    func seed(_ files: [String: Data]) throws {
        for (path, data) in files {
            let url = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url)
        }
    }

    private func note(_ request: String, lines: Int = 0) { lock.withLock { log.append(request); self.lines += lines } }

    func entries(in path: String, after name: String?) async throws -> [SyncEntry] {
        let entries = try await folder.entries(in: path, after: name)
        note("LIST \(path)", lines: entries.count)
        return entries
    }
    func get(path: String) async throws -> Data? { note("GET \(path)"); return try await folder.get(path: path) }
    func put(path: String, data: Data) async throws { note("PUT \(path)"); try await folder.put(path: path, data: data) }
    func delete(path: String) async throws { note("DELETE \(path)"); try await folder.delete(path: path) }
}
