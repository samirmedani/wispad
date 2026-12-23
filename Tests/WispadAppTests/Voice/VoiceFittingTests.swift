import Foundation
import LocalVoice
import os
import Testing
@testable import WispadApp
@testable import WispadCore

/// La lecture qui adapte Wispad à une voix, sans micro ni modèle : le son est simulé, et le texte entendu écrit d'avance.
@MainActor
@Suite("Adapter Wispad à une voix", .serialized)
struct VoiceFittingTests {
    @MainActor
    final class Fixture {
        let model: AppModel
        let heard = OSAllocatedUnfairLock(initialState: "")
        let audio = OSAllocatedUnfairLock<[EndAudio]>(initialState: [])

        init(language: DictationLanguage = .french, words: [String] = []) throws {
            let heard = heard
            var settings = Snapshot.existing
            (settings.voiceSource, settings.language) = (.mac, language)
            let permissions = PermissionReading(microphone: .authorized, keyboard: .all, launchAtLogin: false)
            let audio = audio
            model = try Snapshot.model(settings, permissions: permissions, voice: {
                FakeVoice.engine(in: $0, ready: [.precise], text: heard.withLock { $0 })
            }, reading: {
                let capture = EndAudio()
                audio.withLock { $0.append(capture) }
                return capture
            })
            model.followVoice()
            model.addTerms(words)
        }

        /// Lit le texte à l'écran ; `wrong` : ce que le modèle entend à la place d'un mot.
        func read(_ wrong: [String: String] = [:]) async throws {
            let fitting = try #require(model.voiceFitting)
            try await read(text: wrong.reduce(fitting.sentences.joined(separator: " ")) { $0.replacingOccurrences(of: $1.key, with: $1.value) })
        }

        func read(text: String) async throws {
            let fitting = try #require(model.voiceFitting)
            heard.withLock { $0 = text }
            fitting.listen()
            for _ in 0..<2_000 where fitting.microphone != .listening { try await Task.sleep(for: .milliseconds(2)) }
            audio.withLock { $0.last }?.speak(1)
            fitting.finishReading()
            for _ in 0..<2_000 where fitting.microphone != .closed { try await Task.sleep(for: .milliseconds(2)) }
            #expect(fitting.microphone == .closed)
        }
    }

    @Test func aWordMissedTwiceBecomesAFix() async throws {
        let f = try Fixture()
        f.model.fitVoice()
        let fitting = try #require(f.model.voiceFitting)
        fitting.begin()
        #expect(fitting.passages.map(\.subject) == [.familiar, .work, .tech])
        try await f.read(["dinguerie": "dinguerille", "chelou": "cheloupe"])
        #expect(fitting.stage == .reading(1))
        try await f.read()
        try await f.read(["pull": "poule"])
        #expect(fitting.stage == .again && fitting.sentencesToRepeat.count == 1, "deux mots ratés, une seule phrase")
        try await f.read(["dinguerie": "dinguerille"])
        #expect(fitting.stage == .result && fitting.fixes == [VoiceFix(heard: "dinguerille", meant: "dinguerie")])
        #expect(fitting.confusions.map(\.heard) == ["poule"])
        #expect(f.model.settings.voiceFixes.isEmpty, "rien ne change avant l'accord")
        fitting.save()
        #expect(f.model.voiceFitting == nil)
        #expect(f.model.asMeant("Ce gâteau est une dinguerille.") == "Ce gâteau est une dinguerie.")
        f.model.forget(VoiceFix(heard: "dinguerille", meant: "dinguerie"))
        #expect(f.model.asMeant("Ce gâteau est une dinguerille.") == "Ce gâteau est une dinguerille.")
    }

    @Test func aGoodReadingEndsWithoutASecondOne() async throws {
        let f = try Fixture(language: .english)
        f.model.fitVoice()
        let fitting = try #require(f.model.voiceFitting)
        fitting.begin()
        for _ in fitting.passages { try await f.read() }
        #expect(fitting.stage == .result && fitting.fixes.isEmpty && fitting.confusions.isEmpty)
    }

