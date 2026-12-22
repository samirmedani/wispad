import CryptoKit
import Foundation
import os

public typealias SyncHTTPTransport = @Sendable (URLRequest) async throws -> (Data, URLResponse)

public enum SyncTransportError: Error, Equatable, Sendable {
    case invalidConfiguration
    /// Refus du serveur, avec l'attente qu'il demande (`Retry-After`, en secondes) s'il en demande une.
    case http(Int, retryAfter: TimeInterval?)
    case ioFailure
    /// Dossier de synchronisation absent (disque retiré, partage réseau démonté) : jamais recréé par la synchro.
    case folderUnavailable
    /// Fichier présent mais resté dans le cloud : à redemander plus tard, jamais à prendre pour absent.
    case notDownloaded

    /// Lève l'erreur d'une réponse refusée. `missing` : un 404 dit seulement que rien n'est là. `written` : adresse où l'on
    /// vient d'écrire ; une redirection a mené ailleurs (page de connexion d'un portail), et rien n'y est rangé.
    static func check(_ response: URLResponse, missing: Bool = false, written: URL? = nil) throws {
        guard let http = response as? HTTPURLResponse else { throw SyncTransportError.ioFailure }
        if let written, let reached = http.url, reached.path != written.path { throw SyncTransportError.http(403, retryAfter: nil) }
        if (200...299).contains(http.statusCode) || missing && http.statusCode == 404 { return }
        throw SyncTransportError.http(http.statusCode, retryAfter: http.value(forHTTPHeaderField: "Retry-After").flatMap { delay($0) })
    }

    /// `Retry-After` : un nombre de secondes, ou une date.
    static func delay(_ header: String, now: Date = Date()) -> TimeInterval? {
        let value = header.trimmingCharacters(in: .whitespaces)
        if let seconds = TimeInterval(value) { return seconds.isFinite ? max(0, seconds) : nil }
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.timeZone = TimeZone(secondsFromGMT: 0)
        format.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        return format.date(from: value).map { max(0, $0.timeIntervalSince(now)) }
    }

    /// Attente demandée avec cette erreur, seulement là où elle a un sens : trop de demandes, ou service en pause.
    public static func requestedDelay(_ error: any Error) -> TimeInterval? {
        let cause = (error as? SyncInterrupted)?.underlying ?? error
        guard case SyncTransportError.http(let code, let delay)? = cause as? SyncTransportError, code == 429 || code == 503 else { return nil }
        return delay
    }
}

/// Un élément posé directement dans un dossier du coffre.
public struct SyncEntry: Equatable, Sendable {
    public var name: String
    public var isFolder: Bool

    public init(name: String, isFolder: Bool) {
        self.name = name
        self.isFolder = isFolder
    }
}

/// Interface minimale commune aux 3 connecteurs BYOS (Dossier synchronisé, Cloudflare R2 / S3, WebDAV).
public protocol SyncTransport: Sendable {
    /// Un seul niveau : aucune demande ne parcourt tout le coffre, un serveur y passerait son temps. Vide si le dossier
    /// n'existe pas. `after` : seule la suite de ce nom intéresse ; un stockage qui ne sait pas trier rend tout.
    func entries(in folder: String, after name: String?) async throws -> [SyncEntry]
    func get(path: String) async throws -> Data?
    func put(path: String, data: Data) async throws
    func delete(path: String) async throws
}

// MARK: - 1. Dossier synchronisé (iCloud Drive, OneDrive, Dropbox, Google Drive, Syncthing, NAS)

public struct FolderSyncTransport: SyncTransport {
    public let rootURL: URL
    private let queue = BlockingQueue(label: "wispad.sync.folder", qos: .utility)
    private let patience: TimeInterval

    /// - Parameter patience: attente d'une réponse. Un partage réseau dont le serveur a disparu peut faire attendre un appel
    ///   pour toujours : la synchro le dit et réessaiera, au lieu de rester « en cours ».
    public init(rootURL: URL, patience: TimeInterval = 60) {
        self.rootURL = rootURL
        self.patience = patience
    }

    private func run<Value: Sendable>(_ work: @escaping @Sendable () throws -> Value) async throws -> Value {
        do {
            return try await queue.run(within: patience, work)
        } catch is BlockingQueue.Overdue {
            throw SyncTransportError.folderUnavailable
        }
    }

