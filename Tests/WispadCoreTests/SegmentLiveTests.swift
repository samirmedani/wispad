import Foundation
import XCTest
@testable import WispadCore

/// Longues dictées corrigées par phrases, comparées à une seule correction : attente à l'arrêt, paragraphes, mots qui changent. Le
/// risque est connu : une phrase est corrigée sans voir la suite. Réseau et payant (quelques centimes) : seulement via
/// `scripts/live-test.sh SegmentLiveTests`, avec les clés de test du coffre.
final class SegmentLiveTests: XCTestCase {
    private struct Case: Sendable {
        var id: String
        var language = DictationLanguage.french
        var transcript: String
    }

    private static let cases: [Case] = [
        Case(id: "fr-travaux", transcript: "Bonjour Claire, merci pour ton message de ce matin. J'ai relu le devis du menuisier et le prix des fenêtres me paraît correct. Par contre euh il a oublié la porte du garage, donc je lui ai demandé une nouvelle version. Côté peinture, on peut commencer la semaine du douze mars si les murs sont secs. Est-ce que tu préfères le blanc cassé ou le gris clair pour le couloir ? Dis-moi aussi si ta sœur peut garder le chat pendant les travaux. Merci encore et bonne journée."),
        Case(id: "fr-serveur", transcript: "J'ai regardé le problème sur le serveur de recette. Le build passe mais le déploiement s'arrête au moment de lancer les migrations. Je pense que la variable d'environnement n'est pas lue au démarrage. J'ai essayé avec l'ancienne image docker et là ça marche du premier coup. Donc soit on revient en arrière, soit on ajoute la variable dans le fichier de configuration. Moi je préfère la deuxième solution parce qu'elle prend cinq minutes. Je te laisse relire la pull request avant ce soir."),
        Case(id: "fr-ami", transcript: "Salut Hugo, j'ai trouvé un super restaurant pas loin de la gare. Ils font des pâtes fraîches et le menu du midi est à seize euros. On pourrait y aller jeudi, ah non, vendredi, parce que jeudi je finis tard. Au fait, tu as récupéré ton vélo chez le réparateur ? Le mien fait toujours un bruit bizarre quand je freine. Si tu veux, on peut aussi passer voir l'exposition de photos après. Elle ferme à dix-huit heures donc il faudra pas traîner."),
        Case(id: "fr-recit", transcript: "Hier soir on a essayé de monter la nouvelle étagère du salon. Au bout d'une heure, on s'est rendu compte qu'il manquait quatre vis. Je suis descendu à la cave pour chercher la boîte à outils. Elle était tout au fond, derrière les skis et le vieux matelas. Quand je suis remonté, le chat dormait sur la notice. Du coup on a fini par commander une pizza et remettre ça à demain."),
        Case(id: "fr-reunion", transcript: "On a commencé la réunion par le calendrier du mois de juin. La livraison est décalée d'une semaine à cause du fournisseur de tissu. Ensuite Nadia a présenté les trois maquettes du catalogue. Tout le monde a préféré la deuxième, avec la couverture verte. Il reste à choisir le papier et à vérifier le prix d'impression. Karim s'occupe de demander deux devis avant mercredi. La prochaine réunion aura lieu le lundi vingt-deux à quatorze heures trente."),
        Case(id: "fr-jardin", transcript: "Pour le jardin, il faut arroser les tomates tous les deux jours. L'arrosoir est dans la cabane, juste à côté du râteau. Fais attention au robinet du fond, il fuit un peu quand on l'ouvre trop fort. Le courrier, tu peux le poser sur la petite table de l'entrée. Si le facteur sonne pour un colis, la clé est sous le pot bleu. On rentre dimanche soir vers vingt-deux heures."),
        // Le mot mal entendu ne s'éclaire qu'aux phrases suivantes : la correction par phrases peut le laisser.
        Case(id: "fr-indice-tardif", transcript: "Le maire était calme ce matin et on voyait très loin. Les enfants ont joué dans les vagues pendant deux heures. J'ai ramassé des coquillages avec ma nièce. Le sable était encore froid mais personne ne s'est plaint. On a pique-niqué derrière les rochers pour être à l'abri du vent. Demain on prendra le bateau jusqu'à la petite île."),
        Case(id: "fr-accords", transcript: "Les deux infirmières du service arrivent à sept heures. Elles vérifie d'abord les dossiers, puis les chambres. Ensuite le docteur passe avec son interne. Il note les traitements et il demande les analyses. Vers dix heures, elles prépare les sorties de la journée. Les familles peuvent venir à partir de treize heures."),
        Case(id: "fr-liste-fin", transcript: "Pour samedi, je m'occupe de la musique et des boissons. On sera une quinzaine, peut-être un peu plus si les cousins viennent. Il nous manque encore quelques affaires pour la table. Il faut des assiettes en carton, des serviettes, des gobelets et une grande nappe. Je passe au magasin demain matin avant d'aller au travail."),
        Case(id: "fr-equipe", transcript: "Bonjour à tous, un petit point avant les vacances. Le nouveau planning est affiché dans la salle de pause depuis hier. Regardez bien vos horaires parce que deux équipes ont été inversées. Euh pour les clés du local, elles restent chez le gardien et pas dans le tiroir du bureau. La machine à café est en panne, le réparateur passe mardi entre neuf heures et midi. En attendant, il y a une bouilloire et du thé dans le placard du haut. Côté commandes, le client de Nantes a confirmé pour trois cent cinquante pièces. Il faut donc prévoir les cartons et le transporteur avant le vingt. Samira s'occupe des étiquettes et Paul du camion. Si quelqu'un voit une erreur dans le stock, il la note sur la feuille rouge et il me prévient par message. Pensez aussi à fermer les fenêtres le soir parce que l'alarme s'est déclenchée deux fois la semaine dernière. Bonnes fêtes à tous et à l'année prochaine."),
        Case(id: "fr-ecole", transcript: "Tu as vu le message de l'école ? Ils demandent une autorisation pour la sortie au musée. Je l'ai signée et je l'ai mise dans le cartable de Zoé. Il faut aussi prévoir un pique-nique sans boisson gazeuse. Pour la piscine, j'ai retrouvé son bonnet mais pas ses lunettes. Est-ce que tu peux passer en acheter ce soir ? Je finis à dix-neuf heures donc je serai pas rentrée avant toi."),
        Case(id: "en-contract", language: .english, transcript: "Hi Daniel, thanks for the quick reply. I went through the contract this morning and most of it looks fine. The only thing that worries me is the cancellation clause on page four. We usually ask for thirty days, and they wrote ninety. Could you call them and see if they can change it? Also, the invoice for last month still hasn't arrived. Let me know if you need anything else from my side before Friday."),
        Case(id: "en-trip", language: .english, transcript: "We left the house at six to avoid the traffic. After an hour the car started making a strange noise. My brother thought it was the belt, but it was just a bottle rolling under the seat. We laughed about it for the rest of the trip. The cabin was smaller than in the pictures, but the view was amazing. We're already planning to go back in October."),
    ]

