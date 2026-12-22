import Foundation
import Testing
@testable import WispadCore

/// « Supprimer » efface vraiment : la voix, le signalement, et le texte jusque dans les fichiers de la base.
struct DeletionTests {
    private let folder: URL

    init() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("wispad-suppression-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    private func dictation(_ id: String, _ text: String, audio: String? = nil) -> DictationRecord {
        DictationRecord(id: id, finalText: text, rawText: text, durationSeconds: 2, wordCount: 3, provider: "xai", model: "essai",
                        insertionStatus: "inserted", audioPath: audio)
    }

    @Test func onlyRecordingsNoDictationCarriesAreSwept() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let now = Date(), old = now.addingTimeInterval(-2 * 86_400)
        func file(_ name: String, modified: Date) throws -> String {
            let url = folder.appendingPathComponent(name)
            try Data([0]).write(to: url)
            try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: url.path)
            return url.path
        }
        let abandoned = try file("\(UUID().uuidString).wav", modified: old)
        let inHistory = try file("\(UUID().uuidString).wav", modified: old)
        // Dossier utilisateur renommé : la base cite l'ancien chemin.
        let moved = try file("\(UUID().uuidString).wav", modified: old)
        _ = try file("\(UUID().uuidString).wav", modified: now.addingTimeInterval(-60))
        _ = try file("entretien.wav", modified: old)
        _ = try file("\(UUID().uuidString).txt", modified: old)

        let known: Set = [inHistory, "/ancien/Audio/" + (moved as NSString).lastPathComponent]
        let orphans = AudioSweep.orphans(in: folder, known: known, untouchedSince: now.addingTimeInterval(-86_400))
        #expect(orphans.map(\.lastPathComponent) == [(abandoned as NSString).lastPathComponent])
    }

    @Test func aDeletedTextLeavesTheFilesOfTheDatabase() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let path = folder.appendingPathComponent("essai.sqlite").path
        let store = try HistoryStore(path: path)
        let secret = "Le code du portail inventé change jeudi."
        for index in 0..<200 {
            try store.insert(dictation("d\(index)", index == 90 ? secret : String(repeating: "Phrase inventée numéro \(index). ", count: 20)))
        }
        func readable() throws -> [String] {
            try ["", "-wal"].filter { suffix in
                try Data(contentsOf: URL(fileURLWithPath: path + suffix)).range(of: Data(secret.utf8)) != nil
            }
        }
        #expect(try !readable().isEmpty)
        try store.deleteDictation(id: "d90")
        try store.emptyJournal()
        #expect(try readable().isEmpty)

        // Tout l'historique : la place revient aussi au disque.
        let size = { try FileManager.default.attributesOfItem(atPath: path)[.size] as? Int ?? 0 }
        let before = try size()
        try store.deleteAllDictations()
        try store.compact()
        #expect(try size() < before / 2)
        #expect(try store.dictations().isEmpty)
    }

    @Test func aDeletionFromAnotherDeviceNamesTheRecordingToErase() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = try HistoryStore(path: ":memory:")
        try store.insert(dictation("avec-voix", "Arroser les tomates.", audio: "/tmp/fictif.wav"))
        let later = Date().timeIntervalSince1970 + 60
        func deletion(_ id: String) -> SyncDictation {
            SyncDictation(id: id, createdAt: later, updatedAt: later, deletedAt: later, finalText: "", rawText: "", durationSeconds: 0,
                          wordCount: 0, provider: "", model: "", insertionStatus: "deleted", sourceDeviceId: "b", sourceDeviceName: "B",
                          sourceDevicePlatform: "macos")
        }
        let delta = SyncDelta(deviceId: "b", deviceName: "B", devicePlatform: "macos", sequence: 1,
                              dictations: [deletion("avec-voix"), deletion("jamais-recue")])
        let changes = try store.applyRemoteDelta(delta, peerDeviceID: "b", sequence: 1)
        #expect(changes.deleted == [DeletedDictation(id: "avec-voix", audioPath: "/tmp/fictif.wav")])
        #expect(changes.dictations == 1)
    }

    /// L'identifiant peut venir d'un autre appareil : il ne sort jamais du dossier des signalements.
    @Test func aReportIsErasedWithoutTouchingAnythingElse() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let reports = folder.appendingPathComponent("signalements"), voice = folder.appendingPathComponent("voix.wav")
        try Data([1]).write(to: voice)
        func report(_ id: String) -> ErrorReport {
            ErrorReport(dictationID: id, dictatedAt: Date(), expected: "Arroser les tomates.", heard: "Arroser les tomettes.",
                        written: "Arroser les tomettes.", language: "fr", provider: "xai", model: "essai", durationSeconds: 2)
        }
        try ErrorReportArchive.save(report("A"), audio: voice, in: reports)
        try ErrorReportArchive.save(report("B"), audio: voice, in: reports)
        try ErrorReportArchive.remove(dictationID: "A", in: reports)
        #expect(ErrorReportArchive.all(in: reports).map(\.report.dictationID) == ["B"])
        #expect(!FileManager.default.fileExists(atPath: reports.appendingPathComponent("A").path))
        try ErrorReportArchive.remove(dictationID: "jamais-signalee", in: reports)
        for unsafe in ["", ".", "..", "../voix.wav", "../signalements"] {
            try ErrorReportArchive.remove(dictationID: unsafe, in: reports)
            #expect(throws: CocoaError.self) { try ErrorReportArchive.save(report(unsafe), audio: nil, in: reports) }
        }
        #expect(FileManager.default.fileExists(atPath: voice.path) && ErrorReportArchive.all(in: reports).count == 1)
    }
}
