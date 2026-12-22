import Foundation

// Logique de l'accueil : quelle étape, quand elle est réussie, que faire en cas de problème. Aucune dépendance au système
// ni texte d'interface : l'app lit macOS, appelle ces fonctions et affiche le résultat.

/// Étapes de l'accueil, dans l'ordre. On dicte dans la fenêtre de Wispad avant de rien accorder d'autre que le micro.
public enum OnboardingStep: String, CaseIterable, Codable, Sendable {
    case welcome
    case microphone
    /// Clé du fournisseur, seulement quand la voix est transcrite en ligne.
    case key
    case trial
    /// Le raccourci et le texte dans toutes les apps.
    case everywhere
    case finish

    /// L'étape se vérifie ; Bienvenue et Fin se passent toujours.
    public var isChecked: Bool { self != .welcome && self != .finish }

    /// « Plus tard » est proposé. Sans clé, aucune dictée en ligne ne peut partir.
    public var allowsLater: Bool {
        switch self {
        case .microphone, .trial, .everywhere: return true
        case .welcome, .key, .finish: return false
        }
    }
}

public enum OnboardingStatus: Equatable, Sendable {
    case todo
    case inProgress
    case succeeded
    case failed(OnboardingIssue)

    public var isSucceeded: Bool { self == .succeeded }

    public var issue: OnboardingIssue? {
        if case .failed(let issue) = self { return issue }
        return nil
    }
}

/// Problème précis d'une étape ; l'app en tire le message et la marche à suivre.
public enum OnboardingIssue: Equatable, Sendable {
    /// Le micro est refusé dans Réglages Système.
    case microphoneDenied
    /// Aucun périphérique d'entrée audio.
    case noInputDevice
    /// Le micro n'a pas pu s'ouvrir pour le test.
    case microphoneUnavailable
    /// Micro ouvert, mais aucune voix entendue.
    case silence
    /// Clé du fournisseur de voix vérifiée sans succès.
    case key(KeyCheck)
    /// Essai de dictée raté, avec sa cause.
    case trial(TrialFailure)
}

public enum OnboardingFlow {
    public static func path(needsKey: Bool) -> [OnboardingStep] {
        OnboardingStep.allCases.filter { needsKey || $0 != .key }
    }

    public static func next(after step: OnboardingStep, needsKey: Bool) -> OnboardingStep? {
        neighbor(of: step, by: 1, needsKey: needsKey)
    }

    public static func previous(before step: OnboardingStep, needsKey: Bool) -> OnboardingStep? {
        neighbor(of: step, by: -1, needsKey: needsKey)
    }

    /// L'étape de la clé garde ses voisines même quand elle n'est plus sur le chemin (voix repassée sur le Mac).
    private static func neighbor(of step: OnboardingStep, by offset: Int, needsKey: Bool) -> OnboardingStep? {
        let path = path(needsKey: needsKey || step == .key)
        guard let index = path.firstIndex(of: step), path.indices.contains(index + offset) else { return nil }
        return path[index + offset]
    }

    /// Étape où reprendre après une relance de l'app. Une valeur absente ou inconnue repart du début ; la fin n'est jamais
    /// reprise.
    public static func resumeStep(saved: String?) -> OnboardingStep {
        guard let saved, let step = OnboardingStep(rawValue: saved), step != .finish else { return .welcome }
        return step
    }
}

// MARK: - Autorisations

/// Autorisations macOS dont Wispad parle.
public enum PermissionKind: String, CaseIterable, Sendable {
    /// Ouvrir le micro pendant une dictée.
    case microphone
    /// Reconnaître le raccourci, trouver le champ et y coller le texte, dans les autres apps.
    case control
    /// Jamais demandée : seulement à rétablir quand une ancienne version l'a demandée et qu'elle a été refusée.
    case inputMonitoring

    /// Ancre du panneau de Réglages Système (Confidentialité et sécurité).
    public var settingsAnchor: String {
        switch self {
        case .microphone: return "Privacy_Microphone"
        case .control: return "Privacy_Accessibility"
        case .inputMonitoring: return "Privacy_ListenEvent"
        }
    }
}

public enum PermissionState: Equatable, Sendable {
    /// Jamais demandée par cette session.
    case notRequested
    /// Demandée : on attend la réponse.
    case waiting
    /// Refus explicite, à réactiver dans Réglages Système.
    case denied
    case granted

    /// Micro : réponse de macOS (accordé, refusé ou restreint, pas encore demandé).
    public static func microphone(granted: Bool, denied: Bool, requested: Bool) -> PermissionState {
        if granted { return .granted }
        if denied { return .denied }
        return requested ? .waiting : .notRequested
    }
}

/// Où en est Wispad dans les autres apps.
public enum ReachState: Equatable, Sendable {
    /// Rien n'a encore été demandé.
    case ask
    /// Réglages Système est ouvert : on attend.
    case waiting
    /// Seules quelques apps ont été choisies.
    case someApps
    /// L'accès est là : il reste à voir la touche arriver.
    case pressKey
    /// L'accès est là, mais macOS retient les touches (Surveillance de l'entrée).
    case deaf
    case done

