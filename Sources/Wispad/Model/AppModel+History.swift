import Foundation
import WispadCore

/// Dictées gardées sur ce Mac : lecture, suppression, audio, erreurs signalées.
extension AppModel {
    func reloadHistory() {
        do { history = try store.dictations() } catch { Self.storageLog.error("lecture de l'historique impossible") }
        if let id = historyPlayer.recordID, history.first(where: { $0.id == id })?.audioPath == nil {
            historyPlayer.close()
        }
    }

    /// Ajoute ou remplace une dictée en mémoire sans relire toute la table SQLite, en gardant l'ordre chronologique décroissant.
    func upsertHistoryRecord(_ record: DictationRecord) {
        var updated = history
        if let existing = updated.firstIndex(where: { $0.id == record.id }) {
            updated[existing] = record
        } else {
            let index = updated.firstIndex { $0.createdAt <= record.createdAt } ?? updated.endIndex
            updated.insert(record, at: index)
        }
        history = updated
        if let id = historyPlayer.recordID, id == record.id, record.audioPath == nil {
            historyPlayer.close()
        }
    }

    func updateHistoryDelivery(
        id: String,
        status: String,
        targetApp: String?,
        targetBundle: String?,
        usageCategory: String?,
        preserveUnknownTarget: Bool = true
    ) {
        guard let index = history.firstIndex(where: { $0.id == id }) else { return }
        var updated = history[index]
        updated.insertionStatus = status
        if !preserveUnknownTarget || targetApp != nil { updated.targetApp = targetApp }
        if !preserveUnknownTarget || targetBundle != nil { updated.targetBundle = targetBundle }
        if !preserveUnknownTarget || usageCategory != nil { updated.usageCategory = usageCategory }
        history[index] = updated
    }

    func updateHistoryTranscript(id: String, finalText: String, rawText: String, wordCount: Int, status: String) {
        guard let index = history.firstIndex(where: { $0.id == id }) else { return }
        var updated = history[index]
        updated.finalText = finalText
        updated.rawText = rawText
        updated.wordCount = wordCount
        updated.insertionStatus = status
        history[index] = updated
    }

    private func clearAudioInHistory(ids: [String]) {
        let victimSet = Set(ids)
        guard !victimSet.isEmpty else { return }
        var updated = history
        var changed = false
        for index in updated.indices where victimSet.contains(updated[index].id) {
            if updated[index].audioPath != nil || updated[index].audioExpiresAt != nil {
                updated[index].audioPath = nil
                updated[index].audioExpiresAt = nil
                changed = true
            }
        }
        if changed { history = updated }
        if let id = historyPlayer.recordID, victimSet.contains(id) {
            historyPlayer.close()
        }
    }

    func deleteHistory(_ record: DictationRecord) {
        guard confirmDeletion("suppression d'une dictée", { try store.deleteDictation(id: record.id) }) else { return }
        if historyPlayer.recordID == record.id { historyPlayer.close() }
        if let path = record.audioPath { removeLocalAudio(at: path) }
        removeReports { try ErrorReportArchive.remove(dictationID: record.id, in: reportsDirectory) }
        history.removeAll { $0.id == record.id }
        finishDeletion(of: record.createdAt)
        sync.scheduleSyncIfEnabled(model: self)
    }

    func deleteAllHistory() {
        guard confirmDeletion("suppression de l'historique", { try store.deleteAllDictations() }) else { return }
        historyPlayer.close()
        for record in history {
            if let path = record.audioPath { removeLocalAudio(at: path) }
        }
        coordinator.cancelledAudio.forget(in: audioDirectory)
        removeReports { try FileManager.default.removeItem(at: reportsDirectory) }
        history.removeAll()
        finishDeletion(of: nil)
        sync.scheduleSyncIfEnabled(model: self)
    }

    private func removeReports(_ remove: () throws -> Void) {
        do {
            try remove()
        } catch CocoaError.fileNoSuchFile {
            return
        } catch {
            statusBanner = String(localized: "Une correction gardée sur ce Mac n'a pas pu être effacée.")
        }
    }

    func removeLocalAudio(at path: String) {
        do {
            try FileManager.default.removeItem(atPath: path)
        } catch CocoaError.fileNoSuchFile {
            return
        } catch {
            statusBanner = String(localized: "Un fichier audio n’a pas pu être effacé de ce Mac.")
        }
    }

    /// Remplace le texte écrit par celui que l'utilisateur a corrigé. Ce qui a été dit reste tel quel ; les noms et les
    /// mots remplacés sont proposés au dictionnaire, comme une correction faite dans une autre app.
    @discardableResult
    func correct(_ record: DictationRecord, to text: String) -> Bool {
        let corrected = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !corrected.isEmpty else { return false }
        guard corrected != record.finalText else { return true }
        let words = WordCount.count(corrected)
        guard persist("correction d'une dictée", {
            try store.updateTranscript(id: record.id, finalText: corrected, rawText: record.rawText, wordCount: words)
        }) else {
            statusBanner = String(localized: "La correction n'a pas pu être enregistrée.")
            return false
        }
        // L'erreur et sa bonne réponse, sur ce Mac seulement : de quoi rejouer la dictée avec de prochains réglages.
        noteError(record, expected: corrected)
        updateHistoryTranscript(id: record.id, finalText: corrected, rawText: record.rawText, wordCount: words, status: record.insertionStatus)
        let candidates = CorrectionLearner.candidates(inserted: record.finalText, before: record.finalText, after: corrected,
                                                      known: dictionary.map(\.term))
        considerLearning(candidates, dictated: record.rawText, speech: speechRequest(context: nil))
        sync.scheduleSyncIfEnabled(model: self)
        statusBanner = String(localized: "Texte corrigé.")
        return true
    }

