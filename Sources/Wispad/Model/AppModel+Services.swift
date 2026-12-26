import Foundation
import WispadCore

/// Services de voix et de relecture : demande de chaque dictée, relais, santé.
extension AppModel {
    func selectProvider(_ provider: ProviderID) {
        guard provider != settings.provider else { return }
        // Le relais de la voix était chez le nouveau principal : l'ancien principal devient le relais.
        if ProviderCatalog.model(id: settings.voiceRelay, provider: provider) != nil {
            settings.voiceRelay = settings.liveModel
        }
        settings.provider = provider
        saveSettings()
    }

    /// Relais pas encore choisis dans Moteurs : dès qu'un relais est possible avec les clés actives,
    /// celui que l'ordre automatique prendrait est enregistré comme choix. Ensuite, il ne change plus qu'à la main :
    /// une clé coupée ou ajoutée ne le remplace pas.
    func settleRelays() {
        var changed = false
        let other = settings.provider.other
        if settings.voiceRelay.isEmpty, hasKey(other) {
            settings.voiceRelay = other.defaultLiveModel
            changed = true
        }
        if settings.cleanupRelay == .automatic, let relay = automaticCleanupRelay() {
            settings.cleanupRelay = relay
            changed = true
        }
        if changed { saveSettings() }
    }

    /// Relais proposé : le modèle recommandé le plus rapide d'un autre fournisseur dont la clé est active, d'après les durées
    /// mesurées sur ce Mac, sinon les durées connues. nil sans second service possible.
    func automaticCleanupRelay() -> CleanupChoice? {
        var speech = speechRequest(context: nil)
        speech.pausedCleanups = []
        guard let primary = TextCleaner.services(speech).first else { return nil }
        var recommended: [CleanupChoice] = []
        for choice in CleanupChoice.models where choice.providerName != primary.provider && choice.account.flatMap(key) != nil
            && !recommended.contains(where: { $0.account == choice.account }) {
            recommended.append(choice)
        }
        func pace(_ choice: CleanupChoice) -> Double {
            choice.model.flatMap { speech.cleanupPaces[$0] ?? CleanupPace.known[$0] }.map { $0.typical + $0.slow } ?? .infinity
        }
        // À égalité, l'ordre de la liste.
        return recommended.enumerated().min { (pace($0.element), $0.offset) < (pace($1.element), $1.offset) }?.element
    }

    /// Relais de la correction tel qu'affiché dans Moteurs : le choix enregistré, ou tant qu'il n'y en a pas, celui
    /// que les clés actives permettraient (« Aucun relais » sinon).
    var displayedCleanupRelay: CleanupChoice {
        settings.cleanupRelay == .automatic ? automaticCleanupRelay() ?? .off : settings.cleanupRelay
    }

    /// Modèle relais de la voix quand `provider` est le principal : celui choisi dans Moteurs, le recommandé de
    /// l'autre fournisseur tant qu'aucun ne l'est ; nil pour « Aucun relais ».
    func voiceRelayModel(for provider: ProviderID) -> SpeechModel? {
        let other = provider.other
        if [AppSettings.voiceRelayOff, AppSettings.voiceRelayMac].contains(settings.voiceRelay) { return nil }
        return ProviderCatalog.model(id: settings.voiceRelay, provider: other)
            ?? ProviderCatalog.liveModel(id: other.defaultLiveModel, provider: other)
    }

    /// Relais de la voix choisi à la main (enregistré), même sans clé : pour signaler une clé qui manque.
    var chosenVoiceRelay: SpeechModel? {
        ProviderCatalog.model(id: settings.voiceRelay, provider: settings.provider.other)
    }

    /// Services mis de côté et relais pris à leur place, en clair (menu, Moteurs).
    func relayLines() -> [String] {
        let down = health.downServices()
        guard !down.isEmpty else { return [] }
        let paused = Set(down.compactMap(UsageAPI.init(rawValue:)).map(\.provider))
        let chain = settings.cleanupEnabled ? TextCleaner.services(speechRequest(context: nil)) : []
        return down.compactMap { service in
            if let api = UsageAPI(rawValue: service) {
                // Seule la panne du service principal change les dictées.
                guard chain.contains(where: { !$0.isRelay && $0.provider == api.provider }) else { return nil }
                guard let relay = chain.first(where: { $0.isRelay && !paused.contains($0.provider) }) else {
                    return String(localized: "\(api.provider) en pause : texte collé sans relecture")
                }
                return String(localized: "\(api.provider) en pause : \(relay.readable) prend le relais")
            }
            let provider = ProviderID.allCases.first { ServiceHealth.voice($0) == service }
            let name = provider?.displayName ?? service
            var speech = speechRequest(context: nil)
            guard let provider, !speech.isLocal else { return provider == nil ? String(localized: "\(name) en pause") : nil }
            speech.provider = provider
            guard let relay = voiceFallback(for: speech) else { return String(localized: "\(name) en pause") }
            return String(localized: "\(name) en pause : \(relay.listener) prend le relais")
        }
    }

