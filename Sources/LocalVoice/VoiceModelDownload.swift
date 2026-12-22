import Foundation

public enum VoiceModelDownloadError: Error, Equatable, Sendable {
    /// Octets qui manquent sur le disque.
    case notEnoughSpace(Int64)
    /// Réseau absent ou trop instable : ce qui est reçu est gardé, la suite reprendra de là.
    case interrupted
    /// Réseau à données limitées (partage de connexion, mode données réduites) : le modèle attend mieux.
    case metered
    /// Aucune adresse ne donne le fichier (dernier code HTTP reçu).
    case unavailable(Int)
    /// Le fichier reçu n'est pas celui attendu, deux fois de suite.
    case corrupted
    case disk
}

/// Télécharge un modèle, reprend où il en était après une coupure, et ne le livre qu'une fois son empreinte vérifiée.
public struct VoiceModelDownload: Sendable {
    /// Place laissée libre sur le disque en plus du modèle.
    static let spareSpace: Int64 = 1_000_000_000

    let store: VoiceModelStore
    let configuration: @Sendable () -> URLSessionConfiguration
    var delays: [Duration] = [.seconds(1), .seconds(2), .seconds(5), .seconds(10), .seconds(20)]
    var freeSpace: @Sendable (URL) -> Int64? = { VoiceModelStore.freeSpace(at: $0) }

    /// - Parameter configuration: réglages réseau de l'app (cache, cookies, réseaux autorisés).
    public init(store: VoiceModelStore, configuration: @escaping @Sendable () -> URLSessionConfiguration) {
        self.store = store
        self.configuration = configuration
    }

    /// - Parameter progress: octets reçus, hors du fil principal. Le dernier appel, au total, précède la vérification.
    public func run(_ model: VoiceModel, progress: @escaping @Sendable (Int64) -> Void) async throws -> URL {
        if store.isReady(model) { return store.url(of: model) }
        do { try store.prepare() } catch { throw VoiceModelDownloadError.disk }
        let partial = store.partialURL(of: model)
        var source = 0, failures = 0, refusals = 0, wrongFiles = 0
        while true {
            try Task.checkCancellation()
            let have = VoiceModelStore.size(of: partial) ?? 0
            if have >= model.bytes {
                progress(model.bytes)
                if have == model.bytes, try await VoiceModelStore.digest(of: partial) == model.sha256 {
                    do { return try store.seal(model) } catch { throw VoiceModelDownloadError.disk }
                }
                try? FileManager.default.removeItem(at: partial)
                wrongFiles += 1
                source += 1
                guard wrongFiles < 2 else { throw VoiceModelDownloadError.corrupted }
                continue
            }
            if let free = freeSpace(store.directory), free < model.bytes - have + Self.spareSpace {
                throw VoiceModelDownloadError.notEnoughSpace(model.bytes - have + Self.spareSpace - free)
            }
            let address = model.sources[source % model.sources.count]
            switch await VoiceModelFetch.run(address, model: model, into: partial, from: have, configuration: configuration(),
                                             progress: progress) {
            case .ended:
                continue
            case .cancelled:
                throw CancellationError()
            case .metered:
                throw VoiceModelDownloadError.metered
            case .disk:
                throw VoiceModelDownloadError.disk
            case .refused(let status):
                refusals += 1
                source += 1
                guard refusals < 2 * model.sources.count else { throw VoiceModelDownloadError.unavailable(status) }
                try await Task.sleep(for: delays[0])
            case .cut(let received):
                // Un réseau capricieux qui avance quand même n'est pas un échec.
                failures = received > 0 ? 0 : failures + 1
                guard failures < delays.count else { throw VoiceModelDownloadError.interrupted }
                if failures > 1 { source += 1 }
                try await Task.sleep(for: delays[failures])
            }
        }
    }
}