    public func entries(in folder: String, after name: String?) async throws -> [SyncEntry] {
        let root = rootURL
        let directory = try resolvedURL(for: folder)
        return try await run {
            try Self.requireRoot(root)
            let fm = FileManager.default
            guard fm.fileExists(atPath: directory.path) else { return [] }
            return try fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isDirectoryKey]).compactMap { url in
                let name = url.lastPathComponent
                // Fichier évincé par iCloud Drive (`.000001.wsp.enc.icloud`) : il est là, son contenu reste à redescendre.
                if name.hasPrefix("."), name.hasSuffix(".icloud") {
                    return SyncEntry(name: String(name.dropFirst().dropLast(".icloud".count)), isFolder: false)
                }
                guard !name.hasPrefix(".") else { return nil }
                return SyncEntry(name: name, isFolder: (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true)
            }
        }
    }

    public func get(path: String) async throws -> Data? {
        let fileURL = try resolvedURL(for: path)
        let root = rootURL
        return try await run {
            let fm = FileManager.default
            guard !fm.fileExists(atPath: fileURL.path) else {
                do {
                    return try Data(contentsOf: fileURL)
                } catch let error as CocoaError where error.code == .fileReadNoPermission {
                    throw error
                } catch {
                    // Fichier « en ligne seulement » que le service du cloud n'a pas pu redescendre.
                    throw SyncTransportError.notDownloaded
                }
            }
            try Self.requireRoot(root)
            let evicted = fileURL.deletingLastPathComponent().appendingPathComponent(".\(fileURL.lastPathComponent).icloud")
            guard fm.fileExists(atPath: evicted.path) else { return nil }
            try? fm.startDownloadingUbiquitousItem(at: evicted)
            throw SyncTransportError.notDownloaded
        }
    }

    public func put(path: String, data: Data) async throws {
        let fileURL = try resolvedURL(for: path)
        let root = rootURL
        try await run {
            try Self.requireRoot(root)
            let fm = FileManager.default
            let dir = fileURL.deletingLastPathComponent()
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            let tmp = dir.appendingPathComponent(".tmp-\(UUID().uuidString)")
            fm.createFile(atPath: tmp.path, contents: nil, attributes: [.posixPermissions: 0o600])
            do {
                try data.write(to: tmp)
                try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: tmp.path)
                if fm.fileExists(atPath: fileURL.path) {
                    _ = try fm.replaceItemAt(fileURL, withItemAt: tmp)
                } else {
                    try fm.moveItem(at: tmp, to: fileURL)
                }
                try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
            } catch {
                try? fm.removeItem(at: tmp)
                throw error
            }
        }
    }

    public func delete(path: String) async throws {
        let fileURL = try resolvedURL(for: path)
        try await run {
            let fm = FileManager.default
            if fm.fileExists(atPath: fileURL.path) {
                try fm.removeItem(at: fileURL)
            }
        }
    }

    /// Le dossier choisi n'est jamais recréé ici, ni pris pour un coffre vide : absent (disque retiré, partage démonté), un
    /// coffre neuf prendrait sa place et les envois s'y perdraient.
    private static func requireRoot(_ root: URL) throws {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: root.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw SyncTransportError.folderUnavailable
        }
    }

    private func resolvedURL(for relativePath: String) throws -> URL {
        let segments = relativePath.split(separator: "/").map(String.init).filter { !$0.isEmpty && $0 != "." }
        guard !segments.isEmpty, !segments.contains("..") else { throw SyncTransportError.invalidConfiguration }
        return rootURL.appendingPathComponent(segments.joined(separator: "/"))
    }
}

// MARK: - 2. S3 compatible (Cloudflare R2, Backblaze B2, MinIO, AWS S3) avec AWS SigV4 pur Swift

public struct S3SyncTransport: SyncTransport {
    public let config: S3SyncConfig
    private let transport: SyncHTTPTransport

    public init(config: S3SyncConfig, transport: @escaping SyncHTTPTransport = defaultHTTP) {
        self.config = config
        self.transport = transport
    }

    public static func defaultHTTP(_ request: URLRequest) async throws -> (Data, URLResponse) {
        try await Network.session.data(for: request)
    }

