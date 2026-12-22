import SwiftUI
import Testing
@testable import WispadApp
@testable import WispadCore

@MainActor
@Suite("Images de la fenêtre principale", .serialized)
struct MainSnapshotTests {
    @Test("Les statistiques se dessinent, clair, sombre et étroit")
    func statistics() async throws {
        let model = try Demo.model(days: 60)
        for dark in Snapshot.appearances {
            let image = await Snapshot.settled("statistiques-\(dark ? "sombre" : "clair")", size: CGSize(width: 980, height: 900), dark: dark) {
                StatisticsPage().environment(model)
            }
            #expect(image != nil)
        }
        await Snapshot.settled("statistiques-etroit", size: CGSize(width: 560, height: 1_000)) { StatisticsPage().environment(model) }
    }

    @Test("Le dictionnaire se range par lettre")
    func dictionary() async throws {
        let model = try Demo.model()
        model.addTerms(Snapshot.isEnglish
            ? ["Emma", "TestFlight", "PostgreSQL", "Siobhan", "Reykjavik", "Figma", "Kubernetes", "Odoo", "Notion", "Zoe", "Brontë", "drywall",
               "escrow", "Joaquín", "SwiftUI", "Lisbon", "GitHub", "Tailscale", "Grafana", "Worcester", "RevenueCat", "Hermione", "42 Cannes"]
            : ["Camille", "TestFlight", "PostgreSQL", "carte grise", "Élodie", "Nouakchott", "Figma", "Kubernetes", "Odoo", "Notion", "Émile Zola",
               "RevenueCat", "Zoé", "devis", "placoplâtre", "Bretagne", "Saint-Malo", "SwiftUI", "Loïc", "GitHub", "Tailscale", "Grafana", "42 Cannes"])
        model.learn([LearnedTerm(term: "OpenTofu", judge: DictionaryJudge(kind: .correctionModel, provider: "Test", model: "test"))])
        for dark in Snapshot.appearances {
            await Snapshot.settled("dictionnaire-\(dark ? "sombre" : "clair")", size: CGSize(width: 980, height: 900), dark: dark) {
                DictionaryPage().environment(model)
            }
        }
        await Snapshot.settled("dictionnaire-vide", size: CGSize(width: 760, height: 460)) { DictionaryPage().environment(try! Snapshot.model()) }
    }

    @Test("L'image à partager ne contient que des chiffres")
    func shareCard() {
        let card = ShareCard(words: 128_450, saved: 133_000, values: [3, 8, 5, 12, 9, 14, 4, 2, 11, 16, 12, 18, 9, 21])
        #expect(card.image() != nil)
        Snapshot.render("carte-partage", size: ShareCard.size, scale: 1) { card }
    }
}