/// Une seule requête, écrite sur le disque à mesure qu'elle arrive.
private final class VoiceModelFetch: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    enum End: Sendable {
        case ended
        case cut(received: Int64)
        case metered
        case refused(Int)
        case disk
        case cancelled
    }

    private let model: VoiceModel
    private let file: FileHandle
    private let progress: @Sendable (Int64) -> Void
    private var written: Int64
    private var received: Int64 = 0
    private var outcome: End?
    private var lastReport = Date.distantPast
    private var done: CheckedContinuation<End, Never>?

    static func run(_ address: URL, model: VoiceModel, into partial: URL, from offset: Int64, configuration: URLSessionConfiguration,
                    progress: @escaping @Sendable (Int64) -> Void) async -> End {
        if offset == 0 { FileManager.default.createFile(atPath: partial.path, contents: nil) }
        guard let file = try? FileHandle(forWritingTo: partial), (try? file.seekToEnd()) != nil else { return .disk }
        let fetch = VoiceModelFetch(model: model, file: file, offset: offset, progress: progress)
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 24 * 3600
        // Une seule file, en série : tout l'état de la requête y vit.
        let session = URLSession(configuration: configuration, delegate: fetch, delegateQueue: nil)
        var request = URLRequest(url: address)
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        if offset > 0 { request.setValue("bytes=\(offset)-", forHTTPHeaderField: "Range") }
        let task = session.dataTask(with: request)
        let end = await withTaskCancellationHandler {
            await withCheckedContinuation { done in
                session.delegateQueue.addOperation {
                    fetch.done = done
                    task.resume()
                }
            }
        } onCancel: {
            task.cancel()
        }
        session.invalidateAndCancel()
        return Task.isCancelled ? .cancelled : end
    }

    private init(model: VoiceModel, file: FileHandle, offset: Int64, progress: @escaping @Sendable (Int64) -> Void) {
        self.model = model
        self.file = file
        self.progress = progress
        written = offset
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        let http = response as? HTTPURLResponse
        let status = http?.statusCode ?? 0
        switch status {
        case 206 where Self.startOfRange(http) == written:
            completionHandler(.allow)
        case 200:
            // Reprise ignorée : le fichier arrive depuis le début.
            if written > 0 {
                guard (try? file.truncate(atOffset: 0)) != nil else {
                    outcome = .disk
                    return completionHandler(.cancel)
                }
                written = 0
            }
            guard response.expectedContentLength < 0 || response.expectedContentLength == model.bytes else {
                outcome = .refused(status)
                return completionHandler(.cancel)
            }
            completionHandler(.allow)
        default:
            // 416 ou reprise décalée : ce qu'on avait ne correspond à rien, on repart de zéro.
            if status == 416 || status == 206 { try? file.truncate(atOffset: 0) }
            outcome = .refused(status)
            completionHandler(.cancel)
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard outcome == nil else { return }
        guard written + Int64(data.count) <= model.bytes else {
            outcome = .refused(200)
            try? file.truncate(atOffset: 0)
            return dataTask.cancel()
        }
        do {
            try file.write(contentsOf: data)
        } catch {
            outcome = .disk
            return dataTask.cancel()
        }
        written += Int64(data.count)
        received += Int64(data.count)
        let now = Date()
        guard now.timeIntervalSince(lastReport) >= 0.1 else { return }
        lastReport = now
        progress(written)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        try? file.close()
        done?.resume(returning: outcome ?? Self.end(of: error, complete: written == model.bytes, received: received))
        done = nil
    }

    static func end(of error: Error?, complete: Bool, received: Int64) -> End {
        if error == nil, complete { return .ended }
        return (error as? URLError)?.networkUnavailableReason == nil ? .cut(received: received) : .metered
    }

    /// « bytes 100-999/1000 » → 100.
    private static func startOfRange(_ response: HTTPURLResponse?) -> Int64? {
        guard let value = response?.value(forHTTPHeaderField: "Content-Range"), value.hasPrefix("bytes ") else { return nil }
        return value.dropFirst(6).split(separator: "-").first.flatMap { Int64($0) }
    }
}
