import Foundation
import WispadCore

/// Seuls les WAV complets nommés par l'enregistreur sont des prises. Les morceaux
/// temporaires de transcription et les chemins des autres appareils n'entrent jamais ici.
struct MeetingTake: Identifiable, Equatable {
    let id: UUID
    let url: URL
    let date: Date

    init(directory: URL, id: UUID = UUID(), date: Date = Date()) {
        self.id = id
        url = directory.appendingPathComponent("meeting-\(id.uuidString).wav")
        self.date = date
    }

    init?(file: URL) {
        let name = file.deletingPathExtension().lastPathComponent
        guard name.hasPrefix("meeting-"), let id = UUID(uuidString: String(name.dropFirst(8))),
              file.lastPathComponent == "meeting-\(id.uuidString).wav",
              let info = try? file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .creationDateKey, .fileSizeKey]),
              info.isRegularFile == true, info.isSymbolicLink == false, (info.fileSize ?? 0) > 44 else { return nil }
        self.init(directory: file.deletingLastPathComponent(), id: id, date: info.creationDate ?? .distantPast)
    }
}

extension AppModel {
    var meetingDirectory: URL { supportURL.appendingPathComponent("MeetingsAudio", isDirectory: true) }

    /// Ne lance ni transcription ni synchronisation. Après un arrêt entre le COMMIT et
    /// l'effacement, terminer seulement le ménage. Une prise sans note reste récupérable.
    func restoreMeetingAudio() {
        guard !isRecordingMeeting else { return }
        let fm = FileManager.default
        do {
            let entries = try store.meetingAudio()
            let files = fm.fileExists(atPath: meetingDirectory.path)
                ? try fm.contentsOfDirectory(at: meetingDirectory, includingPropertiesForKeys: [.creationDateKey, .fileSizeKey])
                : []
            var available = Dictionary(uniqueKeysWithValues: files.compactMap(MeetingTake.init(file:)).map { ($0.id, $0) })
            let known = Set(meetings.map(\.id))
            var pending: [String: [MeetingTake]] = [:]
            var cleanupFailed = false
            for entry in entries {
                let url = MeetingTake(directory: meetingDirectory, id: entry.id).url
                if entry.finished {
                    available.removeValue(forKey: entry.id)
                    do {
                        if fm.fileExists(atPath: url.path) {
                            guard try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
                                cleanupFailed = true
                                continue
                            }
                            try fm.removeItem(at: url)
                        }
                        try store.forgetMeetingAudio(entry.id)
                    } catch { cleanupFailed = true }
                } else if known.contains(entry.meetingID), let take = available.removeValue(forKey: entry.id) {
                    pending[entry.meetingID, default: []].append(take)
                } else if !fm.fileExists(atPath: url.path) {
                    do { try store.forgetMeetingAudio(entry.id) } catch { cleanupFailed = true }
                }
            }
            if cleanupFailed { meetingFeedback = String(localized: "Un fichier audio n’a pas pu être effacé de ce Mac.") }
            pendingMeetingAudio = pending
            unassignedMeetingAudio = available.values.sorted { $0.date < $1.date }
        } catch {
            meetingFeedback = String(localized: "Impossible de vérifier les enregistrements locaux. Réessaie dans un instant.")
        }
    }

    func recoverMeetingAudio(_ take: MeetingTake) -> String? {
        guard unassignedMeetingAudio.contains(take), !isRecordingMeeting else { return nil }
        let formatted = take.date.formatted(.dateTime.day().month(.abbreviated).hour().minute().locale(appLocale))
        let meeting = MeetingRecord(title: String(localized: "Réunion du \(formatted)"), createdAt: take.date, updatedAt: Date())
        guard persist("récupération d'une prise", { try store.upsertMeeting(meeting, attaching: take.id) }) else {
            meetingFeedback = String(localized: "L'enregistrement local a échoué.")
            return nil
        }
        reloadMeetings()
        sync.scheduleSyncIfEnabled(model: self)
        return meeting.id
    }

    @discardableResult
    func commitMeetingTranscript(_ text: String, take: MeetingTake, duration: TimeInterval, meetingID: String) -> Bool {
        let piece = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !piece.isEmpty else {
            meetingFeedback = String(localized: "La nouvelle transcription est vide. L'audio est conservé.")
            return false
        }
        guard persist("transcription de la réunion", {
            try store.finishMeetingAudio(take.id, meetingID: meetingID, text: piece, duration: duration)
        }) else {
            meetingFeedback = String(localized: "L'enregistrement local a échoué. L'audio est conservé.")
            return false
        }
        meetingFeedback = String(localized: "Transcription terminée.")
        reloadMeetings()
        sync.scheduleSyncIfEnabled(model: self)
        return true
    }
}
