import Foundation
import WispadCore

/// Ce que Wispad garde sur ce Mac et ce qu'il efface : voix, corrections notées, place prise par la base.
extension AppModel {
    // MARK: Suppression

    /// Ce qu'une suppression emporte, à dire avant de la confirmer ; nil : rien de plus que la dictée.
    /// - Parameter record: nil : tout l'historique.
    func deletionNote(for record: DictationRecord? = nil) -> String? {
        switch (record, sync.config.enabled) {
        case (nil, true):
            String(localized: "Tes dictées et leurs audios disparaîtront de tous tes appareils synchronisés. Ton coffre en garde une version chiffrée.")
        case (nil, false): String(localized: "Leurs audios seront effacés aussi.")
        case (_, true): String(localized: "Elle disparaîtra de tous tes appareils synchronisés.")
        case (_, false): nil
        }
    }

    /// Suppression d'un clic, confirmée seulement quand elle touche plus que ce Mac.
    func requestDeletion(of record: DictationRecord) {
        if deletionNote(for: record) == nil { deleteHistory(record) } else { pendingDeletion = record }
    }

    /// Fichiers des dictées supprimées sur un autre appareil. Hors du fil principal : un lot peut en porter des centaines.
    func discardFiles(of deleted: [DeletedDictation]) {
        guard !deleted.isEmpty else { return }
        let store = store, reports = reportsDirectory
        Task {
            await Self.audioPurgeQueue.run {
                for dictation in deleted {
                    if let path = dictation.audioPath { try? FileManager.default.removeItem(atPath: path) }
                    try? ErrorReportArchive.remove(dictationID: dictation.id, in: reports)
                }
                try? store.emptyJournal()
            }
            renewBackupSoon()
        }
    }

    /// Suite d'une suppression, hors du fil principal : le journal de la base et sa copie gardent encore le texte. Tout
    /// l'historique : les voix que plus aucune dictée ne portait partent aussi, et la place revient au disque.
    /// - Parameter date: création du texte supprimé ; nil : tout l'historique.
    func finishDeletion(of date: Date?) {
        let store = store, backup = backup
        Task {
            await Self.audioPurgeQueue.run { backup.clean(deleted: date, everything: date == nil) }
            if date == nil { await sweepAudio(untouchedFor: 3_600) }
            await Self.audioPurgeQueue.run { try? date == nil ? store.compact() : store.emptyJournal() }
            renewBackupSoon()
        }
    }

    /// Une seule copie pour plusieurs suppressions de suite.
    private func renewBackupSoon() {
        backupRenewal?.cancel()
        backupRenewal = Task { [weak self] in
            guard (try? await Task.sleep(for: .seconds(30))) != nil else { return }
            await self?.renewBackup()
        }
    }

    // MARK: Base abîmée

    /// À dire au lancement quand la base a dû être remplacée.
    var historyRescueMessage: String? {
        switch historyRescue {
        case nil: nil
        case .repaired: String(localized: "Ton historique était abîmé. Il est réparé, rien n'est perdu.")
        case .partial: String(localized: "Ton historique était abîmé. Il est réparé, mais quelques dictées peuvent manquer.")
        case .restored(let date):
            String(localized: "Ton historique était abîmé. Il repart de sa copie du \(date.formatted(.dateTime.day().month(.wide))).")
        case .empty: String(localized: "Ton historique était illisible : il repart vide. L'ancien fichier est gardé 30 jours.")
        }
    }

    // MARK: Ménage

    /// Une minute après le lancement, puis chaque jour.
    func startUpkeep() {
        upkeep = Task { [weak self] in
            var wait = Duration.seconds(60)
            while (try? await Task.sleep(for: wait)) != nil, let self {
                self.savePendingUsage()
                await self.sweepAudio()
                await self.compactAtRest()
                await self.renewBackup()
                wait = .seconds(86_400)
            }
        }
    }

    /// Place libérée par une mise à jour de la base, rendue au disque quand aucune dictée n'est en cours.
    private func compactAtRest() async {
        while coordinator.phase != .idle {
            guard (try? await Task.sleep(for: .seconds(30))) != nil else { return }
        }
        let store = store
        await Self.audioPurgeQueue.run { try? store.compactIfNeeded() }
    }

    /// Refait la copie saine de la base quand elle est due (`HistoryBackup.isDue`).
    func renewBackup() async {
        let store = store, backup = backup, log = Self.storageLog
        await Self.audioPurgeQueue.run {
            backup.clean()
            guard backup.isDue(for: store) else { return }
            // Le message d'une erreur peut citer le chemin de la base : jamais journalisé.
            do { try backup.make() } catch { log.error("copie de la base impossible") }
        }
    }

    /// Efface les voix que plus aucune dictée ne porte. Rien n'est effacé si la base ne répond pas, ou vient d'être remplacée :
    /// des voix peuvent alors appartenir à des dictées qui ne sont plus que dans la base mise de côté.
    func sweepAudio(untouchedFor patience: TimeInterval = AudioSweep.patience) async {
        let store = store, backup = backup, directory = audioDirectory, log = Self.storageLog
        await Self.audioPurgeQueue.run {
            guard backup.asides.isEmpty, var known = try? store.audioPaths() else { return }
            if let interrupted = InterruptedDictation.pendingPath() { known.insert(interrupted) }
            let orphans = AudioSweep.orphans(in: directory, known: known, untouchedSince: Date().addingTimeInterval(-patience))
            for file in orphans { try? FileManager.default.removeItem(at: file) }
            if !orphans.isEmpty { log.notice("\(orphans.count, privacy: .public) audio(s) sans dictée effacé(s)") }
        }
    }

    // MARK: Conservation

    /// Conservation changée dans Réglages : elle vaut aussi pour les audios déjà gardés. Leur effacement attend que la valeur
    /// se pose : passer par « 1 h » en la réglant ne détruit rien. Un réglage venu d'un autre appareil ou d'un import ne vaut,
    /// lui, que pour les prochaines dictées : aucune voix ne disparaît sans un geste sur ce Mac.
    func retentionChanged(purgeAfter delay: Duration = .seconds(10)) {
        saveSettings()
        let expiries = history.compactMap { record -> (id: String, at: Date?)? in
            guard record.audioPath != nil else { return nil }
            let expiry = RetentionPolicy.expiry(mode: settings.retention, temporaryHours: settings.temporaryHours, now: record.createdAt,
                                                insertionSucceeded: record.insertionStatus == InsertionStatus.inserted.rawValue)
            return expiry == record.audioExpiresAt ? nil : (record.id, expiry)
        }
        guard persist("conservation des audios", { try store.setAudioExpiries(expiries) }) else {
            statusBanner = String(localized: "L'enregistrement local a échoué.")
            return
        }
        if !expiries.isEmpty {
            let changed = Dictionary(expiries.map { ($0.id, $0.at) }, uniquingKeysWith: { first, _ in first })
            var updated = history
            for index in updated.indices { if let expiry = changed[updated[index].id] { updated[index].audioExpiresAt = expiry } }
            history = updated
        }
        retentionPurge?.cancel()
        retentionPurge = Task { [weak self] in
            guard (try? await Task.sleep(for: delay)) != nil else { return }
            await self?.purgeAudioOffMain()
        }
    }
}
