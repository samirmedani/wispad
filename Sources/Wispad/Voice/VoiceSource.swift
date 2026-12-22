import Foundation
import LocalVoice
import WispadCore

/// Où la voix devient du texte.
enum VoiceSource: String, Codable, CaseIterable {
    /// Sur ce Mac : ni clé ni connexion, la voix n'en sort pas.
    case mac
    /// Chez un fournisseur, avec la clé de la personne.
    case online
}

/// Ce qui manque au moteur de voix pour dicter.
enum VoiceObstacle: Equatable {
    /// Le modèle arrive : `share` entre 0 et 1.
    case arriving(share: Double)
    case stopped(VoiceModelDownloadError)
    /// Aucune clé pour les fournisseurs en ligne.
    case noKey

    /// Rien à faire : le modèle finit d'arriver tout seul.
    var solvesItself: Bool {
        switch self {
        case .arriving: return true
        case .stopped(let error): return error.solvesItself
        case .noKey: return false
        }
    }

    var title: String {
        switch self {
        case .arriving(let share):
            return share > 0 ? String(localized: "La voix s'installe : \(share.formatted(.percent.precision(.fractionLength(0))))")
                : String(localized: "La voix s'installe")
        case .stopped: return String(localized: "La voix n'a pas pu s'installer")
        case .noKey: return String(localized: "Aucune clé pour dicter en ligne")
        }
    }
}

extension VoiceModelDownloadError {
    /// Un nouvel essai viendra seul : il n'y a rien à faire d'autre qu'attendre.
    var solvesItself: Bool {
        switch self {
        case .interrupted, .metered, .unavailable: return true
        case .notEnoughSpace, .corrupted, .disk: return false
        }
    }
}

/// Ce qui empêche une dictée de partir.
struct VoiceProblem: Equatable {
    var outcome: DictationOutcome
    var message: String
    /// Rien à régler : la bulle le dit, et ça s'arrange tout seul.
    var solvesItself = false
}

extension AppModel {
    /// Le moteur local suit les réglages : appelé au lancement et à chaque choix. Jamais par `init`, qui ne télécharge rien.
    func followVoice() {
        voice.follow(enabled: needsLocalVoice, choice: VoiceModel.named(settings.voiceModelChoice), urgent: settings.voiceSource == .mac)
        // Modèle arrivé juste avant que Wispad se ferme : il s'ouvre une première fois, et la voix change de place.
        if settings.voiceMovesHere { voice.prepare() }
    }

    /// Ce Mac transcrit : d'habitude, en secours, ou dès que son modèle sera là.
    var needsLocalVoice: Bool { chosenVoiceSource == .mac || settings.voiceRelay == AppSettings.voiceRelayMac }

    /// Ce que la personne a choisi. Pendant que le modèle arrive, ses dictées passent encore en ligne.
    var chosenVoiceSource: VoiceSource { settings.voiceMovesHere ? .mac : settings.voiceSource }

    /// Une dictée écoutée sur ce Mac pendant qu'on parle ; nil si le modèle n'est plus là.
    func localSession(for speech: SpeechRequest) -> (any SpeechStreaming)? {
        voice.session(language: speech.language.isoCode, likely: Self.likelyLanguage)
    }

    /// Un enregistrement entier, chez le fournisseur ou sur ce Mac.
    func transcribe(_ url: URL, speech: SpeechRequest) async throws -> String {
        guard speech.isLocal else { return try await dependencies.transcribe(url, speech) }
        let sound = try await BlockingQueue.run(label: "wispad.audio-lecture") { try WAVStream.pcm(of: url) }
        return try await voice.transcribe(pcm: sound, language: speech.language.isoCode, likely: Self.likelyLanguage)
    }

    /// La langue de la personne, quand elle n'en a choisi aucune : trois mots ne suffisent pas à la deviner.
    static func likelyLanguage(_ preferred: [String] = Locale.preferredLanguages) -> String? {
        preferred.lazy.map { String($0.prefix(2)).lowercased() }.first(where: VoiceModel.languages.contains)
    }

    private static var likelyLanguage: String? { likelyLanguage() }

    /// Passer sur ce Mac n'interrompt rien : tant que le modèle n'est pas là et qu'une clé permet de dicter, la voix
    /// continue en ligne.
    func chooseVoiceSource(_ source: VoiceSource) {
        guard chosenVoiceSource != source else { return }
        settings.voiceOfferAnswered = true
        settings.voiceMovesHere = source == .mac && voice.active == nil && apiKey() != nil
        if !settings.voiceMovesHere { settings.voiceSource = source }
        // Le modèle est déjà là : autant qu'il serve quand la connexion manque.
        if source == .online, voice.active != nil, settings.voiceRelay.isEmpty { settings.voiceRelay = AppSettings.voiceRelayMac }
        saveSettings()
        followVoice()
    }

    /// Le modèle est arrivé et s'ouvre sur ce Mac : la voix change de place d'elle-même, et la bulle le dit.
    func finishVoiceMove() {
        guard settings.voiceMovesHere, let model = voice.active, voice.proven == model else { return }
        settings.voiceMovesHere = false
        settings.voiceSource = .mac
        saveSettings()
        followVoice()
        coordinator.announce(String(localized: "Ta voix reste maintenant sur ce Mac."), relay: false)
    }

    /// Proposé une fois à qui dictait déjà en ligne quand la voix a pu rester ici.
    var offersVoiceHere: Bool {
        VoiceModel.runsWell && !settings.voiceOfferAnswered && chosenVoiceSource == .online && voice.installed.isEmpty
    }

    func declineVoiceHere() {
        settings.voiceOfferAnswered = true
        saveSettings()
    }

    /// Le modèle conseillé reste « automatique » : il suivra les prochaines versions de Wispad.
    func chooseVoiceModel(_ choice: VoiceModel) {
        let id = choice == .recommended() ? "" : choice.id
        if settings.voiceModelChoice != id {
            settings.voiceModelChoice = id
            saveSettings()
        }
        followVoice()
    }

    /// Modèle demandé, qu'il soit déjà là ou en chemin.
    var chosenVoiceModel: VoiceModel { VoiceModel.named(settings.voiceModelChoice) ?? .recommended() }

    /// nil : on peut dicter.
    var voiceObstacle: VoiceObstacle? {
        switch settings.voiceSource {
        case .online: return hasAnyKey() ? nil : .noKey
        case .mac: return localVoiceObstacle
        }
    }

    private var localVoiceObstacle: VoiceObstacle? {
        guard voice.active == nil else { return nil }
        switch voice.activity {
        case .idle: return .arriving(share: 0)
        case .downloading(let model, let received): return .arriving(share: min(1, Double(received) / Double(model.bytes)))
        case .checking: return .arriving(share: 1)
        case .stopped(_, let error): return .stopped(error)
        }
    }

    /// Le modèle manque : jamais remplacé par un service en ligne, la voix devait rester ici.
    var localVoiceProblem: VoiceProblem? {
        localVoiceObstacle.map { VoiceProblem(outcome: .voiceUnavailable, message: $0.title, solvesItself: $0.solvesItself) }
    }
}

extension SpeechRequest {
    /// Qui écoute, en clair : « xAI », ou « ce Mac ».
    var listener: String { isLocal ? String(localized: "ce Mac") : provider.displayName }
}