    public func entries(in folder: String, after name: String?) async throws -> [SyncEntry] {
        let base = prefixed(folder) + "/"
        var entries: [SyncEntry] = []
        var continuationToken: String?
        var seenTokens: Set<String> = []
        repeat {
            var query = [("list-type", "2"), ("prefix", base), ("delimiter", "/")]
            if let token = continuationToken {
                query.append(("continuation-token", token))
            } else if let name {
                query.append(("start-after", base + name))
            }
            let request = try Self.signedRequest(method: "GET", config: config, objectKey: nil, queryItems: query, payload: Data())
            let (data, response) = try await transport(request)
            try SyncTransportError.check(response)
            let page = Self.parseListObjectsV2XML(data)
            for (paths, isFolder) in [(page.folders, true), (page.keys, false)] {
                for path in paths where path.hasPrefix(base) {
                    let name = path.dropFirst(base.count).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                    if !name.isEmpty { entries.append(SyncEntry(name: name, isFolder: isFolder)) }
                }
            }
            continuationToken = page.nextToken.flatMap { seenTokens.insert($0).inserted ? $0 : nil }
        } while continuationToken != nil
        return entries
    }

    public func get(path: String) async throws -> Data? {
        let request = try Self.signedRequest(method: "GET", config: config, objectKey: prefixed(path), queryItems: [], payload: Data())
        let (data, response) = try await transport(request)
        if let http = response as? HTTPURLResponse, http.statusCode == 404 { return nil }
        try SyncTransportError.check(response)
        return data
    }

    public func put(path: String, data: Data) async throws {
        let request = try Self.signedRequest(method: "PUT", config: config, objectKey: prefixed(path), queryItems: [], payload: data)
        let (_, response) = try await transport(request)
        try SyncTransportError.check(response, written: request.url)
    }

    public func delete(path: String) async throws {
        let request = try Self.signedRequest(method: "DELETE", config: config, objectKey: prefixed(path), queryItems: [], payload: Data())
        let (_, response) = try await transport(request)
        try SyncTransportError.check(response, missing: true)
    }

    private func prefixed(_ relativePath: String) -> String {
        let p = config.prefix.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        let r = relativePath.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        return p.isEmpty ? r : "\(p)/\(r)"
    }

    /// Signature AWS SigV4 (path-style `https://endpoint[/basePath]/bucket/key`) compatible Cloudflare R2, B2, MinIO, S3.
    public static func signedRequest(
        method: String,
        config: S3SyncConfig,
        objectKey: String?,
        queryItems: [(String, String)],
        payload: Data,
        date: Date = Date()
    ) throws -> URLRequest {
        let baseString = config.endpoint.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let baseURL = URL(string: baseString),
              let scheme = baseURL.scheme?.lowercased(),
              let rawHost = baseURL.host else {
            throw SyncTransportError.invalidConfiguration
        }
        let hostLower = rawHost.lowercased()
        let isDefaultPort = (scheme == "https" && baseURL.port == 443) || (scheme == "http" && baseURL.port == 80)
        let hostHeader: String
        if let port = baseURL.port, !isDefaultPort {
            hostHeader = "\(hostLower):\(port)"
        } else {
            hostHeader = hostLower
        }

        let bucket = config.bucket.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        let accessKey = config.accessKeyId.trimmingCharacters(in: .whitespacesAndNewlines)
        let secretKey = config.secretAccessKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !bucket.isEmpty, !accessKey.isEmpty, !secretKey.isEmpty else {
            throw SyncTransportError.invalidConfiguration
        }

        let basePathSegments = baseURL.path.split(separator: "/").map(String.init)
        let keySegments = (objectKey ?? "").split(separator: "/").map(String.init)
        let encodedPathSegments = (basePathSegments + [bucket] + keySegments).map(awsPercentEncode)
        let canonicalURI = "/" + encodedPathSegments.joined(separator: "/")

        let encodedQuery: [(String, String)] = queryItems.map { item in
            (awsPercentEncode(item.0), awsPercentEncode(item.1))
        }
        let sortedQuery = encodedQuery.sorted { lhs, rhs in
            lhs.0 == rhs.0 ? lhs.1 < rhs.1 : lhs.0 < rhs.0
        }
        let canonicalQuery = sortedQuery.map { "\($0.0)=\($0.1)" }.joined(separator: "&")

        var urlString = "\(scheme)://\(hostHeader)\(canonicalURI)"
        if !canonicalQuery.isEmpty { urlString += "?" + canonicalQuery }
        guard let finalURL = URL(string: urlString) else { throw SyncTransportError.invalidConfiguration }

        let amzDate = formatAmzDate(date)
        let dateStamp = String(amzDate.prefix(8))
        let trimmedRegion = config.region.trimmingCharacters(in: .whitespacesAndNewlines)
        let region = trimmedRegion.isEmpty ? "auto" : trimmedRegion
        let payloadHash = sha256Hex(payload)

        let canonicalHeaders = "host:\(hostHeader)\nx-amz-content-sha256:\(payloadHash)\nx-amz-date:\(amzDate)\n"
        let signedHeaders = "host;x-amz-content-sha256;x-amz-date"
        let canonicalRequest = [
            method,
            canonicalURI,
            canonicalQuery,
            canonicalHeaders,
            signedHeaders,
            payloadHash,
        ].joined(separator: "\n")

        let credentialScope = "\(dateStamp)/\(region)/s3/aws4_request"
        let stringToSign = [
            "AWS4-HMAC-SHA256",
            amzDate,
            credentialScope,
            sha256Hex(Data(canonicalRequest.utf8)),
        ].joined(separator: "\n")

        let kDate = hmacSHA256(key: Data("AWS4\(secretKey)".utf8), data: Data(dateStamp.utf8))
        let kRegion = hmacSHA256(key: kDate, data: Data(region.utf8))
        let kService = hmacSHA256(key: kRegion, data: Data("s3".utf8))
        let kSigning = hmacSHA256(key: kService, data: Data("aws4_request".utf8))
        let signature = hmacSHA256(key: kSigning, data: Data(stringToSign.utf8)).map { String(format: "%02x", $0) }.joined()

        let authorization = "AWS4-HMAC-SHA256 Credential=\(accessKey)/\(credentialScope), SignedHeaders=\(signedHeaders), Signature=\(signature)"

        var request = URLRequest(url: finalURL)
        request.httpMethod = method
        request.timeoutInterval = 20
        request.cachePolicy = Self.cachePolicy
        request.setValue(hostHeader, forHTTPHeaderField: "Host")
        request.setValue(payloadHash, forHTTPHeaderField: "x-amz-content-sha256")
        request.setValue(amzDate, forHTTPHeaderField: "x-amz-date")
        request.setValue(authorization, forHTTPHeaderField: "Authorization")
        if !payload.isEmpty {
            request.httpBody = payload
            request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        }
        return request
    }