    /// Note ce qui a vraiment été dit, avec ce que Wispad a entendu et écrit et une copie de l'audio.
    @discardableResult
    func noteError(_ record: DictationRecord, expected: String) -> Bool {
        let report = ErrorReport(
            dictationID: record.id, dictatedAt: record.createdAt, expected: expected.trimmingCharacters(in: .whitespacesAndNewlines),
            heard: record.rawText, written: record.finalText, alternative: record.alternativeText,
            language: settings.language.rawValue,
            provider: record.provider, model: record.model, durationSeconds: record.durationSeconds
        )
        return persist("signalement d'une erreur") {
            try ErrorReportArchive.save(report, audio: record.audioPath.map { URL(fileURLWithPath: $0) }, in: reportsDirectory)
        }
    }

    func play(_ record: DictationRecord) {
        switch coordinator.phase {
        case .starting, .listening:
            statusBanner = String(localized: "Termine la dictée avant d'écouter un audio.")
            return
        default: break
        }
        guard let path = record.audioPath, FileManager.default.fileExists(atPath: path) else {
            historyPlayer.close()
            statusBanner = String(localized: "L'audio n'est plus disponible.")
            return
        }
        do {
            try historyPlayer.play(recordID: record.id, url: URL(fileURLWithPath: path))
        } catch {
            statusBanner = String(localized: "Lecture impossible.")
        }
    }

    static let audioPurgeQueue = BlockingQueue(label: "wispad.audio-purge", qos: .utility)

    func purgeAudio() {
        let files: [StoredAudio] = history.compactMap { record in
            guard let path = record.audioPath else { return nil }
            return StoredAudio(
                id: record.id,
                path: path,
                bytes: StoredAudio.bytes(atPath: path),
                createdAt: record.createdAt,
                expiresAt: record.audioExpiresAt
            )
        }
        let victims = RetentionPolicy.idsToDelete(
            files: files,
            now: Date(),
            maxBytes: max(1_000_000, settings.maxStorageMB * 1_048_576)
        )
        guard !victims.isEmpty else { return }
        guard confirmDeletion("purge des audios", { try store.clearAudio(ids: victims) }) else { return }
        // Audio de chaque dictée, lu une fois : chercher chaque victime dans tout l'historique était quadratique.
        let audioPaths = Dictionary(history.map { ($0.id, $0.audioPath) }, uniquingKeysWith: { first, _ in first })
        clearAudioInHistory(ids: victims)
        for id in victims {
            if let path = audioPaths[id] ?? nil {
                removeLocalAudio(at: path)
            }
        }
    }

    /// Purge les fichiers audio expirés hors du fil principal (`stat` et suppression disque sur `BlockingQueue`),
    /// puis met à jour l'historique en mémoire sans relire toute la table SQLite.
    func purgeAudioOffMain() async {
        let candidates: [(id: String, path: String, createdAt: Date, expiresAt: Date?)] = history.compactMap { record in
            guard let path = record.audioPath else { return nil }
            return (record.id, path, record.createdAt, record.audioExpiresAt)
        }
        guard !candidates.isEmpty else { return }
        let now = Date()
        let maxBytes = max(1_000_000, settings.maxStorageMB * 1_048_576)
        let victims: [String] = await Self.audioPurgeQueue.run {
            let files = candidates.map { item in
                StoredAudio(
                    id: item.id,
                    path: item.path,
                    bytes: StoredAudio.bytes(atPath: item.path),
                    createdAt: item.createdAt,
                    expiresAt: item.expiresAt
                )
            }
            return RetentionPolicy.idsToDelete(files: files, now: now, maxBytes: maxBytes)
        }
        guard !victims.isEmpty else { return }
        guard confirmDeletion("purge des audios", { try store.clearAudio(ids: victims) }) else { return }
        let audioPaths = Dictionary(history.map { ($0.id, $0.audioPath) }, uniquingKeysWith: { first, _ in first })
        let pathsToDelete = victims.compactMap { audioPaths[$0] ?? nil }
        clearAudioInHistory(ids: victims)
        let failed = await Self.audioPurgeQueue.run {
            var hadError = false
            for path in pathsToDelete {
                do {
                    try FileManager.default.removeItem(atPath: path)
                } catch CocoaError.fileNoSuchFile {
                    continue
                } catch {
                    hadError = true
                }
            }
            return hadError
        }
        if failed {
            statusBanner = String(localized: "Un fichier audio n’a pas pu être effacé de ce Mac.")
        }
    }

    /// Résumé des derniers jours, en tête du journal.
    func dayDigest(now: Date = Date(), calendar: Calendar = .current) -> DayDigest {
        _ = historyRevision
        let day = calendar.startOfDay(for: now)
        if let cached = dayDigestCache, cached.day == day { return cached.digest }
        let digest = DayDigest.make(records: history, now: now, calendar: calendar)
        dayDigestCache = (day, digest)
        return digest
    }

    /// Tout l'historique, par jour.
    func historyDays() -> [DayGroup] {
        if let historyDaysCache { return historyDaysCache }
        let days = DayGroup.make(history)
        historyDaysCache = days
        return days
    }

    /// Textes finaux déjà livrés dans cette application. Relu dans l'historique, sans copie supplémentaire.
    /// L'utilisateur accepte d'envoyer plus de contexte : 5 dictées sur 30 minutes, 1 500 caractères.
    func recentDictationTexts(bundleID: String?, now: Date = Date()) -> [String] {
        RecentDictationContext.texts(in: history, bundleID: bundleID, now: now, limit: 5, maxAge: 30 * 60, maxCharacters: 1_500)
    }
}
