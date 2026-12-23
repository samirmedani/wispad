import Foundation
import LocalVoice
import os
import WispadCore

struct AppSettings: Codable, Equatable {
    /// Où la voix devient du texte. Une nouvelle installation l'écrit sur ce Mac (`firstInstall`) ; des réglages
    /// enregistrés avant la 1.0 gardent leur fournisseur.
    var voiceSource: VoiceSource = .online
    /// La voix passera sur ce Mac dès que son modèle sera là ; jusque-là, les dictées continuent en ligne.
    var voiceMovesHere = false
    /// Ce Mac a déjà été choisi ou refusé pour la voix. Une nouvelle installation le sait dès l'accueil ; des réglages
    /// d'avant la 1.0 reçoivent la proposition une fois.
    var voiceOfferAnswered = true
    /// Modèle de voix choisi pour ce Mac (`VoiceModel.id`) ; vide : le meilleur pour lui.
    var voiceModelChoice = ""
    /// Mots que ce Mac entend de travers avec cette voix, trouvés en lisant un texte (`VoiceFitting`).
    var voiceFixes: [VoiceFix] = []
    var provider: ProviderID = .xai
    var xaiModel = ProviderID.xai.defaultLiveModel
    var openAIModel = ProviderID.openAI.defaultLiveModel
    /// Nouvelle installation : langue du système ; les réglages antérieurs restent en français.
    var language: DictationLanguage = .preferred()
    var cleanupEnabled = true
    /// Modèle de relecture choisi dans Moteurs : automatique (selon les clés actives) par défaut.
    var cleanupChoice: CleanupChoice = .automatic
    /// Relais de la relecture (Moteurs, « En secours ») : un modèle, ou `.off` pour aucun. `.automatic` tant qu'il
    /// n'est pas choisi : le premier relais possible est alors enregistré dès que les clés le permettent.
    var cleanupRelay: CleanupChoice = .automatic
    /// Relais de la voix (Moteurs, « En secours ») : un modèle de l'autre fournisseur, ce Mac (`voiceRelayMac`) ou
    /// `voiceRelayOff`. Vide tant qu'il n'est pas choisi : le modèle recommandé de l'autre fournisseur est enregistré dès que sa clé est active.
    var voiceRelay = ""
    /// Chaque dictée est aussi transcrite sur l'enregistrement complet. Le flux reste le secours.
    var verifyWithFile = true
    /// Ton demandé à la correction, par catégorie d'apps (`UsageKind.rawValue`). Absent : ton de la dictée.
    var tones: [String: DictationTone] = [:]
    /// Avec du texte sélectionné, une dictée qui commence par une consigne (« reformule », « traduis ») transforme la sélection.
    var selectionCommands = true
    var structureDictation = true
    /// Une longue dictée est découpée en paragraphes par la correction (ParagraphPolicy). Actif par défaut.
    var autoParagraphs = true
    /// Format des dates et des heures (Réglages › Écriture), lu champ par champ.
    /// Heures en « 14h30 » par défaut : « 14 h 30 », la typographie stricte, reste au choix.
    var dateFormat = DictationDateFormat(timeStyle: .compact)
    /// Montants, pourcentages, unités et milliers (Réglages › Écriture), lu champ par champ.
    var numberFormat = DictationNumberFormat()
    /// La correction lit aussi la conversation visible dans la fenêtre où l'on dicte. Désactivé à la première
    /// installation, proposé au premier lancement ; les réglages antérieurs le gardent actif.
    var useWindowContext = false
    /// Accueil terminé. Les réglages antérieurs (installation existante) le passent.
    var onboardingCompleted = false
    /// Étape de l'accueil à reprendre après une relance de l'app (autorisation qui l'exige).
    /// Vide : depuis le début. Une valeur inconnue repart aussi du début (`OnboardingFlow.resumeStep`).
    var onboardingResume = ""
    /// L'accès aux autres apps a été refusé en connaissance de cause : Wispad copie le texte, et n'en reparle pas.
    var limitedMode = false
    /// Micro choisi (identifiant CoreAudio). Vide, ou micro débranché : celui du système.
    var microphoneUID = ""
    /// Réduire le bruit et l'écho du micro (traitement de la voix de macOS). Désactivé par défaut : il retarde le
    /// premier démarrage du micro d'environ une seconde.
    var voiceIsolation = false
    var retention: RetentionMode = .temporary
    var temporaryHours = 24
    var maxStorageMB = 250
    var launchAtLogin = false
    var keyCode = ChordMatcher.functionKeyCode
    var modifierFlags: UInt64 = 0x800000
    /// Raccourci global « Coller la dernière dictée » (⌃⌥V par défaut), désactivable dans Réglages.
    var pasteLastShortcut = PasteShortcut.standard
    var typingWPM = 40.0
    var soundsEnabled = true
    /// Accord de ce qui se rapporte à la personne qui dicte : comme entendu (d'origine), au féminin ou au masculin.
    var speakerAgreement: SpeakerAgreement = .asHeard
    /// Maj tenue à l'arrêt de la dictée : Entrée suit le collage (message envoyé).
    var sendWithShift = true
    var findProbableInput = true
    /// Volume des sons de dictée, de 0 à 100 % : général, puis début et fin (l'annulation suit la fin). Le son joué
    /// prend le général multiplié par le sien ; 100 % partout est le niveau d'origine.
    var soundsVolume = 1.0
    var startSoundVolume = 1.0
    var endSoundVolume = 1.0
    var learnCorrections = true
    /// Masque les extraits de la carte d'accueil, sans changer les dictées conservées.
    var blurRecentDictations = false
    /// Couper le son du Mac pendant qu'on parle, et quand.
    var muteWhileDictating = true
    var muteMode: OutputMuteMode = .speakersOnly
    /// Dernière version rappelée par la bulle (« 0.1.2 ») : une nouvelle version n'est rappelée qu'une fois.
    var updateRemindedVersion = ""
    /// yatofix.com compte les Mac actifs (version, une fois par jour) et donne la dernière version quand GitHub ne répond
    /// pas. Coupé : ce site n'est jamais contacté.
    var contactsYatofix = true
    /// Écran ouvert dans la fenêtre principale, retrouvé au lancement suivant.
    var mainTab: MainTab = .dictations
    /// Période affichée dans Statistiques.
    var statisticsSpan: VoiceStatistics.Span = .month
    /// Adresse d'un serveur de modèles sur ce Mac, compatible OpenAI (Ollama, LM Studio…) ; vide : aucun.
    var localModelURL = ""
    /// Volet ouvert dans la fenêtre Réglages, retrouvé à la prochaine ouverture.
    var settingsPane: SettingsPane = .general
    /// Icône dans le Dock même sans fenêtre ouverte.
    var showInDock = true
    /// Clés API coupées dans Moteurs : gardées, mais jamais utilisées.
    var disabledKeys: Set<String> = []
    /// Place de la bulle et de ses messages, et décalage hors du champ de saisie (Réglages › Bulle).
    var overlayPlacement = OverlayPlacement()
    /// Apparence de l'app (Réglages › Général) : celle de macOS par défaut.
    var appearance: AppAppearance = .system
    /// Taille de la bulle de dictée, de 80 % à 160 % ; les messages gardent la leur.
    var bubbleSize = 1.0
    /// Bulle affichée pendant une dictée. Les messages s'affichent toujours.
    var showsBubble = true