    /// `reaches` : l'écoute du clavier reçoit ou devrait recevoir les frappes ; `pressed` : elle a reçu le raccourci.
    public static func of(_ permissions: KeyboardPermissions, reaches: Bool, pressed: Bool, requested: Bool) -> ReachState {
        switch permissions.access {
        case .none: return requested ? .waiting : .ask
        case .someApps: return .someApps
        case .everywhere: return !reaches ? .deaf : pressed ? .done : .pressKey
        }
    }
}

// MARK: - Micro

/// Niveau d'un paquet audio, en décibels pleine échelle (dBFS).
public enum SignalLevel {
    public static let silence = -100.0

    /// Niveau RMS d'échantillons flottants (-1…1).
    public static func decibels(samples: UnsafeBufferPointer<Float>) -> Double {
        guard !samples.isEmpty else { return silence }
        var sum = 0.0
        for sample in samples { sum += Double(sample) * Double(sample) }
        return decibels(rms: (sum / Double(samples.count)).squareRoot())
    }

    public static func decibels(rms: Double) -> Double {
        guard rms > 0, rms.isFinite else { return silence }
        return max(silence, 20 * log10(rms))
    }

    /// Force à l'écran (0…1) : -60 dBFS en bas, -10 dBFS en haut.
    public static func meterFraction(_ decibels: Double) -> Double {
        min(1, max(0, (decibels + 60) / 50))
    }
}

/// Détecte une vraie voix dans le flux du micro : plus forte que le bruit de fond, assez longtemps pour ne pas
/// être un clic ou un souffle. Rien n'est enregistré : seuls des niveaux arrivent ici.
public struct VoiceDetector: Equatable, Sendable {
    /// Voix cumulée exigée.
    public static let requiredVoiceSeconds = 0.6
    /// En dessous, c'est du silence quelle que soit la pièce.
    public static let minimumVoiceLevel = -48.0
    /// La voix dépasse le bruit de fond d'au moins cet écart.
    public static let marginOverNoise = 10.0
    /// Le bruit de fond remonte lentement (un ventilateur qui démarre), mais redescend aussitôt.
    public static let noiseRisePerSecond = 3.0

    public private(set) var noiseFloor: Double?
    public private(set) var voicedSeconds = 0.0
    public private(set) var heardSeconds = 0.0
    public private(set) var lastLevel = SignalLevel.silence

    public init() {}

    public var detected: Bool { voicedSeconds >= Self.requiredVoiceSeconds }

    /// Avancement vers la détection (0…1), pour l'affichage.
    public var progress: Double { min(1, voicedSeconds / Self.requiredVoiceSeconds) }

    public mutating func add(level: Double, seconds: Double) {
        guard seconds > 0, level.isFinite else { return }
        lastLevel = level
        heardSeconds += seconds
        let floor = noiseFloor ?? level
        if level >= max(Self.minimumVoiceLevel, floor + Self.marginOverNoise) {
            voicedSeconds += seconds
        }
        noiseFloor = level < floor ? level : min(level, floor + Self.noiseRisePerSecond * seconds)
    }
}

public enum MicrophoneCheck {
    /// Après ce temps d'écoute sans voix, on explique quoi vérifier (l'écoute continue).
    public static let silenceTimeout = 12.0

    /// `listening` : secondes écoulées depuis l'ouverture du test, à l'horloge ; `meterStarted` : l'ouverture du micro
    /// a rendu la main. Un micro qui ne livre aucun son (aucun paquet, donc aucune seconde entendue) ou dont
    /// l'ouverture ne rend jamais la main finit aussi en problème expliqué, au lieu d'attendre une voix sans fin.
    public static func status(permission: PermissionState, hasInputDevice: Bool, meterFailed: Bool, detector: VoiceDetector,
                              listening: Double = 0, meterStarted: Bool = true) -> OnboardingStatus {
        if detector.detected { return .succeeded }
        switch permission {
        case .notRequested: return .todo
        case .waiting: return .inProgress
        case .denied: return .failed(.microphoneDenied)
        case .granted: break
        }
        if !hasInputDevice { return .failed(.noInputDevice) }
        if meterFailed { return .failed(.microphoneUnavailable) }
        if max(detector.heardSeconds, listening) >= silenceTimeout {
            // Un paquet reçu prouve que le micro s'est ouvert, même avant que son ouverture soit notée.
            return .failed(meterStarted || detector.heardSeconds > 0 ? .silence : .microphoneUnavailable)
        }
        return detector.heardSeconds > 0 ? .inProgress : .todo
    }
}

/// Micro choisi par l'utilisateur, s'il est toujours branché ; sinon celui du système (nil).
public enum InputDeviceChoice {
    public static func effectiveUID(saved: String?, available: [String]) -> String? {
        guard let saved, available.contains(saved) else { return nil }
        return saved
    }
}

// MARK: - Clé