    /// Préchauffe les connexions TLS vers les hôtes de voix et de correction au début de l'écoute (0 USD).
    func prewarmConnections(for speech: SpeechRequest? = nil) {
        let target = speech ?? speechRequest(context: nil)
        if let hook = dependencies.prewarm {
            hook(target)
        } else if persistsSettings {
            TextCleaner.prewarm(for: target)
        }
    }

    /// Durée normale de chaque modèle de relecture, mesurée de nouveau quand un appel plus récent arrive.
    private var cleanupPaces: [String: CleanupPace] {
        let usage = unobservedUsage
        if measuredPaces.latest != usage.first?.id { measuredPaces = (usage.first?.id, CleanupPace.measure(usage.prefix(3_000))) }
        return measuredPaces.paces
    }

    func speechRequest(context: DictationContext?, includeRecentDictations: Bool = false) -> SpeechRequest {
        let chosen = ProviderCatalog.liveModel(id: settings.liveModel, provider: settings.provider)
        let priorTexts = includeRecentDictations ? recentDictationTexts(bundleID: context?.bundleID) : []
        let priorTerms = priorTexts.flatMap { ContextTerms.hints(from: $0, language: settings.language) }
        let nearbyTerms = [context?.nearbyText, context?.selectedText].flatMap { ContextTerms.hints(from: $0, language: settings.language) }
        var speech = SpeechRequest(
            provider: settings.provider,
            liveModel: chosen.id,
            fileModel: chosen.fileModel,
            apiKey: apiKey() ?? "",
            language: settings.language,
            keyterms: RecognitionHints.keyterms(dictionary: dictionary.map(\.term), context: nearbyTerms, prior: priorTerms, scores: termScores),
            prompt: CorrectionPrompt.recognitionPrompt(appName: context?.appName, nearby: context?.nearbyText, language: settings.language),
            cleanupKey: key(CleanupModel.deepSeekAccount),
            fallbackKey: settings.provider == .openAI ? nil : key(ProviderID.openAI.rawValue),
            pausedCleanups: pausedCleanups,
            cleanupChoice: settings.cleanupChoice,
            // Clé du modèle choisi absente ou coupée : nil, la correction reste automatique.
            chosenCleanupKey: settings.cleanupChoice.account.flatMap { key($0) },
            // Tant que le relais n'est pas choisi (`.automatic`), l'ordre automatique, celui que `settleRelays` retient.
            cleanupRelay: settings.cleanupRelay,
            relayCleanupKey: settings.cleanupRelay.account.flatMap { key($0) }
        )
        speech.cleanupPaces = cleanupPaces
        speech.refusedReasoning = refusedReasoning
        speech.cleanupKeys = cleanupKeys
        // Vide tant qu'aucun modèle n'est là : même alors, la voix ne part pas en ligne.
        if settings.voiceSource == .mac { speech.localModel = voice.active?.id ?? "" }
        return speech
    }

    /// Services de correction mis de côté en ce moment.
    var pausedCleanups: Set<UsageAPI> { Set(health.downServices().compactMap(UsageAPI.init(rawValue:))) }