    /// Le lot suivant est demandé avant d'exister : un « rien ici » gardé par un relais ou un CDN le cacherait ensuite.
    static let cachePolicy = URLRequest.CachePolicy.reloadIgnoringLocalAndRemoteCacheData

    public static func parseListObjectsV2XML(_ data: Data) -> (keys: [String], folders: [String], nextToken: String?) {
        let delegate = S3ListXMLDelegate()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.parse()
        return (delegate.keys, delegate.folders, delegate.isTruncated ? delegate.nextToken : nil)
    }

    /// Encodage strict RFC 3986 / AWS SigV4 (uniquement ASCII `A-Za-z0-9-_.~`, octets UTF-8 en hex majuscule).
    public static func awsPercentEncode(_ input: String) -> String {
        var out = ""
        out.reserveCapacity(input.utf8.count)
        for byte in input.utf8 {
            let isUnreserved = (byte >= 0x41 && byte <= 0x5A) // A-Z
                || (byte >= 0x61 && byte <= 0x7A) // a-z
                || (byte >= 0x30 && byte <= 0x39) // 0-9
                || byte == 0x2D // -
                || byte == 0x2E // .
                || byte == 0x5F // _
                || byte == 0x7E // ~
            if isUnreserved {
                out.append(Character(UnicodeScalar(byte)))
            } else {
                out.append(String(format: "%%%02X", byte))
            }
        }
        return out
    }

    private static func formatAmzDate(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(secondsFromGMT: 0)
        f.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        return f.string(from: date)
    }

    private static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private static func hmacSHA256(key: Data, data: Data) -> Data {
        let code = HMAC<SHA256>.authenticationCode(for: data, using: SymmetricKey(data: key))
        return Data(code)
    }
}

private final class S3ListXMLDelegate: NSObject, XMLParserDelegate {
    var keys: [String] = []
    var folders: [String] = []
    var isTruncated = false
    var nextToken: String?
    private var inFolder = false
    private var currentTag = ""
    private var buffer = ""

