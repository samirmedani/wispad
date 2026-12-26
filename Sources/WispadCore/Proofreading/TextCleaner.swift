import Foundation

public struct CleanupOutcome: Equatable, Sendable {
    public var text: String
    /// Appel qui a corrigé le texte, ou le dernier essayé, à compter dans la consommation.
    public var usage: UsageEvent?
    /// Autres appels faits pour ce texte : échoués, ou arrêtés parce que celui-ci a répondu avant.
    public var failedUsages: [UsageEvent]
    /// Nom du relais qui a corrigé le texte à la place d'un service en panne ; nil s'il a seulement été plus rapide.
    public var fallback: String?
    /// Correction voulue, mais aucun service n'a donné de réponse utilisable : seules les finitions de ce Mac sont faites.
    public var uncorrected: Bool
    /// Réponse acceptée par le garde-fou, avant les finitions de ce Mac : un passage d'une longue dictée n'est fini qu'avec tout le
    /// texte (`TextCleaner.join`). nil sans réponse, ou si le garde-fou l'a refusée.
    public var draft: String?
    /// Service en panne que le relais a remplacé.
    public var replaced: String? { (usage?.fallback?.fromAPI ?? failedUsages.first?.api)?.provider }

    public init(text: String, usage: UsageEvent? = nil, failedUsages: [UsageEvent] = [], fallback: String? = nil,
                uncorrected: Bool = false) {
        self.text = text
        self.usage = usage
        self.failedUsages = failedUsages
        self.fallback = fallback
        self.uncorrected = uncorrected
    }
}

public enum TextCleaner {
    /// Délai d'un service de correction seul, puis de chacun quand un relais le suit.
    public static let singleRouteSeconds = 4.0
    public static let perRouteSeconds = 2.5
    /// Premier mot d'une réponse en flux, quand un relais existe : bascule tôt au lieu d'attendre 2,5 s à l'aveugle.
    public static let ttftStallSeconds = 1.35
    /// Silence au milieu d'une réponse en flux : le service s'est figé. Sans relais, rien ne prendrait la suite : il a le double.
    static let chunkStallSeconds = 0.7
    /// Un modèle local charge ses poids au premier appel et calcule sur le Mac : plus de marge.
    public static let localRouteSeconds = 15.0
    /// Plafond d'une réponse : une heure de parole environ. Au-delà de 4 096 jetons, une longue dictée était coupée, puis refusée.
    static let maximumTokens = 16_000

    public static func clean(transcript: String, request: CorrectionRequest, speech: SpeechRequest, enabled: Bool) async -> CleanupOutcome {
        await clean(transcript: transcript, request: request, speech: speech, enabled: enabled,
                    transport: nil, streamTransport: liveStreamTransport)
    }

    static func clean(transcript: String, request: CorrectionRequest, speech: SpeechRequest, enabled: Bool, transport: @escaping HTTPTransport) async -> CleanupOutcome {
        await clean(transcript: transcript, request: request, speech: speech, enabled: enabled,
                    transport: transport, streamTransport: nil)
    }

    static func clean(
        transcript: String,
        request: CorrectionRequest,
        speech: SpeechRequest,
        enabled: Bool,
        transport: HTTPTransport?,
        streamTransport: StreamTransport?
    ) async -> CleanupOutcome {
        if let selection = request.commandSelection {
            return await transform(selection: selection, request: request, speech: speech, enabled: enabled,
                                   transport: transport, streamTransport: streamTransport)
        }
        let original = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !original.isEmpty else { return CleanupOutcome(text: original) }
        // Relecture coupée dans Réglages : les mots dits, et rien à signaler.
        guard enabled else { return CleanupOutcome(text: asSaid(original, request: request)) }
        let requests = RequestLog()
        // Une longue dictée demande plus de jetons et plus de temps : la correction ne doit jamais la couper.
        let answer = await ask(request, bytes: original.utf8.count, speech: speech, maxTokens: max(400, original.count / 2),
                               seconds: { $0 + Double(original.count) / 800 },
                               transport: transport, streamTransport: streamTransport, requests: requests)
        let (usage, failed) = requests.outcome(served: answer?.usageID)
        guard let answer else {
            var outcome = Task.isCancelled ? CleanupOutcome(text: original) : withoutCorrection(original, request: request)
            outcome.usage = usage
            outcome.failedUsages = failed
            return outcome
        }
        var corrected = CorrectionPrompt.dropEchoedHearings(
            CorrectionPrompt.cleanModelOutput(answer.content, fallback: original),
            hearings: request.localDivergences,
            fallback: original
        )
        if speech.isPassage { corrected = CorrectionPassage.readingParagraphs(corrected) }
        let draft = faithful(corrected, transcript: original, request: request)
        // Réponse refusée : le texte dit revient, personne ne l'a corrigé.
        let isCorrected = draft != original || corrected == original
        var outcome = CleanupOutcome(text: speech.isPassage ? draft : finish(draft, from: isCorrected ? .correction : .transcript, transcript: original, request: request),
                                     usage: usage, failedUsages: failed, fallback: answer.relay)
        if isCorrected { outcome.draft = draft }
        return outcome
    }

