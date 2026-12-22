import Foundation

/// Verdict sur des mots corrigés juste après une dictée.
public struct TermJudgement: Equatable, Sendable {
    /// Termes à ajouter au dictionnaire, chacun avec le juge qui l'a retenu.
    public var kept: [LearnedTerm]
    /// Appels effectués (réussis ou non), à compter dans la consommation.
    public var usages: [UsageEvent]
    /// Un juge a tranché : les mots absents de `kept` sont refusés. Faux quand le jugement a été interrompu.
    public var isSettled: Bool

    public init(kept: [LearnedTerm], usages: [UsageEvent] = [], isSettled: Bool = true) {
        self.kept = kept
        self.usages = usages
        self.isSettled = isSettled
    }
}

/// Mot retenu après une correction, et le juge qui l'a retenu.
public struct LearnedTerm: Equatable, Sendable {
    /// Orthographié comme l'utilisateur l'a écrit.
    public var term: String
    public var judge: DictionaryJudge

    public init(term: String, judge: DictionaryJudge) {
        self.term = term
        self.judge = judge
    }
}

/// Un mot corrigé mérite-t-il le dictionnaire ? Une marque ou un jargon mal entendu, oui ; un mot courant retouché, une faute de
/// frappe ou un changement d'avis, non. Le service de relecture tranche : seules la phrase dictée et les paires « écrit → corrigé »
/// lui sont envoyées, jamais le reste du champ. Sans service, ou s'il ne répond pas, ce Mac tranche (`LocalTermJudge`).
public enum TermJudge {
    public static let system = """
    Tu tiens le dictionnaire personnel d'un outil de dictée vocale. Ce dictionnaire aide la reconnaissance vocale à écrire correctement des termes qu'elle écorche : noms de marques, de produits, de logiciels, d'entreprises, de personnes ou de lieux peu courants, sigles, jargon technique, mots rares ou étrangers.
    Juste après une dictée, l'utilisateur a remplacé à la main ce que l'outil avait écrit. Pour chaque correction, décide si le terme corrigé doit entrer dans le dictionnaire.
    Garde un terme seulement si c'est un terme spécifique comme ci-dessus, dont l'orthographe ne se devine pas à l'oreille, et si ce que l'outil avait écrit ressemble à une erreur d'écoute de ce terme.
    Refuse les mots courants du français, de l'anglais ou de la langue de la phrase, même avec une majuscule, les prénoms et noms de lieux très courants, les fautes de frappe, l'accord, la conjugaison, la ponctuation, les reformulations, les changements d'avis ou de sens, les nombres et les injures.
    En cas de doute, refuse : un mot inutile dans le dictionnaire gêne les dictées suivantes.
    Réponds uniquement par un objet JSON : {"garder": ["terme", ...]} avec les termes corrigés retenus, écrits exactement comme dans la correction, ou {"garder": []}.
    """

    /// Le jugement tourne en arrière-plan : il peut attendre une connexion lente.
    static let timeoutSeconds = 8.0
    static let excerptLimit = 600

    public static func userText(_ candidates: [CorrectionLearner.Candidate], dictated: String) -> String {
        var lines = ["Phrase dictée : \(excerpt(dictated, around: candidates.first?.heard ?? ""))", "Corrections :"]
        for (index, candidate) in candidates.enumerated() {
            lines.append("\(index + 1). « \(candidate.heard) » → « \(candidate.corrected) »")
        }
        return lines.joined(separator: "\n")
    }

    /// Termes retenus par le modèle, limités aux candidats proposés et écrits comme l'utilisateur.
    public static func parse(_ content: String, candidates: [CorrectionLearner.Candidate]) -> [String] {
        guard let start = content.firstIndex(of: "{"),
              let end = content.lastIndex(of: "}"),
              start < end,
              let data = String(content[start...end]).data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let kept = object["garder"] as? [String] else { return [] }
        let keys = Set(kept.map(CorrectionLearner.key))
        return candidates.map(\.corrected).filter { keys.contains(CorrectionLearner.key($0)) }
    }

    /// `speech` nil : la relecture est coupée, rien ne part en ligne pour un mot.
    public static func judge(_ candidates: [CorrectionLearner.Candidate], dictated: String, speech: SpeechRequest?) async -> TermJudgement {
        await judge(candidates, dictated: dictated, speech: speech, transport: TextCleaner.httpTransport)
    }

    static func judge(_ candidates: [CorrectionLearner.Candidate], dictated: String, speech: SpeechRequest?,
                      transport: @escaping TextCleaner.HTTPTransport) async -> TermJudgement {
        guard !candidates.isEmpty, !Task.isCancelled else { return TermJudgement(kept: [], isSettled: false) }
        var answer: ModelAnswer?, usages: [UsageEvent] = []
        if let speech { (answer, usages) = await askModel(candidates, dictated: dictated, speech: speech, transport: transport) }
        guard !Task.isCancelled else { return TermJudgement(kept: [], usages: usages, isSettled: false) }
        let verdict = answer ?? ModelAnswer(approved: LocalTermJudge.kept(candidates, dictated: dictated), judge: LocalTermJudge.judge)
        return TermJudgement(kept: verdict.approved.map { LearnedTerm(term: $0, judge: verdict.judge) }, usages: usages)
    }

    /// Termes approuvés, et le juge qui a répondu : pour un service, celui de la route et le modèle demandé, comme dans Consommation.
    struct ModelAnswer: Equatable, Sendable {
        var approved: [String]
        var judge: DictionaryJudge
    }

    /// Avis du service de relecture, puis de son relais. nil : aucun n'a répondu.
    static func askModel(_ candidates: [CorrectionLearner.Candidate], dictated: String, speech: SpeechRequest,
                         transport: @escaping TextCleaner.HTTPTransport = TextCleaner.httpTransport) async -> (ModelAnswer?, [UsageEvent]) {
        let user = userText(candidates, dictated: dictated)
        let requests = TextCleaner.RequestLog()
        let routes = Array(TextCleaner.routes(speech).prefix(2))
        for (index, route) in routes.enumerated() {
            guard !Task.isCancelled else { break }
            let transition = TextCleaner.fallback(for: index, routes: routes, speech: speech, stage: .dictionary)
            do {
                let reply = try await TextCleaner.withTimeout(seconds: timeoutSeconds) {
                    try await TextCleaner.send(system: system, user: user, route: route, maxTokens: 80, includeReasoning: true,
                                               transport: transport, requests: requests, fallback: transition)
                }
                let judge = DictionaryJudge(kind: .correctionModel, provider: route.provider, model: route.model)
                return (ModelAnswer(approved: parse(reply.content, candidates: candidates), judge: judge), requests.events)
            } catch {
                if TextCleaner.isCancellation(error) { break }
            }
        }
        return (nil, requests.events)
    }

    /// Extrait de la dictée autour du mot corrigé, pour les longues dictées.
    static func excerpt(_ text: String, around word: String, limit: Int = excerptLimit) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > limit else { return trimmed }
        let anchor = word.isEmpty ? nil : trimmed.range(of: word, options: [.caseInsensitive, .diacriticInsensitive])
        let center = anchor.map { trimmed.distance(from: trimmed.startIndex, to: $0.lowerBound) } ?? 0
        let startOffset = max(0, min(center - limit / 2, trimmed.count - limit))
        let start = trimmed.index(trimmed.startIndex, offsetBy: startOffset)
        let end = trimmed.index(start, offsetBy: limit)
        return (startOffset > 0 ? "…" : "") + trimmed[start..<end] + (end < trimmed.endIndex ? "…" : "")
    }
}
