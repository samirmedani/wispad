import Foundation

extension DictationRecord {
    /// Recherche dans l'historique : le texte collé, ce qui a été entendu (transcription, autre écoute) et l'app. Une
    /// dictée dont la correction est partie à côté se retrouve ainsi par les mots vraiment dits. Sans tenir compte des
    /// majuscules ni des accents : « cafe » trouve « café ».
    public func matches(search needle: String) -> Bool {
        Self.contains(finalText, needle) || Self.contains(rawText, needle)
            || alternativeText.map { Self.contains($0, needle) } == true
            || targetApp.map { Self.contains($0, needle) } == true
    }

    private static func contains(_ text: String, _ needle: String) -> Bool {
        text.range(of: needle, options: [.caseInsensitive, .diacriticInsensitive]) != nil
    }
}
