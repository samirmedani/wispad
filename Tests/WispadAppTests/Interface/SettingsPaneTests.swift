import Foundation
import Testing
@testable import WispadApp
@testable import WispadCore

/// Ce que les volets de réglages disent et enregistrent.
@MainActor
@Suite("Réglages")
struct SettingsPaneTests {
    // MARK: Écriture

    @Test("Chaque façon d'écrire une date se lit telle qu'elle sera écrite")
    func dates() {
        let format = DictationDateFormat()
        #expect(DateWriting.choices(english: false).map { $0.sample(format, english: false) }
            == ["24/10/2026", "10/24/2026", "2026-10-24", "24 octobre 2026"])
        #expect(DateWriting.choices(english: true).map { $0.sample(format, english: true) }
            == ["24/10/2026", "10/24/2026", "2026-10-24", "October 24, 2026", "24 October 2026"])
    }

    @Test("Le réglage enregistré retrouve toujours son choix dans la liste", arguments: [true, false])
    func storedDates(english: Bool) {
        let choices = Set(DateWriting.choices(english: english))
        for order in DictationDateFormat.Order.allCases {
            for inWords in [true, false] {
                let format = DictationDateFormat(order: order, monthInWords: inWords)
                let choice = DateWriting(format, english: english)
                #expect(choices.contains(choice), "\(order) \(inWords)")
                #expect(choice.sample(format, english: english) == format.date(day: 24, month: 10, year: 2026, english: english))
            }
        }
    }

    @Test("Les heures : le choix s'applique et se relit")
    func clocks() {
        #expect(ClockWriting.allCases.map(\.sample).count == Set(ClockWriting.allCases.map(\.sample)).count)
        for start in ClockWriting.allCases {
            for choice in ClockWriting.allCases {
                var format = DictationDateFormat()
                start.apply(to: &format)
                choice.apply(to: &format)
                #expect(ClockWriting(format) == choice)
                #expect(format.time(hour: 14, minute: 30, english: false) == choice.sample)
            }
        }
        // L'heure anglaise sur 24 h n'est pas perdue en changeant l'écriture française.
        var format = DictationDateFormat(clock: .twentyFourHour)
        ClockWriting.colon.apply(to: &format)
        #expect(format.clock == .twentyFourHour)
    }

    @Test("L'exemple est écrit avec les réglages du moment")
    func sample() {
        var settings = AppSettings()
        settings.language = .french
        func text(_ pieces: [SaidAndWritten.Piece]) -> String { pieces.map(\.text).joined() }
        let plain = WritingSample.make(settings)
        #expect(text(plain.said).hasPrefix("Euh, je suis rentré"))
        #expect(text(plain.written) == "Je suis rentré le 03/11 à 14h30, et je n'ai pas reçu les 2\u{202F}500\u{A0}€.")
        settings.speakerAgreement = .feminine
        #expect(text(WritingSample.make(settings).written).hasPrefix("Je suis rentrée le "))
        settings.language = .english
        let english = WritingSample.make(settings)
        #expect(text(english.said).contains("November third") && !text(english.written).contains("Um,"))
    }

    // MARK: Confidentialité

    @Test("Avec la voix de ce Mac et sans relecture, rien de dicté ne sort")
    func nothingLeaves() throws {
        var settings = Snapshot.existing
        settings.voiceSource = .mac
        settings.cleanupEnabled = false
        let trips = DataTrip.current(try Snapshot.model(settings))
        #expect(trips.map(\.kind) == [.voice, .text, .history, .keys, .downloads])
        #expect(trips.filter { $0.destination != nil }.map(\.kind) == [.downloads])
    }

    @Test("En ligne, chaque destinataire est nommé")
    func everyoneIsNamed() throws {
        let model = try Snapshot.model(keys: SettingsSnapshotTests.keys)
        let trips = Dictionary(uniqueKeysWithValues: DataTrip.current(model).map { ($0.kind, $0) })
        #expect(trips[.voice]?.destination == "xAI")
        #expect(trips[.voice]?.detail.contains("OpenAI") == true)
        #expect(trips[.text]?.destination == "DeepSeek")
        #expect(trips[.text]?.detail.contains("OpenAI prend la suite") == true)
        #expect(trips[.text]?.detail.contains("conversation") == false)
        model.settings.useWindowContext = true
        #expect(DataTrip.current(model).first { $0.kind == .text }?.detail.contains("conversation") == true)
    }

    @Test("Un modèle local relit sans rien envoyer")
    func localProofreader() throws {
        var settings = Snapshot.existing
        settings.cleanupChoice = CleanupChoice(rawValue: "\(CleanupModel.localAccount)/gemma") ?? .off
        settings.localModelURL = "http://127.0.0.1:11434"
        let text = DataTrip.current(try Snapshot.model(settings)).first { $0.kind == .text }
        #expect(text?.destination == nil)
    }

    @Test("Durées et tailles : la valeur en place reste proposée")
    func retention() {
        #expect(PrivacyPane.durations(including: 24) == [1, 6, 24, 72, 168, 336])
        #expect(PrivacyPane.durations(including: 10).contains(10))
        #expect(PrivacyPane.sizes(including: 250).contains(250) && PrivacyPane.sizes(including: 330).contains(330))
        #expect(PrivacyPane.duration(1).contains("1") && PrivacyPane.duration(24).contains("24") && PrivacyPane.duration(72).contains("3"))
    }

    // MARK: Dictée

    @Test("L'essai du micro dit s'il entend, et se referme")
    func microphoneTest() async {
        let test = MicrophoneTest()
        let meter = FakeMeter()
        test.makeMeter = { meter }
        test.start(uid: nil)
        #expect(await settles { test.isOpen })
        #expect(test.verdict == "Dis quelques mots.")
        meter.speak()
        #expect(test.verdict == "Il t'entend bien.")
        test.stop()
        #expect(!test.isRunning && meter.stops == 1)
        // Ce qu'il a montré reste écrit ; un son tardif ne rouvre rien.
        meter.speak()
        #expect(test.verdict == "Il t'entend bien." && !test.isOpen)
    }

    @Test("Un micro qui ne s'ouvre pas le dit")
    func refusedMicrophone() async {
        final class Refused: MicrophoneMetering, @unchecked Sendable {
            func start(deviceUID: String?, onSound: @escaping @MainActor @Sendable (SoundLevel) -> Void) async throws { throw CancellationError() }
            func stop() {}
        }
        let test = MicrophoneTest()
        test.makeMeter = { Refused() }
        test.start(uid: "absent")
        #expect(await settles { !test.isRunning })
        #expect(test.verdict?.hasPrefix("Ce micro ne s'ouvre pas") == true)
    }

    // MARK: Synchro

    @Test("Le coffre porte un nom que l'on reconnaît")
    func vaultNames() {
        #expect(SyncStorage(backend: .folder, folderPath: NSHomeDirectory() + "/Library/Mobile Documents/com~apple~CloudDocs/Wispad").placeName == "iCloud Drive")
        #expect(SyncStorage(backend: .folder, folderPath: "/Volumes/Disque/Wispad").placeName == "Wispad")
    }

    // MARK: Valeurs d'origine

    @Test("Réglages d'une installation neuve")
    func defaults() {
        let settings = AppSettings()
        #expect(settings.cleanupEnabled && settings.verifyWithFile && settings.selectionCommands && settings.structureDictation)
        #expect(!settings.useWindowContext)
        #expect(settings.learnCorrections)
        #expect(settings.retention == .temporary)
        #expect(settings.muteWhileDictating && settings.muteMode == .speakersOnly)
        #expect(settings.dateFormat == DictationDateFormat(timeStyle: .compact))
        #expect(settings.dateFormat.order == .dayMonthYear && settings.dateFormat.clock == .byLanguage)
    }
}