    /// Ce qui empêche une dictée de partir : modèle de voix absent, clé absente ou coffre injoignable.
    /// `limit` : attente de la relecture, `keyRefreshLimit` par défaut.
    func voiceProblem(within limit: TimeInterval? = nil) async -> VoiceProblem? {
        guard settings.voiceSource == .online else { return localVoiceProblem }
        func problem(_ message: String) -> VoiceProblem { VoiceProblem(outcome: .keyUnavailable, message: message) }
        // Clé coupée dans Moteurs : elle est là, inutile de relire le coffre.
        if !isKeyEnabled(settings.provider.rawValue), storedKey(settings.provider.rawValue) != nil {
            return problem(String(localized: "Ta clé \(settings.provider.displayName) est coupée dans Réglages › Moteurs."))
        }
        // Clé pas encore lue (démarrage) ou ajoutée depuis : une relecture suffit, celle en cours si elle existe.
        // Sans réponse dans `keyRefreshLimit`, le coffre est dit injoignable et la relecture continue seule.
        var reachable = keysReachable
        if (apiKey() ?? "").isEmpty {
            let refresh = keyRefresh?.task ?? startKeyRefresh()
            let answered = await DictationCoordinator.value(of: refresh, within: limit ?? keyRefreshLimit) != nil
            reachable = answered && keysReachable
        }
        guard let key = apiKey(), !key.isEmpty else {
            let provider = settings.provider.displayName
            switch dependencies.keyStore {
            case .vault where keyCommandToConfirm != nil:
                return problem(String(localized: "Autorise la commande qui lit tes clés dans Réglages › Moteurs."))
            case .vault:
                let name = keyLocation(for: settings.provider.rawValue)
                return problem(reachable
                    ? String(localized: "Aucune clé \(provider) dans le coffre (\(name)).")
                    : String(localized: "Coffre de secrets injoignable : clé \(name) indisponible."))
            case .file:
                return problem(reachable
                    ? String(localized: "Ajoute ta clé \(provider) dans Réglages › Moteurs.")
                    : String(localized: "Clés illisibles sur ce Mac : clé \(provider) indisponible."))
            }
        }
        return nil
    }

    /// Ton d'une catégorie : celui que l'utilisateur a choisi, sinon celui de la catégorie (DictationTone.defaultTone).
    func tone(kind: UsageKind) -> DictationTone {
        settings.tones[kind.rawValue] ?? DictationTone.defaultTone(for: kind)
    }

    /// Dans un navigateur, le titre de la fenêtre donne le site et donc la catégorie (X, Gmail, Discord…).
    func tone(bundleID: String?, appName: String?, windowTitle: String? = nil) -> DictationTone {
        tone(kind: UsageClassifier.classify(bundleIdentifier: bundleID, appName: appName, windowTitle: windowTitle))
    }

    /// Un service peut relire maintenant : réglage actif, et une clé au moins.
    var proofreads: Bool { settings.cleanupEnabled && !TextCleaner.services(speechRequest(context: nil)).isEmpty }

    /// Sélection entière à transformer, si la dictée est une consigne d'écriture et que quelqu'un peut la suivre.
    /// Une consigne se dicte en français ou en anglais : ailleurs, « Fix » peut commencer une phrase.
    func commandSelection(for transcript: String, context: DictationContext) -> String? {
        guard settings.selectionCommands, let selection = context.selectedText,
              !selection.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              selection.count <= SelectionCommand.maxSelectionCharacters,
              SelectionCommand.isCommand(transcript), settings.language.spoken(in: transcript).hasGrammar, proofreads else { return nil }
        return selection
    }