    /// Garde-fou : la réponse du modèle, réparée au besoin, ou ce qui a été dit si elle le trahit.
    static func faithful(_ corrected: String, transcript: String, request: CorrectionRequest) -> String {
        FidelityGuard.check(
            transcript: transcript,
            corrected: CopiedContext.removed(from: corrected, before: request.textBeforeCursor, transcript: transcript),
            context: request.nearbyText,
            dictionary: request.dictionary,
            previousDictations: request.previousDictations + [
                request.windowText,
                request.textBeforeCursor.map { String($0.suffix(CorrectionRequest.cursorContextLimit)) }
            ].compactMap { $0 },
            alternative: request.alternativeTranscript,
            otherHearings: request.localDivergences.map(\.local),
            language: CorrectionPrompt.language(for: request),
            keepRegister: request.tone != .polished
        )
    }

    /// Correction voulue mais impossible (aucune réponse utilisable, ou pas de connexion) : le texte dit reçoit au moins les
    /// finitions faites sur ce Mac.
    public static func withoutCorrection(_ transcript: String, request: CorrectionRequest) -> CleanupOutcome {
        let original = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        let finished = finish(original, from: .transcript, transcript: original, request: request)
        var request = request
        request.transcript = original
        return CleanupOutcome(text: SpokenParagraphs.apply(finished, request: request), uncorrected: true)
    }

    /// Relecture coupée : les mots dits, seulement mis en forme (`LocalFinish.keepingWords`) et en paragraphes.
    public static func asSaid(_ transcript: String, request: CorrectionRequest) -> String {
        var request = request
        request.transcript = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        return SpokenParagraphs.apply(LocalFinish.keepingWords(request.transcript, request: request), request: request)
    }

    /// Finitions faites sur ce Mac, sans requête (`LocalFinish`).
    static func finish(_ text: String, from source: LocalFinish.Source, transcript: String, request: CorrectionRequest) -> String {
        var request = request
        request.transcript = transcript
        return LocalFinish.apply(text, from: source, request: request)
    }

    /// Grammaire écrite d'un texte français, corrigé ou non. Le ton détendu ne reçoit que le nettoyage de l'oral
    /// (élisions, « s'te plaît », « y'a », mots répétés). L'anglais ne change pas.
    public static func completeWrittenGrammar(_ text: String, language: DictationLanguage, tone: DictationTone) -> String {
        let resolved = language == .auto ? TranscriptLanguage.guess(text) : language
        guard resolved == .french else { return text }
        // Toujours, ton détendu compris : « m'créer » → « me créer », « s'te plaît » → « s'il te plaît », « y'a » →
        // « y a », mots répétés retirés.
        // « s'te plaît » d'abord : l'élision écrirait sinon « se te plaît ».
        let expanded = WrittenGrammar.removeRepeatedWords(
            WrittenGrammar.expandOralElisions(WrittenGrammar.expandOralSpellings(text))
        )
        guard tone != .casual else { return expanded }
        return WrittenGrammar.joinAlternativeFragments(WrittenGrammar.completeImpersonalSubjects(expanded))
    }

    /// Commande vocale sur une sélection : mêmes fournisseurs et mêmes relais que la correction, sans garde-fou de
    /// fidélité (c'est une réécriture voulue). Texte vide si personne ne répond : la sélection reste intacte.
    static func transform(selection: String, request: CorrectionRequest, speech: SpeechRequest, enabled: Bool, transport: @escaping HTTPTransport) async -> CleanupOutcome {
        await transform(selection: selection, request: request, speech: speech, enabled: enabled,
                        transport: transport, streamTransport: nil)
    }

    static func transform(
        selection: String,
        request: CorrectionRequest,
        speech: SpeechRequest,
        enabled: Bool,
        transport: HTTPTransport?,
        streamTransport: StreamTransport?
    ) async -> CleanupOutcome {
        guard enabled, !selection.isEmpty, !request.transcript.isEmpty else { return CleanupOutcome(text: "") }
        let requests = RequestLog()
        let answer = await ask(request, bytes: selection.utf8.count, speech: speech, maxTokens: max(400, selection.count),
                               seconds: { $0 * 2 + Double(selection.count) / 400 },
                               transport: transport, streamTransport: streamTransport, requests: requests)
        let (usage, failed) = requests.outcome(served: answer?.usageID)
        return CleanupOutcome(text: answer.map { CorrectionPrompt.cleanModelOutput($0.content, fallback: selection) } ?? "",
                              usage: usage, failedUsages: failed, fallback: answer?.relay)
    }

    /// Réponse retenue, l'appel qui l'a donnée, et le relais s'il remplace un service en panne (nil sinon).
    private struct Answer {
        var content: String
        var usageID: String
        var relay: String?
    }

