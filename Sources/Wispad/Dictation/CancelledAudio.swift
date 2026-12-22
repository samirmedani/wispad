import Foundation
import Observation

/// Audio de la dernière dictée annulée, gardé cinq minutes : un appui de trop sur Échap n'efface plus ce qui vient d'être
/// dit. Un seul fichier, à part de ceux de l'historique. Il disparaît au bout du délai, à l'annulation suivante, à la
/// fermeture de Wispad, ou au lancement suivant après un plantage.
@MainActor
@Observable
final class CancelledAudio {
    struct Kept {
        let url: URL
        let duration: Double
    }

    private static let folder = "annulee"

    private(set) var kept: Kept?
    @ObservationIgnored private let lifetime: Double
    @ObservationIgnored private var expiry: Task<Void, Never>?

    init(lifetime: Double = 300) {
        self.lifetime = lifetime
    }

    /// Garde une copie de cet audio, à la place de la précédente. Une copie, instantanée sur le même disque : l'original peut
    /// encore être en route vers le fournisseur, et la dictée annulée l'efface elle-même.
    func keep(_ url: URL, duration: Double) {
        let directory = url.deletingLastPathComponent()
        forget(in: directory)
        let place = directory.appendingPathComponent(Self.folder, isDirectory: true)
        let copy = place.appendingPathComponent(UUID().uuidString).appendingPathExtension(url.pathExtension)
        do {
            try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: url, to: copy)
        } catch {
            return
        }
        kept = Kept(url: copy, duration: duration)
        expiry = Task { [weak self, lifetime] in
            // Horloge qui compte aussi la veille du Mac.
            try? await Task.sleep(for: .seconds(lifetime))
            if !Task.isCancelled { self?.forget(in: directory) }
        }
    }

    /// Sort cet audio, rangé avec ceux des autres dictées, pour reprendre la sienne.
    func take() -> Kept? {
        guard let kept else { return nil }
        let directory = kept.url.deletingLastPathComponent().deletingLastPathComponent()
        let url = directory.appendingPathComponent(kept.url.lastPathComponent)
        let moved = (try? FileManager.default.moveItem(at: kept.url, to: url)) != nil
        forget(in: directory)
        return moved ? Kept(url: url, duration: kept.duration) : nil
    }

    func forget(in directory: URL) {
        expiry?.cancel()
        expiry = nil
        kept = nil
        try? FileManager.default.removeItem(at: directory.appendingPathComponent(Self.folder, isDirectory: true))
    }
}
