import SwiftUI
import Testing
@testable import WispadApp
@testable import WispadCore

@MainActor
@Suite("Images du journal", .serialized)
struct DictationsSnapshotTests {
    @Test("Le journal se dessine, clair et sombre, large et étroit")
    func journal() throws {
        let model = try Demo.model()
        for dark in Snapshot.appearances {
            let image = Snapshot.render("journal-\(dark ? "sombre" : "clair")", size: CGSize(width: 980, height: 860), dark: dark, settle: 0.3) {
                DictationsPage(feed: DictationsFeed()).environment(model)
            }
            #expect(image != nil)
        }
        Snapshot.render("journal-etroit", size: CGSize(width: 560, height: 760), settle: 0.3) {
            DictationsPage(feed: DictationsFeed()).environment(model)
        }
    }

    @Test("Une dictée ouverte montre sa voix, les mots dits et les mots écrits")
    func openDictation() async throws {
        let model = try Demo.model()
        let record = try #require(model.history.first { $0.audioPath != nil && !$0.finalText.isEmpty })
        for dark in Snapshot.appearances {
            await Snapshot.settled("dictee-ouverte-\(dark ? "sombre" : "clair")", size: CGSize(width: 760, height: 420), dark: dark) {
                DictationRow(record: record, isOpen: true).environment(model).padding(20).frame(maxHeight: .infinity, alignment: .top).background(Palette.paper)
            }
        }
    }

    @Test("La voix sur ce Mac : proposée, puis en chemin")
    func voiceOffer() async throws {
        var offered = Snapshot.existing, moving = Snapshot.existing
        offered.voiceOfferAnswered = false
        moving.voiceMovesHere = true
        for (name, settings) in [("proposee", offered), ("en-chemin", moving)] {
            let model = try Demo.model(settings, keys: ["xai": "xai-essai"], voice: { FakeVoice.engine(in: $0, received: 630_000_000) })
            model.followVoice()
            for dark in Snapshot.appearances {
                await Snapshot.settled("journal-voix-\(name)-\(dark ? "sombre" : "clair")", size: CGSize(width: 980, height: 520), dark: dark,
                                       after: .milliseconds(300)) {
                    DictationsPage(feed: DictationsFeed()).environment(model)
                }
            }
        }
    }

    @Test("Un journal vide explique le geste")
    func emptyJournal() throws {
        let model = try Snapshot.model()
        Snapshot.render("journal-vide", size: CGSize(width: 980, height: 620), settle: 0.2) {
            DictationsPage(feed: DictationsFeed()).environment(model)
        }
    }

    @Test("La recherche surligne ce qu'elle trouve")
    func search() async throws {
        let model = try Demo.model()
        let feed = DictationsFeed()
        let word = Snapshot.isEnglish ? "mockup" : "maquette"
        feed.query = word
        await feed.refresh(model)
        #expect(feed.days(model).isEmpty == false)
        #expect(feed.days(model).allSatisfy { $0.records.allSatisfy { $0.finalText.contains(word) } })
        Snapshot.render("journal-recherche", size: CGSize(width: 980, height: 560), settle: 0.2) {
            DictationsPage(feed: feed).environment(model)
        }
    }
}
