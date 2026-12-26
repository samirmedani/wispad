import Foundation
import LocalVoice
import WispadCore

/// Une dictée transcrite sur ce Mac, vue comme un flux en ligne : mêmes appels, sans réseau.
final class LocalVoiceSession: SpeechStreaming, @unchecked Sendable {
    /// Posés avant le premier paquet, comme pour un flux en ligne.
    var onPartial: (@Sendable (String) -> Void)?
    var onSettled: (@Sendable (String) -> Void)?
    private let transcriber: LocalTranscriber

    init(recognizer: any SpeechRecognizing, queue: DispatchQueue, language: String?, likelyLanguage: String?) {
        transcriber = LocalTranscriber(recognizer: recognizer, queue: queue, language: language, likelyLanguage: likelyLanguage)
        transcriber.onText = { [weak self] text, settled in
            self?.onPartial?(text)
            if settled { self?.onSettled?(text) }
        }
    }

    /// Rien à joindre : les paquets sont écoutés dès le premier.
    func start() async throws {}
    func send(_ data: Data) { transcriber.append(data) }

    func finish() async throws -> StreamFinish {
        StreamFinish(text: try await transcriber.finish(), endingFinalized: true, pauses: transcriber.pauses)
    }

    func cancel() { transcriber.cancel() }
}
