import Foundation

/// Un modèle de transcription qui tourne sur le Mac : rien à configurer, aucune clé, aucun son envoyé.
///
/// Cohere Transcribe 2.0 (Apache 2.0), converti pour transcribe.cpp (MIT). Mesuré le 22 décembre 2026 sur
/// 120 enregistrements publics en français (docs/BANC-VOIX.md), Mac M1 Pro : 4,4 % de mots faux pour la version rapide,
/// 2,6 % pour la précise. La compression Q4 fait aussi bien que Q5 et Q8 sur ces mêmes enregistrements.
public struct VoiceModel: Identifiable, Hashable, Sendable {
    public let id: String
    public let file: String
    public let bytes: Int64
    public let sha256: String
    /// Adresses du même fichier, essayées dans l'ordre. Révision figée : le contenu ne peut pas changer sans prévenir.
    public let sources: [URL]
    /// Mémoire du Mac à partir de laquelle ce modèle est conseillé.
    public let comfortableMemory: UInt64

    /// Rapide : prêt en moins d'une minute sur une connexion courante.
    public static let fast = VoiceModel(
        id: "cohere-2-nano",
        file: "cohere-transcribe-2.0-nano-Q4_K_M.gguf",
        bytes: 334_728_224,
        sha256: "96685bb54510d43e6cd7c729d02931a232466721cc4de3cec5d5d4f3438bcf81",
        repository: "cohere-transcribe-2.0-nano-gguf",
        revision: "e964315c3683c5c767418452ccce0819f455ac11",
        comfortableMemory: 0
    )

    /// Précis : quatre fois plus gros, quatre erreurs sur dix en moins.
    public static let precise = VoiceModel(
        id: "cohere-2",
        file: "cohere-transcribe-2.0-Q4_K_M.gguf",
        bytes: 1_404_711_296,
        sha256: "27ce7f9d9a69bf00353e8d69a17a4a79f070fad993a3e836ab76514589da8890",
        repository: "cohere-transcribe-2.0-gguf",
        revision: "c5ee570b152bafdede71a08da15a10526d889209",
        comfortableMemory: 15_000_000_000
    )

    public static let all: [VoiceModel] = [.fast, .precise]

    public static func named(_ id: String) -> VoiceModel? { all.first { $0.id == id } }

    /// Le meilleur modèle que ce Mac fait tourner sans gêner les autres apps.
    public static func recommended(memory: UInt64 = ProcessInfo.processInfo.physicalMemory) -> VoiceModel {
        memory >= precise.comfortableMemory ? .precise : .fast
    }

    /// Langues que ces modèles savent écrire (codes ISO 639-1).
    public static let languages = ["fr", "en", "de", "es", "it", "pt", "nl", "pl", "el", "ar", "zh", "ja", "ko", "vi"]

    /// Sous cette durée, la langue se devine mal : on donne celle de la personne.
    public static let languageGuessSeconds = 4.0

    /// Un Mac à puce Apple transcrit bien plus vite qu'on ne parle. Sur un Mac Intel, sans carte graphique adaptée, le
    /// texte arriverait après plusieurs secondes : le moteur en ligne y reste le meilleur choix.
    public static var runsWell: Bool {
        #if arch(arm64)
        return true
        #else
        return false
        #endif
    }

    private init(id: String, file: String, bytes: Int64, sha256: String, repository: String, revision: String,
                 comfortableMemory: UInt64) {
        self.init(
            id: id, file: file, bytes: bytes, sha256: sha256,
            sources: [
                URL(string: "https://huggingface.co/handy-computer/\(repository)/resolve/\(revision)/\(file)")!,
                URL(string: "https://github.com/samirmedani/wispad/releases/download/modeles-1/\(file)")!
            ],
            comfortableMemory: comfortableMemory
        )
    }

    init(id: String, file: String, bytes: Int64, sha256: String, sources: [URL], comfortableMemory: UInt64) {
        self.id = id
        self.file = file
        self.bytes = bytes
        self.sha256 = sha256
        self.sources = sources
        self.comfortableMemory = comfortableMemory
    }
}