/// Résultat de la vérification d'une clé auprès de son fournisseur.
public enum KeyCheck: Equatable, Sendable {
    case missing
    case verifying
    case valid
    /// Refusée par le fournisseur (HTTP 400, 401 ou 403).
    case rejected(Int)
    /// Réponse inattendue : la clé n'est ni confirmée ni refusée.
    case unverified(Int)
    /// Pas de réponse (réseau).
    case offline
    /// Valide, mais impossible à enregistrer.
    case notSaved

    public static func from(httpStatus: Int) -> KeyCheck {
        switch httpStatus {
        case 200: return .valid
        // xAI répond 400 à une clé fausse (« Incorrect API key provided ») ; la vérification, une simple lecture de la
        // liste des modèles sans paramètre, ne peut être refusée que pour sa clé. 403 : clé reconnue mais refusée.
        case 400, 401, 403: return .rejected(httpStatus)
        default: return .unverified(httpStatus)
        }
    }
}

public enum ProviderCheck {
    /// Réussie seulement avec une clé de voix confirmée par le fournisseur. La correction est facultative.
    public static func status(voice: KeyCheck) -> OnboardingStatus {
        switch voice {
        case .missing: return .todo
        case .verifying: return .inProgress
        case .valid: return .succeeded
        case .rejected, .unverified, .offline, .notSaved: return .failed(.key(voice))
        }
    }
}

// MARK: - Touche

public enum FunctionKey {
    /// Réglage macOS « Touche fn/🌐 » (`AppleFnUsageType` : 0 = ne rien faire). Il n'intéresse que le raccourci fn
    /// et seulement s'il lance autre chose (emojis, source de saisie, dictée Apple).
    public static func settingMatters(shortcutIsFn: Bool, usage: Int?) -> Bool {
        guard shortcutIsFn, let usage else { return false }
        return usage != 0
    }
}

// MARK: - Essai

/// Cause d'un essai de dictée raté.
public enum TrialFailure: String, Equatable, Sendable {
    case microphone
    case key
    case network
    /// Le fournisseur a refusé ou n'a pas répondu (clé, quota).
    case provider
    /// Le moteur de ce Mac n'a pas pu transcrire.
    case voice
    case noSpeech
    case paste
    case cancelled
    case storage
    /// Le raccourci a été reçu, mais aucune écoute ne s'est ouverte.
    case notStarted
    /// L'écoute ne s'ouvre pas, ou la dictée ne se termine pas, dans le délai maximal.
    case timeout
}

/// Où la voix devient du texte pendant l'essai.
public enum VoiceRoute: Equatable, Sendable {
    case mac, online
    /// En ligne, sans connexion.
    case disconnected
}

public enum TrialCheck {
    /// Après une dictée collée, le texte doit apparaître dans le champ d'essai dans ce délai.
    public static let pasteGrace = 2.0
    /// Après un geste de dictée reçu pendant l'essai, l'écoute doit commencer dans ce délai.
    public static let startGrace = 4.0
    /// Ouverture du micro ou fin de la dictée (transcription, correction, collage) : au-delà, l'essai est raté.
    /// L'écoute elle-même n'a pas de limite : on peut parler aussi longtemps qu'on veut.
    public static let stallLimit = 45.0

    public static func failure(for outcome: DictationOutcome, route: VoiceRoute) -> TrialFailure? {
        switch outcome {
        case .inserted, .pasteSent, .pending: return nil
        case .microphoneDenied, .captureFailed: return .microphone
        case .keyUnavailable: return .key
        case .voiceUnavailable: return .voice
        case .transcriptionFailed, .commandFailed:
            switch route {
            case .mac: return .voice
            case .online: return .provider
            case .disconnected: return .network
            }
        case .noSpeech: return .noSpeech
        case .noTarget, .copied, .refusedSecure, .insertionFailed: return .paste
        case .cancelled: return .cancelled
        case .historyFailed: return .storage
        }
    }

    /// `outcome` : issue de la dernière dictée commencée pendant l'essai ; `textArrived` : le champ d'essai a reçu
    /// du texte depuis ; `waited` : secondes depuis cette issue. `stalled` : secondes passées à ouvrir le micro ou à
    /// terminer la dictée (0 pendant l'écoute) ; `sincePress` : secondes depuis un geste de dictée reçu pendant
    /// l'essai et resté sans écoute ni issue. Aucune attente n'est infinie : chacune a son délai maximal.
    public static func status(dictating: Bool, outcome: DictationOutcome?, route: VoiceRoute, textArrived: Bool, waited: Double,
                              stalled: Double = 0, sincePress: Double? = nil) -> OnboardingStatus {
        if dictating {
            return stalled >= stallLimit ? .failed(.trial(route == .disconnected ? .network : .timeout)) : .inProgress
        }
        // Du texte tapé à la main ne prouve rien : seule une dictée terminée compte.
        guard let outcome else {
            guard let sincePress else { return .todo }
            return sincePress >= startGrace ? .failed(.trial(.notStarted)) : .inProgress
        }
        if let failure = failure(for: outcome, route: route) { return .failed(.trial(failure)) }
        if textArrived { return .succeeded }
        return waited >= pasteGrace ? .failed(.trial(.paste)) : .inProgress
    }
}