    private struct Result: Sendable {
        var id: String
        var whole: String, joined: String?
        var wholeMs: Int, lastMs: Int
        var kept: Int, calls: Int
        var cost: Double
    }

    func testSentencesCorrectedApartReadLikeOneCorrection() async throws {
        let env = ProcessInfo.processInfo.environment
        try XCTSkipUnless(env["WISPAD_LIVE_TESTS"] == "1", "Test réseau réservé à scripts/live-test.sh.")
        let deepSeek = env["WISPAD_LIVE_DEEPSEEK_KEY"] ?? ""
        try XCTSkipUnless(!deepSeek.isEmpty, "Aucune clé de test DeepSeek.")
        // Dix appels au plus par dictée ; neuf sur dix coûtent moins de 0,0003 $ (mesuré le 22 décembre 2026).
        let reserved = Double(Self.cases.count) * 0.003
        let ledger = SpendLedger.wispadDefault()
        try ledger.reserve(reserved)
        var results: [Result] = []
        for batch in stride(from: 0, to: Self.cases.count, by: 4) {
            await withTaskGroup(of: Result.self) { group in
                for item in Self.cases[batch..<min(batch + 4, Self.cases.count)] { group.addTask { await Self.run(item, key: deepSeek) } }
                for await result in group { results.append(result) }
            }
        }
        try ledger.settle(reserved: reserved, actual: results.reduce(0) { $0 + $1.cost })
        for result in results.sorted(by: { $0.id < $1.id }) {
            let joined = result.joined ?? "(refusé)"
            print("SEGMENTS \(result.id) entier=\(result.wholeMs) ms fin=\(result.lastMs) ms figées=\(result.kept) appels=\(result.calls)"
                + " blocs=\(Self.blocks(result.whole))/\(Self.blocks(joined)) écarts=\(TranscriptEquivalence.differingWords(result.whole, joined))")
            print("  A \(result.whole.replacingOccurrences(of: "\n", with: " ⏎ "))")
            print("  B \(joined.replacingOccurrences(of: "\n", with: " ⏎ "))")
        }
        let wholes = results.map(\.wholeMs).sorted(), lasts = results.map(\.lastMs).sorted()
        print("SEGMENTS médiane entier=\(wholes[wholes.count / 2]) ms fin=\(lasts[lasts.count / 2]) ms ; coût \(String(format: "%.4f", results.reduce(0) { $0 + $1.cost })) $")
        XCTAssertTrue(results.allSatisfy { $0.joined != nil }, "Le garde-fou refuse un assemblage.")
        XCTAssertLessThan(lasts[lasts.count / 2], wholes[wholes.count / 2], "Les dernières phrases devraient coûter moins d'attente que tout le texte.")
    }

