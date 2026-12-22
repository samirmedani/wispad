import Foundation

/// Mini-requêtes envoyées en arrière-plan aux services en panne, pour savoir quand ils répondent de nouveau
/// sans faire attendre une vraie dictée.
public enum HealthProbe {
    /// Un service de correction répond-il, et les appels à compter pour l'avoir su.
    public struct Answer: Equatable, Sendable {
        public var answered: Bool
        public var usages: [UsageEvent]

        public init(answered: Bool, usages: [UsageEvent] = []) {
            self.answered = answered
            self.usages = usages
        }
    }

    /// Service de correction : un « OK » demandé au modèle de la dictée. nil s'il ne corrige plus, ou si le contrôle est annulé
    /// avant l'envoi.
    public static func correction(_ api: UsageAPI, speech: SpeechRequest) async -> Answer? {
        await correction(api, speech: speech, transport: TextCleaner.httpTransport)
    }

    static func correction(_ api: UsageAPI, speech: SpeechRequest, transport: @escaping TextCleaner.HTTPTransport) async -> Answer? {
        guard let route = TextCleaner.routes(speech).first(where: { $0.api == api }), !Task.isCancelled else { return nil }
        // Modèle de ce Mac, ou quota quotidien : la liste des modèles, gratuite, suffit.
        if api == .localCleanup || CleanupProvider.of(api)?.isFrugal == true {
            let root = route.url.deletingLastPathComponent().deletingLastPathComponent()
            var request = URLRequest(url: root.appendingPathComponent("models"), timeoutInterval: 5)
            if !route.key.isEmpty { request.setValue("Bearer \(route.key)", forHTTPHeaderField: "Authorization") }
            let answer = try? await transport(request)
            return Answer(answered: (answer?.1 as? HTTPURLResponse)?.statusCode == 200)
        }
        let requests = TextCleaner.RequestLog()
        do {
            _ = try await TextCleaner.withTimeout(seconds: 5) {
                // Quelques jetons suffisent à vérifier que le service répond : la coupure voulue n'est pas une panne.
                try await TextCleaner.send(system: "Réponds OK.", user: "OK", route: route, maxTokens: 16, includeReasoning: true, allowTruncated: true,
                                           transport: transport, requests: requests)
            }
        } catch {
            if !TextCleaner.isCancellation(error), APIFailureCause.classify(error) == .timeout { requests.markTimedOut(route) }
        }
        let calls = requests.events
        return calls.last.map { Answer(answered: $0.succeeded, usages: calls) }
    }

    /// Fournisseur vocal : liste des modèles (gratuite). true si le service répond avec la clé.
    public static func voice(_ provider: ProviderID, key: String) async -> Bool {
        var request = URLRequest(url: provider.keyValidationURL)
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.timeoutInterval = 5
        guard let (_, response) = try? await Network.session.data(for: request) else { return false }
        return (response as? HTTPURLResponse)?.statusCode == 200
    }
}
