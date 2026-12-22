import Foundation

/// Place d'un segment dans l'audio envoyé, en secondes.
public struct SpeechSpan: Equatable, Sendable {
    /// Absent quand le serveur ne donne pas de durée : seule la fin est sûre.
    public var start: Double?
    public var end: Double

    public init(start: Double?, end: Double) {
        self.start = start
        self.end = end
    }
}

public enum XAIEvent: Equatable, Sendable {
    case created
    /// `span` : seulement si le serveur a donné le début et la durée du segment.
    case partial(text: String, isFinal: Bool, speechFinal: Bool, span: SpeechSpan?)
    case done(text: String)
    case error(String)
    case other
}

public enum OpenAITranscriptEvent: Equatable, Sendable {
    case delta(String)
    case completed(String)
    case error(String)
    case other
}

public enum TranscriptEventParser {
    public static func parseXAI(_ object: [String: Any]) -> XAIEvent {
        let type = object["type"] as? String ?? ""
        switch type {
        case "transcript.created":
            return .created
        case "transcript.partial":
            let start = seconds(object["start"])
            let duration = seconds(object["duration"])
            let span = start.flatMap { start in duration.map { SpeechSpan(start: $0 > 0 ? start : nil, end: start + $0) } }
            return .partial(
                text: object["text"] as? String ?? "",
                isFinal: object["is_final"] as? Bool ?? false,
                speechFinal: object["speech_final"] as? Bool ?? false,
                span: span
            )
        case "transcript.done":
            return .done(text: object["text"] as? String ?? "")
        case "error":
            return .error(object["message"] as? String ?? "Erreur de transcription")
        default:
            return .other
        }
    }

    private static func seconds(_ value: Any?) -> Double? {
        let number: Double?
        switch value {
        case let value as Double: number = value
        case let value as Int: number = Double(value)
        case let value as NSNumber: number = value.doubleValue
        default: number = nil
        }
        guard let number, number.isFinite else { return nil }
        return number
    }

    public static func parseOpenAI(_ object: [String: Any]) -> OpenAITranscriptEvent {
        let type = object["type"] as? String ?? ""
        switch type {
        case "conversation.item.input_audio_transcription.delta":
            return .delta(object["delta"] as? String ?? "")
        case "conversation.item.input_audio_transcription.completed":
            return .completed(object["transcript"] as? String ?? "")
        case "error":
            if let nested = object["error"] as? [String: Any] {
                return .error(nested["message"] as? String ?? "Erreur de transcription")
            }
            return .error(object["message"] as? String ?? "Erreur de transcription")
        default:
            return .other
        }
    }
}
