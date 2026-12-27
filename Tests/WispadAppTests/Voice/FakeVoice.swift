import Foundation
@testable import LocalVoice
@testable import WispadApp

/// Moteur de voix sans modèle ni réseau : des fichiers creux de la bonne taille, et un texte écrit d'avance.
enum FakeVoice {
    final class Recognizer: ClosableRecognizer, @unchecked Sendable {
        let text: @Sendable () -> String
        /// Cet essai rate-t-il ?
        let fails: @Sendable () -> Bool
        init(_ text: @escaping @Sendable () -> String, fails: @escaping @Sendable () -> Bool = { false }) {
            self.text = text
            self.fails = fails
        }
        func warmUp() {}
        func close() {}
        func transcribe(_ samples: [Float], language: String?, isCancelled: @escaping @Sendable () -> Bool) throws -> Heard {
            if fails() { throw VoiceRuntimeError.failed("essai") }
            return Heard(text: samples.isEmpty ? "" : text())
        }
    }

    static func host(_ text: @autoclosure @escaping @Sendable () -> String = "Bonjour.", refuses: @escaping @Sendable (URL) -> Bool = { _ in false },
                     fails: @escaping @Sendable () -> Bool = { false }, graphics: @escaping @Sendable () -> Void = {}) -> VoiceModelHost {
        VoiceModelHost(queue: DispatchQueue(label: "tests.voix"), graphics: graphics) { url in
            if refuses(url) { throw VoiceRuntimeError.unusableModel("essai") }
            return Recognizer(text, fails: fails)
        }
    }

    /// Un fichier creux : prêt pour le dossier, sans prendre de place.
    @discardableResult
    static func install(_ model: VoiceModel, in folder: URL) throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent(model.file)
        FileManager.default.createFile(atPath: url.path, contents: nil)
        let file = try FileHandle(forWritingTo: url)
        try file.truncate(atOffset: UInt64(model.bytes))
        try file.close()
        return url
    }

    /// `ready` : modèles déjà là. `received` : où s'arrête le téléchargement du suivant ; nil : il n'avance pas.
    @MainActor
    static func engine(in folder: URL, ready: [VoiceModel] = [], received: Int64? = nil, error: VoiceModelDownloadError? = nil,
                       memory: UInt64 = 34_000_000_000, text: @autoclosure @escaping @Sendable () -> String = "Bonjour.",
                       fails: @escaping @Sendable () -> Bool = { false }) -> VoiceEngine {
        for model in ready { _ = try? install(model, in: folder) }
        return VoiceEngine(directory: folder, host: host(text(), fails: fails), memory: memory, freeSpace: { _ in 200_000_000_000 }, retryDelays: [.seconds(600)]) { _, _, progress in
            if let received { progress(received) }
            if let error { throw error }
            try await Task.sleep(for: .seconds(600))
            throw CancellationError()
        }
    }
}
