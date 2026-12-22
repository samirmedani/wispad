import Foundation
import os
@testable import WispadCore

/// Services de correction simulés : chaque hôte répond selon son scénario. Aucun réseau, aucune vraie clé.
final class CleanupServiceStub: Sendable {
    struct Script: Sendable {
        var status = 200
        var headers: [String: String] = [:]
        var lines: [String] = []
        /// Temps avant l'en-tête, puis entre deux lignes.
        var delay = 0.0
        var gap = 0.0
        /// Le service ne ferme pas la connexion après sa dernière ligne.
        var staysOpen = false
    }

    struct Call: Sendable {
        var host: String
        var body: Data
        var authorization: String?
        var headers: [String: String]

        var json: [String: Any] { (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:] }
    }

    private let scripts: OSAllocatedUnfairLock<[String: [Script]]>
    private let recorded = OSAllocatedUnfairLock<[Call]>(initialState: [])

    /// `scripts` : par hôte, une réponse par appel ; la dernière sert pour les suivants.
    init(_ scripts: [String: [Script]]) { self.scripts = OSAllocatedUnfairLock(initialState: scripts) }

    var calls: [Call] { recorded.withLock { $0 } }
    func calls(_ host: String) -> [Call] { calls.filter { $0.host == host } }

    var transport: TextCleaner.StreamTransport {
        { request in
            let host = request.url?.host ?? ""
            self.recorded.withLock {
                $0.append(Call(host: host, body: request.httpBody ?? Data(),
                               authorization: request.value(forHTTPHeaderField: "Authorization"),
                               headers: request.allHTTPHeaderFields ?? [:]))
            }
            let script = self.scripts.withLock { all -> Script? in
                guard let list = all[host], let first = list.first else { return nil }
                if list.count > 1 { all[host]?.removeFirst() }
                return first
            }
            guard let script else { throw URLError(.cannotConnectToHost) }
            if script.delay > 0 { try await Task.sleep(for: .seconds(script.delay)) }
            let response = HTTPURLResponse(url: request.url!, statusCode: script.status, httpVersion: nil, headerFields: script.headers)!
            return (Self.stream(script), response)
        }
    }

    private static func stream(_ script: Script) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                for line in script.lines {
                    if script.gap > 0 { try? await Task.sleep(for: .seconds(script.gap)) }
                    continuation.yield(line)
                }
                if script.staysOpen { try? await Task.sleep(for: .seconds(60)) }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    // MARK: - Lignes d'un flux

    static let deepSeek = "api.deepseek.com", openAI = "api.openai.com", anthropic = "api.anthropic.com"

    static func line(_ object: [String: Any]) -> String {
        "data: " + String(decoding: try! JSONSerialization.data(withJSONObject: object), as: UTF8.self)
    }

    /// Réponse au format OpenAI, mot par mot. `stop` nil : la connexion se coupe avant la raison de fin.
    static func chat(_ text: String, stop: String? = "stop", words: Int? = nil) -> [String] {
        let pieces = text.split(separator: " ", omittingEmptySubsequences: false).enumerated().map { $0.offset == 0 ? String($0.element) : " " + $0.element }
        var lines = pieces.prefix(words ?? pieces.count).map { line(["choices": [["delta": ["content": $0]]]]) }
        if let stop {
            lines.append(line(["choices": [["delta": [:], "finish_reason": stop]]]))
            lines.append(line(["choices": [], "usage": ["prompt_tokens": 100, "completion_tokens": pieces.count]]))
            lines.append("data: [DONE]")
        }
        return lines
    }

    /// Réponse au format Messages d'Anthropic. `stop` nil : la connexion se coupe avant la raison de fin.
    static func messages(_ text: String, stop: String? = "end_turn") -> [String] {
        var lines = [
            "event: message_start",
            line(["type": "message_start", "message": ["usage": ["input_tokens": 100, "output_tokens": 1]]]),
            line(["type": "content_block_delta", "index": 0, "delta": ["type": "text_delta", "text": text]])
        ]
        if let stop {
            lines.append(line(["type": "message_delta", "delta": ["stop_reason": stop], "usage": ["output_tokens": 12]]))
            lines.append(line(["type": "message_stop"]))
        }
        return lines
    }

    // MARK: - Demande

    /// Deux clés fabriquées : DeepSeek d'abord, OpenAI en relais. `choice` : un autre premier service.
    static func speech(choice: CleanupChoice = .automatic, relay: CleanupChoice = .automatic) -> SpeechRequest {
        SpeechRequest(
            provider: .xai, liveModel: "fixture", fileModel: "fixture", apiKey: "", language: .french, keyterms: [], prompt: "",
            cleanupKey: "fixture-ds", fallbackKey: "fixture-openai",
            cleanupChoice: choice, chosenCleanupKey: "fixture-choice", cleanupRelay: relay, relayCleanupKey: "fixture-relay"
        )
    }

    func clean(_ transcript: String, speech: SpeechRequest = CleanupServiceStub.speech(), enabled: Bool = true) async -> CleanupOutcome {
        await TextCleaner.clean(transcript: transcript, request: CorrectionRequest(transcript: transcript, language: .french),
                                speech: speech, enabled: enabled, transport: nil, streamTransport: transport)
    }
}
