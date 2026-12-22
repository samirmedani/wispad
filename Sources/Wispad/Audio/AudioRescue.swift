import Foundation
import WispadCore

/// Dernier recours : un appel à CoreAudio n'a jamais rendu la main et plus aucun micro ne s'ouvre dans ce processus.
/// Seule une relance le débloque : Wispad la fait lui-même, en arrière-plan, au lieu de la laisser deviner.
enum AudioRescue {
    static let defaultsKey = "wispad.audio.rescuedAt"
    /// Au plus une relance par quart d'heure : si la panne vient de macOS, Wispad ne tourne pas en boucle.
    static let interval: TimeInterval = 15 * 60

    static func isNeeded(stuckCalls: Int, last: Date?, now: Date = Date()) -> Bool {
        guard stuckCalls > 0 else { return false }
        return last.map { now.timeIntervalSince($0) > interval } ?? true
    }

    /// Dans l'app seulement : jamais dans un test ni un aperçu.
    static func isNeededNow(defaults: UserDefaults = .standard) -> Bool {
        guard Bundle.main.bundleIdentifier == AppIdentity.bundleID else { return false }
        return isNeeded(stuckCalls: MicrophoneLine.stuck, last: defaults.object(forKey: defaultsKey) as? Date)
    }

    @MainActor
    static func relaunch(defaults: UserDefaults = .standard) {
        defaults.set(Date(), forKey: defaultsKey)
        guard UpdateTools.relaunch(Bundle.main.bundleURL, arguments: ["--background"]) else { return }
        Task { @MainActor in
            await UpdateTools.quitForRelaunch()
            UpdateTools.forceQuit()
        }
    }
}
