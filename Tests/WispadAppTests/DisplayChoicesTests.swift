import Foundation
import Testing
@testable import WispadApp
@testable import WispadCore

/// Ce que l'app rouvre et ce qu'elle montre : écran, volet, période. Lus de façon tolérante, sur des préférences
/// temporaires, jamais les vraies.
@MainActor
struct DisplayChoicesTests {
    private func decode(_ json: String) throws -> AppSettings {
        try JSONDecoder().decode(AppSettings.self, from: Data(json.utf8))
    }

    @Test func unknownChoicesFallBackAlone() throws {
        let settings = try decode(#"{"mainTab": "ecran-futur", "settingsPane": 4, "statisticsSpan": "year", "showInDock": false, "learnCorrections": false}"#)
        #expect(settings.mainTab == .dictations)
        #expect(settings.settingsPane == .general)
        #expect(settings.statisticsSpan == .year)
        #expect(!settings.showInDock && !settings.learnCorrections)
        // Ancien bloc : tout est visible, comme pour une nouvelle installation.
        let old = try decode(#"{"provider": "openai", "lastSection": "profile"}"#)
        #expect(old.mainTab == .dictations && old.showInDock && old.showsBubble && old.provider == .openAI)
    }

    @Test func choicesSurviveARelaunch() throws {
        let suite = "wispad-display-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        var settings = AppSettings.load(from: defaults)
        settings.mainTab = .statistics
        settings.settingsPane = .bubble
        settings.statisticsSpan = .all
        settings.showsBubble = false
        settings.save(to: defaults)
        #expect(AppSettings.load(from: defaults) == settings)
    }

    /// Le modèle retient ce qu'on ouvre et le demande à la fenêtre ; sans précision, c'est le dernier endroit vu.
    @Test func openingRemembersWhere() throws {
        let model = try Snapshot.model()
        var opened: [Destination] = []
        model.onOpen = { opened.append($0) }
        model.open(.main(.statistics))
        model.openSettings(.engines)
        model.open(.main(nil))
        #expect(opened == [.main(.statistics), .settings(.engines), .main(nil)])
        #expect(model.settings.mainTab == .statistics && model.settings.settingsPane == .engines)
    }

    @Test func launchArgumentsKeepTheirOldNames() {
        func destination(_ arguments: String...) -> Destination? { Destination(arguments: ["Wispad"] + arguments) }
        #expect(destination("--section", "home") == .main(.dictations))
        #expect(destination("--section", "usage") == .main(.statistics))
        #expect(destination("--section", "providers") == .settings(.engines))
        #expect(destination("--section", "settings") == .settings(nil))
        #expect(destination("--section", "permissions") == .settings(.permissions))
        #expect(destination("--section", "inconnue") == nil)
        #expect(destination("--section") == nil && destination() == nil)
        // Après une mise à jour, rien ne s'ouvre devant l'utilisateur.
        #expect(destination("--section", "home", "--updated") == nil)
    }
}
