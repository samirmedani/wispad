import AppKit
import Foundation
import Testing
@testable import WispadApp
@testable import WispadCore

/// Aide et retours : les mêmes liens dans Réglages, le menu de la barre et le menu Aide. Aucune page n'est ouverte ici.
@MainActor
struct HelpPagesTests {
    @Test func settingsOfferThreeLinksToGitHub() {
        #expect(HelpPage.allCases.map(\.title) == ["Signaler un problème", "Proposer une idée", "Poser une question"])
        #expect(HelpPage.reportProblem.url.absoluteString.hasPrefix("https://github.com/samirmedani/wispad/issues/new?template=bug.yml&"))
        #expect(HelpPage.proposeIdea.url == FeedbackLinks.ideasURL)
        #expect(HelpPage.askQuestion.url == FeedbackLinks.questionsURL)
    }

    /// Menu Aide : le site, le ticket de bug et l'idée, chacun relié à une méthode du délégué de l'app.
    @Test func helpMenuOffersTheSiteTheBugReportAndTheIdea() throws {
        let help = MainMenu.help()
        #expect(help.title == "Aide")
        let items = help.items.filter { !$0.isSeparatorItem }
        #expect(items.map(\.title) == ["Site de Wispad", "Signaler un problème", "Proposer une idée"])
        #expect(FeedbackLinks.websiteURL.absoluteString == "https://yatofix.com/wispad")
        let delegate = AppDelegate()
        for item in items {
            let action = try #require(item.action)
            #expect(delegate.responds(to: action), "\(item.title)")
        }
    }
}
