import Foundation
import WispadCore

/// Voix gardée sur ce Mac : un seul moteur, sans contrôle ni relais en ligne.
extension DictationCoordinator {
    /// Au-delà, le moteur ne répondra plus : le son est gardé dans l'historique. Large, car un Mac très occupé calcule
    /// lentement, et rien d'autre ne prendrait la suite.
    static func localLimit(seconds: Double) -> TimeInterval { 20 + seconds }

    /// Texte de cette dictée, écouté pendant qu'on parlait : à l'arrêt, il ne manque que les derniers mots. Sans session
    /// (dictée reprise, moteur interrompu), l'enregistrement est écouté en entier. nil : dictée annulée ou son gardé.
    func transcribeHere(_ job: FinishJob, speech: SpeechRequest, model: AppModel, began: Int) async -> HeardText? {
        let current = job.capture, clock = Date()
        var heard: String?, pauses: SpokenPauses?
        if !job.cancelled, let ending = current.requestFinalText() {
            let finish = await Self.value(of: ending, within: Self.localLimit(seconds: job.duration))?.finish
            (heard, pauses) = (finish?.text, finish?.pauses)
        }
        current.session?.cancel()
        if heard == nil, !job.cancelled, let url = job.url {
            Self.transcriptionLog.notice("voix de ce Mac interrompue → enregistrement écouté en entier")
            let listening = Task { @MainActor in
                try? await transcribeFile(url, speech: speech, seconds: job.duration, run: current.run)
            }
            job.cancelSideWork = { listening.cancel() }
            heard = await listening.value
        }
        guard !job.cancelled else {
            delete(job.url)
            return nil
        }
        guard let heard else {
            await keepUnheard(job, speech: speech, model: model, began: began)
            return nil
        }
        noteChoice(.local, .onThisMac, nil, Self.milliseconds(since: clock), job.duration, current.run)
        return transcript(from: heard, job: job, model: model, began: began).map { HeardText(text: $0, speech: speech, pauses: pauses) }
    }
}