    private static func blocks(_ text: String) -> Int { text.components(separatedBy: "\n\n").count }

    /// La dictée entière, puis phrase par phrase comme pendant la parole ; `lastMs` : ce qu'on attend après l'arrêt.
    private static func run(_ item: Case, key: String) async -> Result {
        var speech = SpeechRequest(provider: .xai, liveModel: "", fileModel: "", apiKey: "", language: item.language, keyterms: [], prompt: "", cleanupKey: key)
        let request = CorrectionRequest(transcript: item.transcript, language: item.language)
        let began = Date()
        let whole = await TextCleaner.clean(transcript: item.transcript, request: request, speech: speech, enabled: true)
        let wholeMs = Int(Date().timeIntervalSince(began) * 1_000)
        var cost = whole.usage?.costUSD ?? 0, calls = 0

        speech.isPassage = true
        func correct(_ source: String, after before: String) async -> String? {
            let outcome = await TextCleaner.clean(transcript: source, request: request.passage(source, after: before), speech: speech, enabled: true)
            cost += outcome.usage?.costUSD ?? 0
            calls += 1
            return outcome.draft
        }
        var stable = StableSegments(), drafts: [String: String] = [:]
        for end in StableSegments.sentenceEnds(in: item.transcript) + [item.transcript.endIndex] {
            let said = String(item.transcript[..<end])
            guard let segment = stable.settle(said) else { continue }
            let before = stable.pieces(of: said).prefix { $0 != .frozen(segment) }.map(\.text).joined(separator: " ")
            if let draft = await correct(segment.source, after: before) {
                drafts[segment.source] = draft
                stable.confirm(segment.id)
            } else {
                stable.release(segment.id)
            }
        }
        let stopped = Date()
        var passages: [(source: String, draft: String?)] = [], before = ""
        for piece in stable.pieces(of: item.transcript) {
            let draft = if let known = drafts[piece.text] { known as String? } else { await correct(piece.text, after: before) }
            passages.append((piece.text, draft))
            before += (before.isEmpty ? "" : " ") + piece.text
        }
        let joined = await TextCleaner.join(passages, request: request)
        return Result(id: item.id, whole: whole.text, joined: joined, wholeMs: wholeMs, lastMs: Int(Date().timeIntervalSince(stopped) * 1_000),
                      kept: stable.segments.count, calls: calls, cost: cost)
    }
}