    /// Demande la même chose aux deux services au plus d'une dictée, et rend la première réponse entière ; nil si aucune
    /// n'arrive à temps. Le second part dès que le premier échoue, ou dépasse sa durée normale sans avoir écrit la moitié du
    /// texte ; le perdant est arrêté. Chaque appel reste dans `requests`. `seconds` : délai total d'un service selon sa base.
    private static func ask(
        _ request: CorrectionRequest, bytes: Int, speech: SpeechRequest, maxTokens: Int, seconds: (Double) -> Double,
        transport: HTTPTransport?, streamTransport: StreamTransport?, requests: RequestLog
    ) async -> Answer? {
        enum Step { case answer(Int, Reply), failure(Int), late }
        let routes = Array(routes(speech).prefix(2))
        guard !routes.isEmpty, !Task.isCancelled else { return nil }
        let system = CorrectionPrompt.system(for: request)
        let user = speech.isPassage ? CorrectionPassage.userText(request) : CorrectionPrompt.userText(request)
        let language = CorrectionPrompt.language(for: request)
        let first = Progress(initialState: nil)
        let winner = await withTaskGroup(of: Step.self) { group -> (index: Int, reply: Reply)? in
            defer { group.cancelAll() }
            var started = 0, running = 0
            func launch() {
                let index = started, route = routes[index]
                started += 1
                running += 1
                let local = route.api == .localCleanup, relayed = started < routes.count
                let timeout = seconds(local ? localRouteSeconds : routes.count == 1 ? singleRouteSeconds : perRouteSeconds)
                let stall = local ? nil : Stall(first: relayed ? ttftStallSeconds : nil, gap: relayed ? chunkStallSeconds : chunkStallSeconds * 2)
                group.addTask {
                    do {
                        return .answer(index, try await withTimeout(seconds: timeout) {
                            try await sendDispatch(
                                system: system, user: user, route: route, maxTokens: min(maximumTokens, maxTokens), includeReasoning: true,
                                language: language, transport: transport, streamTransport: streamTransport, stall: stall, requests: requests,
                                fallback: index == 0 ? fallback(for: 0, routes: routes, speech: speech, stage: .correction) : nil,
                                requestTimeout: timeout, progress: index == 0 ? first : nil
                            )
                        })
                    } catch {
                        // Délai de Wispad dépassé : l'appel coupé compte comme « pas de réponse à temps ».
                        if !isCancellation(error), APIFailureCause.classify(error) == .timeout { requests.markTimedOut(route) }
                        return .failure(index)
                    }
                }
            }
            launch()
            if let patience = patience(routes, bytes: bytes, speech: speech) {
                group.addTask {
                    try? await Task.sleep(for: .seconds(patience))
                    return .late
                }
            }
            while running > 0, let step = await group.next() {
                switch step {
                case .answer(let index, let reply): return (index, reply)
                case .failure: running -= 1
                case .late: if (first.withLock { $0 } ?? 0) * 2 >= bytes { continue }
                }
                if started < routes.count, !Task.isCancelled { launch() }
            }
            return nil
        }
        // Muet alors que l'autre a déjà fini : il ne répond pas. En train d'écrire, il était seulement plus lent.
        if winner?.index == 1, first.withLock({ $0 }) == nil { requests.markTimedOut(routes[0]) }
        let replaced = routes.count > 1 && requests.hasFailed(routes[0])
        if replaced, let transition = fallback(for: 1, routes: routes, speech: speech, stage: .correction) {
            requests.attribute(transition, to: routes[1])
        }
        return winner.map { index, reply in
            let route = routes[index]
            return Answer(content: reply.content, usageID: reply.usageID, relay: route.isFallback && (index == 0 || replaced) ? route.provider : nil)
        }
    }

    /// Secondes laissées au premier service avant d'appeler aussi le second ; nil : le second attend son échec. Un modèle local
    /// ne coûte rien à attendre, un service en pause ne sert qu'en dernier, un quota quotidien ne se dépense pas en double.
    private static func patience(_ routes: [Route], bytes: Int, speech: SpeechRequest) -> Double? {
        guard speech.overlapsSlowCleanup, routes.count == 2, !routes.contains(where: { $0.api == .localCleanup }),
              !speech.pausedCleanups.contains(routes[1].api), CleanupProvider.of(routes[1].api)?.isFrugal == false else { return nil }
        return (speech.cleanupPaces[routes[0].model] ?? CleanupPace.known[routes[0].model])?.patience(bytes: bytes)
    }

    /// La transition appartient à l'appel du relais, qu'il réussisse ou échoue. Un relais ne passe en premier que si le service
    /// principal est en pause.
    static func fallback(for index: Int, routes: [Route], speech: SpeechRequest, stage: FallbackStage) -> APIFallback? {
        if index > 0 { return APIFallback(fromAPI: routes[index - 1].api, stage: stage, reason: .requestFailed) }
        guard routes[index].isFallback, let primary = Self.routes(speech).first(where: { !$0.isFallback }) else { return nil }
        return APIFallback(fromAPI: primary.api, stage: stage, reason: .servicePaused)
    }
}