    @Test func ownWordsAreReadFirstAndKeptOnlyWithConsent() async throws {
        let f = try Fixture(words: ["Ravenswood"])
        f.model.fitVoice()
        let fitting = try #require(f.model.voiceFitting)
        #expect(fitting.ownDraft == "Ravenswood")
        fitting.ownDraft = "Ravenswood, Quelmont, quelmont, "
        fitting.begin()
        #expect(fitting.passages.first?.subject == .own && fitting.passages[0].sentences.count == 2)
        #expect(fitting.newTerms == ["Quelmont"])
        for _ in fitting.passages { fitting.skip() }
        #expect(fitting.stage == .result && f.model.dictionary.count == 1)
        fitting.save()
        #expect(f.model.dictionary.map(\.term).contains("Quelmont"))
    }

    @Test func anotherTextIsReadAgain() async throws {
        let f = try Fixture()
        f.model.fitVoice()
        let fitting = try #require(f.model.voiceFitting)
        fitting.begin()
        try await f.read(text: "Bonjour à tous, voici la météo de la semaine.")
        #expect(fitting.stage == .reading(0) && fitting.problem != nil)
        try await f.read()
        #expect(fitting.stage == .reading(1) && fitting.problem == nil)
    }

    /// Fermée en pleine lecture : le micro est rendu, l'enregistrement effacé, rien n'est appris.
    @Test func closingLeavesNothingBehind() async throws {
        let f = try Fixture()
        f.model.fitVoice()
        let fitting = try #require(f.model.voiceFitting)
        fitting.begin()
        fitting.listen()
        for _ in 0..<2_000 where fitting.microphone != .listening { try await Task.sleep(for: .milliseconds(2)) }
        let file = try #require(f.audio.withLock { $0.last }?.stop().url)
        #expect(FileManager.default.fileExists(atPath: file.path))
        fitting.close()
        #expect(fitting.microphone == .closed && f.model.voiceFitting == nil && f.model.settings.voiceFixes.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: file.deletingLastPathComponent().path))
    }

    @Test func offeredOnlyWhenTheVoiceStaysHere() throws {
        #expect(try Fixture().model.canFitVoice)
        #expect(try !Fixture(language: .german).model.canFitVoice)
        let online = try Fixture()
        online.model.settings.voiceSource = .online
        online.model.fitVoice()
        #expect(!online.model.canFitVoice && online.model.voiceFitting == nil)
    }

    @Test("La lecture se dessine à chaque étape")
    func screens() async throws {
        let f = try Fixture()
        f.model.fitVoice()
        let fitting = try #require(f.model.voiceFitting)
        fitting.ownDraft = "Ravenswood, Quelmont"
        try await draw("lecture-accueil", fitting, f.model)
        fitting.begin()
        try await draw("lecture-texte", fitting, f.model)
        try await f.read(text: "Bonjour.")
        try await draw("lecture-perdue", fitting, f.model)
        fitting.skip()
        try await f.read(["dinguerie": "dinguerille", "chelou": "cheloupe"])
        try await f.read()
        try await f.read(["Vercel": "Verselo", "pull": "poule"])
        try await draw("lecture-encore", fitting, f.model)
        try await f.read(["dinguerie": "dinguerille", "Vercel": "Verselo"])
        try await draw("lecture-resultat", fitting, f.model)
        #expect(fitting.fixes.count == 2)
        fitting.save()
        for dark in Snapshot.appearances {
            #expect(await Snapshot.settled("lecture-reglages-\(dark ? "sombre" : "clair")", size: CGSize(width: 664, height: 620), dark: dark, after: .milliseconds(300)) {
                SettingsPaneView(pane: .engines).environment(f.model)
            } != nil)
        }
    }

    private func draw(_ name: String, _ fitting: VoiceFitting, _ model: AppModel) async throws {
        for dark in Snapshot.appearances {
            #expect(await Snapshot.settled("\(name)-\(dark ? "sombre" : "clair")", size: CGSize(width: 560, height: 440), dark: dark, after: .milliseconds(300)) {
                VoiceFittingSheet(fitting: fitting).environment(model)
            } != nil)
        }
    }
}