    private static func localName(_ elementName: String) -> String {
        if let idx = elementName.lastIndex(of: ":") {
            return String(elementName[elementName.index(after: idx)...])
        }
        return elementName
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        currentTag = Self.localName(elementName)
        if currentTag == "CommonPrefixes" { inFolder = true }
        buffer = ""
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        buffer.append(string)
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        let local = Self.localName(elementName)
        if local == "CommonPrefixes" { inFolder = false }
        if local == currentTag {
            let value = buffer.trimmingCharacters(in: .whitespacesAndNewlines)
            switch local {
            case "Key":
                if !value.isEmpty { keys.append(value) }
            // La réponse répète aussi le préfixe demandé, hors de cette balise.
            case "Prefix" where inFolder:
                if !value.isEmpty { folders.append(value) }
            case "IsTruncated":
                isTruncated = (value.lowercased() == "true")
            case "NextContinuationToken":
                if !value.isEmpty { nextToken = value }
            default:
                break
            }
        }
        currentTag = ""
        buffer = ""
    }
}

// MARK: - 3. WebDAV (Nextcloud, Synology NAS, Infomaniak kDrive, Koofr)

public struct WebDAVEntry: Equatable, Sendable {
    public var href: String
    public var isCollection: Bool

    public init(href: String, isCollection: Bool) {
        self.href = href
        self.isCollection = isCollection
    }
}

public struct WebDAVSyncTransport: SyncTransport {
    public let config: WebDAVSyncConfig
    private let transport: SyncHTTPTransport
    /// Dossiers déjà créés ou trouvés : demandés une fois, pas avant chaque envoi.
    private let knownFolders = OSAllocatedUnfairLock(initialState: Set<String>())

    private static let propfindBody = Data(
        """
        <?xml version="1.0" encoding="utf-8"?>
        <d:propfind xmlns:d="DAV:"><d:prop><d:resourcetype/></d:prop></d:propfind>
        """.utf8
    )

    public init(config: WebDAVSyncConfig, transport: @escaping SyncHTTPTransport = S3SyncTransport.defaultHTTP) {
        self.config = config
        self.transport = transport
    }

