import CryptoKit
import Foundation

/// Dossier des modèles téléchargés. Un fichier n'y porte son nom définitif qu'une fois entier et vérifié.
public struct VoiceModelStore: Sendable {
    public let directory: URL

    public init(directory: URL) { self.directory = directory }

    public func url(of model: VoiceModel) -> URL { directory.appendingPathComponent(model.file) }

    func partialURL(of model: VoiceModel) -> URL { directory.appendingPathComponent(model.file + ".part") }

    public func isReady(_ model: VoiceModel) -> Bool { Self.size(of: url(of: model)) == model.bytes }

    /// Octets déjà reçus d'un téléchargement interrompu.
    public func received(_ model: VoiceModel) -> Int64 {
        isReady(model) ? model.bytes : min(Self.size(of: partialURL(of: model)) ?? 0, model.bytes)
    }

    public func remove(_ model: VoiceModel) {
        try? FileManager.default.removeItem(at: url(of: model))
        try? FileManager.default.removeItem(at: partialURL(of: model))
    }

    /// Le fichier prêt est-il encore celui qu'on a vérifié ? À demander quand le moteur refuse de l'ouvrir.
    public func isIntact(_ model: VoiceModel) async throws -> Bool {
        try await Self.digest(of: url(of: model)) == model.sha256
    }

    // MARK: - Carte graphique

    /// macOS et le moteur pour lesquels la carte graphique est déjà prête : `VoiceRuntime.prepareGraphics` a tourné.
    private var graphicsMark: URL { directory.appendingPathComponent("carte-graphique") }
    private static let graphicsVersion = "\(ProcessInfo.processInfo.operatingSystemVersionString), \(VoiceRuntime.libraryVersion)"

    public var graphicsAreReady: Bool { (try? String(contentsOf: graphicsMark, encoding: .utf8)) == Self.graphicsVersion }

    public func noteGraphicsReady() {
        try? prepare()
        try? Data(Self.graphicsVersion.utf8).write(to: graphicsMark, options: .atomic)
    }

    // MARK: - Fichiers

    func prepare() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        // Un modèle se retélécharge : inutile de grossir les sauvegardes Time Machine.
        var folder = directory
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? folder.setResourceValues(values)
    }

    func seal(_ model: VoiceModel) throws -> URL {
        let final = url(of: model)
        try? FileManager.default.removeItem(at: final)
        try FileManager.default.moveItem(at: partialURL(of: model), to: final)
        return final
    }

    static func size(of url: URL) -> Int64? {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? Int64
    }

    /// Place libre que macOS peut donner, fichiers effaçables compris.
    public static func freeSpace(at url: URL) -> Int64? {
        try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage
    }

    static func digest(of url: URL) async throws -> String {
        try await Task.detached(priority: .utility) {
            let file = try FileHandle(forReadingFrom: url)
            defer { try? file.close() }
            var hash = SHA256()
            while try autoreleasepool(invoking: {
                try Task.checkCancellation()
                guard let block = try file.read(upToCount: 4 << 20), !block.isEmpty else { return false }
                hash.update(data: block)
                return true
            }) {}
            return hash.finalize().map { String(format: "%02x", $0) }.joined()
        }.value
    }
}