    init() {}

    /// Lecture tolérante, réglage par réglage : une mise à jour ne fait jamais perdre les autres choix.
    /// - clé absente (réglage ajouté après coup) : sa valeur par défaut ;
    /// - valeur illisible ou retirée (fournisseur, mode, modèle) : la valeur par défaut de ce seul réglage,
    ///   ou la plus proche valide (modèle retiré → modèle par défaut du même fournisseur) ; tant que ce réglage ne
    ///   change pas, `save` garde la valeur enregistrée telle quelle ;
    /// - élément illisible d'un dictionnaire : écarté, ses voisins restent ;
    /// - clé inconnue : ignorée ici, gardée dans le bloc enregistré par `save` (sauf `retiredKeys`).
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        func value<T: Decodable>(_ key: CodingKeys, _ fallback: T) -> T {
            (try? container.decodeIfPresent(T.self, forKey: key)) ?? fallback
        }
        func table<T: Decodable>(_ key: CodingKeys, _ fallback: [String: T]) -> [String: T] {
            (try? container.decodeIfPresent([String: Lenient<T>].self, forKey: key))?.compactMapValues(\.value) ?? fallback
        }
        func number<T: Decodable & Comparable>(_ key: CodingKeys, _ fallback: T, in range: ClosedRange<T>) -> T {
            let stored = value(key, fallback)
            return range.contains(stored) ? stored : fallback
        }
        let defaults = AppSettings()
        voiceSource = value(.voiceSource, defaults.voiceSource)
        voiceMovesHere = value(.voiceMovesHere, defaults.voiceMovesHere)
        voiceOfferAnswered = value(.voiceOfferAnswered, false)
        voiceModelChoice = value(.voiceModelChoice, defaults.voiceModelChoice)
        voiceFixes = value(.voiceFixes, [Lenient<VoiceFix>]()).compactMap(\.value)
        provider = value(.provider, defaults.provider)
        xaiModel = Self.knownLiveModel(value(.xaiModel, defaults.xaiModel), provider: .xai)
        openAIModel = Self.knownLiveModel(value(.openAIModel, defaults.openAIModel), provider: .openAI)
        language = value(.language, DictationLanguage.french)
        cleanupEnabled = value(.cleanupEnabled, defaults.cleanupEnabled)
        cleanupChoice = value(.cleanupChoice, defaults.cleanupChoice).replacingRetired
        cleanupRelay = value(.cleanupRelay, defaults.cleanupRelay).replacingRetired
        // Un modèle ne se relaie pas lui-même : le relais se choisit de nouveau à la lecture des clés (`settleRelays`).
        if cleanupRelay == cleanupChoice { cleanupRelay = .automatic }
        voiceRelay = ProviderCatalog.replacingRetired(value(.voiceRelay, defaults.voiceRelay))
        verifyWithFile = value(.verifyWithFile, defaults.verifyWithFile)
        tones = table(.tones, defaults.tones)
        selectionCommands = value(.selectionCommands, defaults.selectionCommands)
        structureDictation = value(.structureDictation, defaults.structureDictation)
        autoParagraphs = value(.autoParagraphs, defaults.autoParagraphs)
        dateFormat = value(.dateFormat, defaults.dateFormat)
        numberFormat = value(.numberFormat, defaults.numberFormat)
        useWindowContext = value(.useWindowContext, true)
        onboardingCompleted = value(.onboardingCompleted, true)
        onboardingResume = value(.onboardingResume, defaults.onboardingResume)
        limitedMode = value(.limitedMode, defaults.limitedMode)
        microphoneUID = value(.microphoneUID, defaults.microphoneUID)
        voiceIsolation = value(.voiceIsolation, defaults.voiceIsolation)
        retention = value(.retention, defaults.retention)
        temporaryHours = number(.temporaryHours, defaults.temporaryHours, in: Self.temporaryHoursRange)
        maxStorageMB = number(.maxStorageMB, defaults.maxStorageMB, in: Self.maxStorageMBRange)
        launchAtLogin = value(.launchAtLogin, defaults.launchAtLogin)
        keyCode = value(.keyCode, defaults.keyCode)
        modifierFlags = value(.modifierFlags, defaults.modifierFlags)
        // Absent (version précédente) ou invalide : ⌃⌥V, en gardant le choix activé ou désactivé s'il est lisible.
        pasteLastShortcut = PasteShortcut.restored(try? container.decodeIfPresent(PasteShortcut.self, forKey: .pasteLastShortcut))
        typingWPM = number(.typingWPM, defaults.typingWPM, in: 1...1_000)
        soundsEnabled = value(.soundsEnabled, defaults.soundsEnabled)
        speakerAgreement = value(.speakerAgreement, defaults.speakerAgreement)
        sendWithShift = value(.sendWithShift, defaults.sendWithShift)
        findProbableInput = value(.findProbableInput, defaults.findProbableInput)
        soundsVolume = number(.soundsVolume, defaults.soundsVolume, in: Self.soundVolumeRange)
        startSoundVolume = number(.startSoundVolume, defaults.startSoundVolume, in: Self.soundVolumeRange)
        endSoundVolume = number(.endSoundVolume, defaults.endSoundVolume, in: Self.soundVolumeRange)
        learnCorrections = value(.learnCorrections, defaults.learnCorrections)
        blurRecentDictations = value(.blurRecentDictations, defaults.blurRecentDictations)
        muteWhileDictating = value(.muteWhileDictating, defaults.muteWhileDictating)
        muteMode = value(.muteMode, defaults.muteMode)
        updateRemindedVersion = value(.updateRemindedVersion, defaults.updateRemindedVersion)
        contactsYatofix = value(.contactsYatofix, defaults.contactsYatofix)
        mainTab = value(.mainTab, defaults.mainTab)
        statisticsSpan = value(.statisticsSpan, defaults.statisticsSpan)
        localModelURL = value(.localModelURL, defaults.localModelURL)
        settingsPane = value(.settingsPane, defaults.settingsPane)
        showInDock = value(.showInDock, defaults.showInDock)
        disabledKeys = value(.disabledKeys, defaults.disabledKeys)
        overlayPlacement = value(.overlayPlacement, defaults.overlayPlacement)
        appearance = value(.appearance, defaults.appearance)
        bubbleSize = number(.bubbleSize, defaults.bubbleSize, in: Self.bubbleSizeRange)
        showsBubble = value(.showsBubble, defaults.showsBubble)
    }

    /// Bornes des réglages de conservation, partagées avec leurs contrôles dans Réglages.
    static let temporaryHoursRange = 1...24 * 14
    static let maxStorageMBRange = 20...5_000
    static let bubbleSizeRange = 0.8...1.6
    static let soundVolumeRange = 0.0...1.0

    /// Volume d'un son de dictée : le général multiplié par celui du début ou de la fin.
    func volume(for cue: DictationCue) -> Double {
        soundsVolume * (cue == .start ? startSoundVolume : endSoundVolume)
    }

    /// Modèle de voix retiré du catalogue : le modèle par défaut du même fournisseur le remplace.
    private static func knownLiveModel(_ model: String, provider: ProviderID) -> String {
        ProviderCatalog.models(for: provider).contains { $0.id == model } ? model : provider.defaultLiveModel
    }

    var liveModel: String {
        get { provider == .xai ? xaiModel : openAIModel }
        set {
            if provider == .xai { xaiModel = newValue } else { openAIModel = newValue }
        }
    }

    /// « Aucun relais » pour la voix.
    static let voiceRelayOff = "off"
    /// Le moteur de ce Mac prend la suite : hors connexion aussi.
    static let voiceRelayMac = SpeechRequest.thisMac

    static let defaultsKey = "wispad.settings.v1"
    /// Réglages retirés de l'app : leurs valeurs n'ont plus d'effet et sont effacées au lancement.
    static let retiredKeys = [
        // Avant la 1.0 : raccourcis vocaux, premier essai de voix locale, serveur de correction, clés repliées.
        "snippets", "voiceEngine", "localModel", "offlineLocalVoice", "correction", "customCorrectionURL", "customCorrectionModel",
        "showsOptionalKeys",
        // 1.0 : ancienne fenêtre, profil et cerveau, comparaison de prix, styles de verre de la bulle.
        "lastSection", "statsTab", "settingsTab", "homePeriod", "usagePeriod", "usageTaxRate", "profilePeriod", "profileHiddenWords",
        "profileTopicsEnabled", "profilePortraitEnabled", "profileTopicsWeekly", "profileCards", "dictionaryOriginFilter", "dictionaryPeriod",
        "dictionaryKind", "dictionarySort", "dismissedLastDictationID", "githubStarClicked", "bubbleStyle", "bubbleGlass",
    ]

    /// Réglages d'avant la 1.0, tels quels : de quoi revenir à l'ancienne version sans rien perdre.
    static let beforeOneKey = "wispad.settings.v1.avant-1.0"

    /// Efface des réglages enregistrés les valeurs des réglages retirés, sans toucher aux autres. Sans réglages
    /// enregistrés ou sans valeur retirée, rien n'est réécrit. Une copie du bloc d'origine est gardée une fois.
    static func removeRetiredKeys(from defaults: UserDefaults = .standard) {
        guard let data = defaults.data(forKey: defaultsKey),
              var stored = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              retiredKeys.contains(where: { stored[$0] != nil }) else { return }
        if defaults.object(forKey: beforeOneKey) == nil { defaults.set(data, forKey: beforeOneKey) }
        retiredKeys.forEach { stored.removeValue(forKey: $0) }
        guard let cleaned = try? JSONSerialization.data(withJSONObject: stored) else { return }
        defaults.set(cleaned, forKey: defaultsKey)
    }

    /// Bloc abîmé (tronqué, invalide, pas un objet JSON) : mis de côté ici avant toute écriture, jamais effacé.
    static let unreadableBackupKey = "wispad.settings.v1.illisible"

    private static let log = Logger.wispad("reglages")

    /// Réglages enregistrés. Un bloc absent est une nouvelle installation. Un bloc abîmé (tronqué, octet invalide) est
    /// mis de côté avant d'être réécrit ; ses réglages encore entiers restent, les autres prennent les valeurs d'une
    /// installation existante (pas d'accueil).
    static func load(from defaults: UserDefaults = .standard) -> AppSettings {
        guard let stored = defaults.object(forKey: defaultsKey) else { return firstInstall }
        if let data = stored as? Data, let settings = try? JSONDecoder().decode(AppSettings.self, from: data) {
            return settings
        }
        return decoded(storedBlock(in: defaults) ?? [:]) ?? existingInstallDefaults
    }

    /// Nouvelle installation : on dicte sur ce Mac, sans clé ni compte.
    static var firstInstall: AppSettings { firstInstall(in: .current) }

    static func firstInstall(in locale: Locale) -> AppSettings {
        var settings = AppSettings()
        settings.voiceSource = .mac
        // Une date s'écrit comme elle se dit : « 3 novembre », « November 3 ». « 03/11 » se lit de deux façons.
        settings.dateFormat.monthInWords = true
        let region = locale.region?.identifier ?? "GB"
        let english = DateFormatter.dateFormat(fromTemplate: "MMMMd", options: 0, locale: Locale(identifier: "en_" + region))
        settings.dateFormat.order = english?.hasPrefix("M") == true ? .monthDayYear : .dayMonthYear
        return settings
    }

    /// Valeurs d'une installation existante dont aucun réglage n'est lisible.
    static var existingInstallDefaults: AppSettings {
        (try? JSONDecoder().decode(AppSettings.self, from: Data("{}".utf8))) ?? AppSettings()
    }

    /// Écrit les réglages par-dessus le bloc existant, sans rien perdre de ce que cette version ne lit pas (retour en
    /// arrière) :
    /// - un réglage inchangé depuis la lecture garde sa valeur enregistrée telle quelle, même illisible ici (fournisseur,
    ///   modèle ou mode d'une version plus récente) ; un réglage composé changé garde les champs qu'elle ne connaît pas ;
    /// - une clé qu'elle ne connaît pas (ajoutée par une version plus récente, ou d'un réglage retiré) reste telle
    ///   quelle ; seules les clés de `retiredKeys`, retirées volontairement, ne sont pas reprises.
    /// Relu par cette version, le bloc écrit rend toujours exactement ces réglages.
    func save(to defaults: UserDefaults = .standard) {
        guard let data = try? JSONEncoder().encode(self),
              let current = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return }
        let stored = Self.storedBlock(in: defaults) ?? [:]
        let read = Self.decoded(stored).map(Self.encoded) ?? [:]
        var merged = stored.filter { !Self.retiredKeys.contains($0.key) }
        for (key, value) in current {
            merged[key] = StoredJSON.merged(stored: stored[key], read: read[key], current: value)
        }
        // Un réglage que cette version relirait autrement qu'en mémoire (champs liés, comme la touche et les
        // modificateurs d'un raccourci) est écrit tel quel.
        let reread = Self.decoded(merged).map(Self.encoded) ?? [:]
        for (key, value) in current where !(reread[key].map { StoredJSON.same($0, value) } ?? false) {
            merged[key] = value
        }
        let output = (try? JSONSerialization.data(withJSONObject: merged, options: [.sortedKeys])) ?? data
        defaults.set(output, forKey: Self.defaultsKey)
    }

    /// Bloc enregistré, lu aussi loin qu'il est intact ; nil sans bloc. Un bloc abîmé est d'abord copié sous
    /// `unreadableBackupKey`, une seule fois, jamais effacé.
    private static func storedBlock(in defaults: UserDefaults) -> [String: Any]? {
        guard let stored = defaults.object(forKey: defaultsKey) else { return nil }
        let block = (stored as? Data).flatMap(StoredJSON.object(from:))
        if block?.intact != true {
            if defaults.object(forKey: unreadableBackupKey) == nil {
                defaults.set(stored, forKey: unreadableBackupKey)
            }
            log.error("réglages abîmés : copie mise de côté, réglages lisibles gardés")
        }
        return block?.object ?? [:]
    }

    /// Réglages lus d'un objet JSON, un par un ; une clé absente prend la valeur d'une installation existante.
    private static func decoded(_ object: [String: Any]) -> AppSettings? {
        guard JSONSerialization.isValidJSONObject(object),
              let data = try? JSONSerialization.data(withJSONObject: object) else { return nil }
        return try? JSONDecoder().decode(AppSettings.self, from: data)
    }

    /// Réglages tels qu'ils s'écrivent, clé par clé.
    private static func encoded(_ settings: AppSettings) -> [String: Any] {
        guard let data = try? JSONEncoder().encode(settings) else { return [:] }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
    }

    /// Lecture et écriture clé par clé, pour l'export et l'import d'une configuration.
    static func decodedObject(_ object: [String: Any]) -> AppSettings? { decoded(object) }
    static func encodedObject(_ settings: AppSettings) -> [String: Any] { encoded(settings) }
}

/// Élément lu à part dans une liste ou un dictionnaire : illisible, il devient nil sans faire échouer ses voisins.
struct Lenient<Wrapped: Decodable>: Decodable {
    let value: Wrapped?

    init(from decoder: Decoder) throws {
        value = try? Wrapped(from: decoder)
    }
}