    public func entries(in folder: String, after name: String?) async throws -> [SyncEntry] {
        let url = try buildURL(for: folder, isDirectory: true)
        var request = authorizedRequest(url: url, method: "PROPFIND")
        request.setValue("1", forHTTPHeaderField: "Depth")
        request.setValue("application/xml; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.httpBody = Self.propfindBody
        let (data, response) = try await transport(request)
        if let http = response as? HTTPURLResponse, http.statusCode == 404 { return [] }
        try SyncTransportError.check(response)
        return Self.children(of: url, among: Self.parsePropfindEntries(data))
    }

    /// Une liste de profondeur 1 rend le dossier demandé puis ce qu'il contient. Un relais peut répondre avec d'autres
    /// chemins que ceux demandés : seuls le nom et le niveau comptent, jamais le début du chemin.
    static func children(of folder: URL, among entries: [WebDAVEntry]) -> [SyncEntry] {
        let paths = entries.map { entry in
            (URL(string: entry.href)?.path ?? entry.href.removingPercentEncoding ?? entry.href).split(separator: "/").map(String.init)
        }
        let top = paths.map(\.count).min() ?? 0
        let listsItself = paths.contains { $0.count == top && $0.last == folder.lastPathComponent }
        return zip(entries, paths).compactMap { entry, path in
            guard path.count == (listsItself ? top + 1 : top), let name = path.last else { return nil }
            return SyncEntry(name: name, isFolder: entry.isCollection)
        }
    }

    public func get(path: String) async throws -> Data? {
        let url = try buildURL(for: path, isDirectory: false)
        let request = authorizedRequest(url: url, method: "GET")
        let (data, response) = try await transport(request)
        if let http = response as? HTTPURLResponse, http.statusCode == 404 { return nil }
        try SyncTransportError.check(response)
        return data
    }

    public func put(path: String, data: Data) async throws {
        try await makeParents(of: path)
        do {
            try await upload(data, to: path)
        } catch SyncTransportError.http(let code, _) where code == 404 || code == 409 {
            // Dossier effacé depuis sa création.
            knownFolders.withLock { $0 = [] }
            try await makeParents(of: path)
            try await upload(data, to: path)
        }
    }

    private func upload(_ data: Data, to path: String) async throws {
        let url = try buildURL(for: path, isDirectory: false)
        var request = authorizedRequest(url: url, method: "PUT")
        request.httpBody = data
        request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        let (_, response) = try await transport(request)
        try SyncTransportError.check(response, written: url)
    }

    public func delete(path: String) async throws {
        let url = try buildURL(for: path, isDirectory: false)
        let request = authorizedRequest(url: url, method: "DELETE")
        let (_, response) = try await transport(request)
        try SyncTransportError.check(response, missing: true)
    }

    /// Crée le dossier de base lui-même s'il n'existe pas encore, puis chaque dossier au-dessus de ce fichier.
    private func makeParents(of path: String) async throws {
        let base = config.url.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !base.isEmpty else { throw SyncTransportError.invalidConfiguration }
        let segments: [Substring] = config.prefix.split(separator: "/") + path.split(separator: "/").dropLast()
        var folders = [base + "/"]
        for segment in segments { folders.append(folders[folders.count - 1] + S3SyncTransport.awsPercentEncode(String(segment)) + "/") }
        for folder in folders where !knownFolders.withLock({ $0.contains(folder) }) {
            try await mkcol(urlString: folder)
            knownFolders.withLock { _ = $0.insert(folder) }
        }
    }

    private func mkcol(urlString: String) async throws {
        guard let url = URL(string: urlString) else { throw SyncTransportError.invalidConfiguration }
        let request = authorizedRequest(url: url, method: "MKCOL")
        let (_, response) = try await transport(request)
        guard let http = response as? HTTPURLResponse else { throw SyncTransportError.ioFailure }
        // 201 créé, 200/204 OK, 405 déjà existant, 301 redirection dossier déjà existant
        if (200...299).contains(http.statusCode) || http.statusCode == 405 || http.statusCode == 301 { return }
        try SyncTransportError.check(response)
    }

    private func buildURL(for relativePath: String, isDirectory: Bool) throws -> URL {
        let base = config.url.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !base.isEmpty else { throw SyncTransportError.invalidConfiguration }
        let prefixSegments = config.prefix.split(separator: "/").map(String.init).filter { !$0.isEmpty }
        let relSegments = relativePath.split(separator: "/").map(String.init).filter { !$0.isEmpty }
        var full = base
        for seg in prefixSegments + relSegments {
            full += "/" + S3SyncTransport.awsPercentEncode(seg)
        }
        if isDirectory { full += "/" }
        guard let url = URL(string: full) else { throw SyncTransportError.invalidConfiguration }
        return url
    }

    private func authorizedRequest(url: URL, method: String) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = 20
        request.cachePolicy = S3SyncTransport.cachePolicy
        if !config.username.isEmpty || !config.password.isEmpty {
            let raw = Data("\(config.username):\(config.password)".utf8).base64EncodedString()
            request.setValue("Basic \(raw)", forHTTPHeaderField: "Authorization")
        }
        return request
    }

    public static func parsePropfindEntries(_ data: Data) -> [WebDAVEntry] {
        let delegate = WebDAVPropfindXMLDelegate()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.parse()
        return delegate.entries
    }
}

private final class WebDAVPropfindXMLDelegate: NSObject, XMLParserDelegate {
    var entries: [WebDAVEntry] = []
    private var inResponse = false
    private var inHref = false
    private var inResourceType = false
    private var currentHref = ""
    private var currentIsCollection = false

    private static func localName(_ elementName: String) -> String {
        if let idx = elementName.lastIndex(of: ":") {
            return String(elementName[elementName.index(after: idx)...]).lowercased()
        }
        return elementName.lowercased()
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        let local = Self.localName(elementName)
        switch local {
        case "response":
            inResponse = true
            currentHref = ""
            currentIsCollection = false
        case "href" where inResponse:
            inHref = true
            currentHref = ""
        case "resourcetype" where inResponse:
            inResourceType = true
        case "collection" where inResourceType:
            currentIsCollection = true
        default:
            break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if inHref { currentHref.append(string) }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        let local = Self.localName(elementName)
        switch local {
        case "href":
            inHref = false
        case "resourcetype":
            inResourceType = false
        case "response":
            let cleaned = currentHref.trimmingCharacters(in: .whitespacesAndNewlines)
            if !cleaned.isEmpty {
                entries.append(WebDAVEntry(href: cleaned, isCollection: currentIsCollection || cleaned.hasSuffix("/")))
            }
            inResponse = false
        default:
            break
        }
    }
}
