@testable import WispadCore

/// La consigne réellement envoyée au modèle, formats et accord compris.
func sentPrompt(_ language: DictationLanguage = .french, _ change: (inout CorrectionRequest) -> Void = { _ in }) -> String {
    var request = CorrectionRequest(transcript: "x", language: language)
    change(&request)
    return CorrectionPrompt.system(for: request)
}