    /// Correction joignable : un modèle local fonctionne aussi hors connexion.
    var correctionReachable: Bool {
        guard proofreads else { return false }
        if dependencies.isOnline() { return true }
        return settings.cleanupChoice.account == CleanupModel.localAccount
            && !settings.localModelURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Correction du texte retenu. Voulue mais injoignable (hors connexion), rien ne part : seules les finitions de ce Mac
    /// sont faites.
    func correct(_ transcript: String, _ request: CorrectionRequest, speech: SpeechRequest) async -> CleanupOutcome {
        // Aucune clé, la voix sur ce Mac : personne n'a promis de relire, rien n'est en panne.
        if settings.cleanupEnabled, TextCleaner.services(speech).isEmpty {
            var outcome = await Self.finishHere(transcript, request)
            outcome.uncorrected = false
            return outcome
        }
        if settings.cleanupEnabled, !correctionReachable { return await Self.finishHere(transcript, request) }
        if settings.cleanupEnabled, !speech.isPassage, isReady(transcript, request) {
            var outcome = await Self.finishHere(transcript, request)
            outcome.uncorrected = false
            return outcome
        }
        return await dependencies.clean(transcript, request, speech, settings.cleanupEnabled)
    }

    /// Très courte et déjà propre : la relecture ferait attendre pour rendre le même texte.
    private func isReady(_ transcript: String, _ request: CorrectionRequest) -> Bool {
        guard dependencies.skipsModelWhenReady, transcript.utf8.count <= 80, settings.language.spoken(in: transcript).hasGrammar,
              let known = DictationCoordinator.knownWord(for: transcript, language: settings.language, terms: request.dictionary) else { return false }
        return CleanTranscript.needsNoModel(transcript, request: request, knownWord: known)
    }

    /// Finitions de ce Mac, hors du fil principal : une heure de parole en demande plus d'une seconde.
    private static func finishHere(_ transcript: String, _ request: CorrectionRequest) async -> CleanupOutcome {
        await Task.detached(priority: .userInitiated) { TextCleaner.withoutCorrection(transcript, request: request) }.value
    }

    /// Même dictée confiée au relais de la voix choisi dans Moteurs : l'autre fournisseur si sa clé est active, ou ce Mac si
    /// son modèle est là. Une voix gardée sur ce Mac n'a pas de relais.
    func voiceFallback(for speech: SpeechRequest) -> SpeechRequest? {
        guard !speech.isLocal else { return nil }
        var fallback = speech
        if settings.voiceRelay == AppSettings.voiceRelayMac {
            fallback.localModel = voice.active?.id
            return fallback.isLocal ? fallback : nil
        }
        guard let chosen = voiceRelayModel(for: speech.provider), let key = key(chosen.provider.rawValue) else { return nil }
        fallback.provider = chosen.provider
        fallback.liveModel = chosen.id
        fallback.fileModel = chosen.fileModel
        fallback.apiKey = key
        return fallback
    }

    /// Relais d'une dictée dont le fournisseur de voix n'a pas répondu. Hors connexion, seul ce Mac peut l'être : un autre
    /// service échouerait de même, et compterait une bascule ratée ; l'audio reste dans l'historique pour Retranscrire.
    func voiceRelay(for speech: SpeechRequest) -> SpeechRequest? {
        voiceFallback(for: speech).flatMap { $0.isLocal || dependencies.isOnline() ? $0 : nil }
    }

    /// Réussite ou échec d'un service distant. Hors connexion, un échec ne dit rien du service : il n'est pas compté,
    /// sinon la dictée suivante, connexion revenue, partirait chez le relais sans raison.
    func recordHealth(_ service: String, succeeded: Bool, cause: APIFailureCause? = nil, retryAfter: Double? = nil) {
        guard succeeded || dependencies.isOnline() else { return }
        health.record(service, succeeded: succeeded, cause: cause, retryAfter: retryAfter)
    }

    /// Contrôle des services mis de côté : tous avec « Réessayer maintenant », ceux de `services` en arrière-plan
    /// (`ServiceWatch`). Hors connexion, aucun contrôle : il échouerait sans rien dire du service.
    func checkDownServices(_ services: [String]? = nil) async {
        guard dependencies.isOnline() else { return }
        let speech = speechRequest(context: nil)
        for service in services ?? health.downServices() {
            if let api = UsageAPI(rawValue: service) {
                guard let answer = await dependencies.probeCorrection(api, speech) else { continue }
                // Consommation garde ce qui est facturé, pas les essais restés sans réponse pendant une panne.
                answer.usages.filter { $0.succeeded || $0.costUSD != nil }.forEach(recordUsage)
                recordHealth(service, succeeded: answer.answered, cause: answer.usages.last?.failureCause,
                             retryAfter: answer.usages.last?.retryAfter)
            } else if let provider = ProviderID.allCases.first(where: { ServiceHealth.voice($0) == service }),
                      let key = key(provider.rawValue),
                      await dependencies.probeVoice(provider, key) {
                health.record(service, succeeded: true)
            }
        }
    }

    /// Enregistre chaque appel facturable, et ce qu'il dit de son service (rien s'il a été arrêté en route).
    func recordCleanup(_ outcome: CleanupOutcome, affectsHealth: Bool = true) {
        for usage in outcome.failedUsages + [outcome.usage].compactMap({ $0 }) { recordUsage(usage) }
        if affectsHealth { recordCleanupHealth(outcome) }
    }

    func recordCleanupHealth(_ outcome: CleanupOutcome) {
        for usage in outcome.failedUsages + [outcome.usage].compactMap({ $0 }) where usage.failureCause != .cancelled {
            recordHealth(ServiceHealth.correction(usage.api), succeeded: usage.succeeded, cause: usage.failureCause,
                         retryAfter: usage.retryAfter)
        }
    }

    /// Réduire le bruit et l'écho du micro : le traitement de la voix se prépare au repos, sans ouvrir le micro, pour
    /// que la dictée suivante démarre aussi vite qu'avec le micro standard. Sans le réglage, rien.
    func prepareVoiceIsolation() {
        let audio = dependencies.makeCapture()
        audio.inputDeviceUID = settings.microphoneUID.isEmpty ? nil : settings.microphoneUID
        audio.voiceIsolation = settings.voiceIsolation
        audio.prepareVoiceIsolation()
    }
}
