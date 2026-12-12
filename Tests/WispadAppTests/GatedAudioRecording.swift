@testable import WispadApp
import WispadCore

/// Micro fictif dont le test décide quand le démarrage peut se terminer.
protocol GatedAudioRecording: AudioRecording {
    var startGate: AsyncResult<Void>? { get set }
    var onStarting: (@Sendable () -> Void)? { get set }
}

extension GatedAudioRecording {
    @MainActor
    func holdStart(for coordinator: DictationCoordinator) -> (entered: AsyncResult<Void>, release: AsyncResult<Void>) {
        // En CI, le fil principal partagé peut mettre plus de 4 s à reprendre le test après le signal.
        // On laisse au geste la minute du test. Le démarrage bloqué a son propre test de délai.
        coordinator.audioStartLimit = 60
        let entered = AsyncResult<Void>()
        let release = AsyncResult<Void>()
        startGate = release
        onStarting = { entered.resolve(.success(())) }
        return (entered, release)
    }
}
