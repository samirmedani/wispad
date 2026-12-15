import Foundation
import os
import SwiftUI
import WispadCore

private final class HistoryFormatCache: @unchecked Sendable {
    static let shared = HistoryFormatCache()

    private struct TimeState {
        var key = ""
        var entries = [String?](repeating: nil, count: 1_440)
        var segmentLocale = ""
        var metaSegments: (String, String, String, String)?
        var helpSegments: (String, String, String)?
        var unknownApp = ""
        var remoteOrigin = ""
        var wordsLabel = ""
    }

    private let lock = OSAllocatedUnfairLock(initialState: TimeState())

    func time(_ date: Date, locale: Locale) -> String {
        let timeZone = TimeZone.current
        let calendar = Calendar.current
        let key = "\(locale.identifier)|\(calendar.identifier)|\(timeZone.identifier)"
        let minute = minuteOfDay(for: date, timeZone: timeZone, calendar: calendar)
        if let hit = lock.withLock({ state -> String? in
            if state.key != key {
                state.key = key
                state.entries = [String?](repeating: nil, count: 1_440)
            }
            return state.entries[minute]
        }) {
            return hit
        }
        let formatted = date.formatted(.dateTime.hour().minute().locale(locale))
        lock.withLock { state in
            if state.key != key {
                state.key = key
                state.entries = [String?](repeating: nil, count: 1_440)
            }
            state.entries[minute] = formatted
        }
        return formatted
    }

    func meta(targetApp: String?, wordCount: Int, providerLabel: String, locale: Locale) -> String {
        let app = targetApp ?? "—"
        let segs: (String, String, String, String)? = lock.withLock { state in
            ensureLocaleStrings(&state, locale: locale)
            return state.metaSegments
        }
        if let segs {
            return "\(segs.0)\(app)\(segs.1)\(wordCount)\(segs.2)\(providerLabel)\(segs.3)"
        }
        return String(localized: "\(app) · \(wordCount) mots · \(providerLabel)")
    }

    func metaHelp(providerLabel: String, model: String, locale: Locale) -> String {
        let segs: (String, String, String)? = lock.withLock { state in
            ensureLocaleStrings(&state, locale: locale)
            return state.helpSegments
        }
        if let segs {
            return "\(segs.0)\(providerLabel)\(segs.1)\(model)\(segs.2)"
        }
        return String(localized: "\(providerLabel) · \(model)")
    }

    func remoteDeviceFallback(locale: Locale) -> String {
        lock.withLock { state in
            ensureLocaleStrings(&state, locale: locale)
            return state.unknownApp
        }
    }

    func remoteOriginFallback(locale: Locale) -> String {
        lock.withLock { state in
            ensureLocaleStrings(&state, locale: locale)
            return state.remoteOrigin
        }
    }

    private func minuteOfDay(for date: Date, timeZone: TimeZone, calendar: Calendar) -> Int {
        if calendar.identifier == .gregorian {
            let localSeconds = Int64(floor(date.timeIntervalSinceReferenceDate)) + Int64(timeZone.secondsFromGMT(for: date))
            let daySecond = ((localSeconds % 86_400) + 86_400) % 86_400
            return Int(daySecond / 60)
        }
        let components = calendar.dateComponents([.hour, .minute], from: date)
        let hour = max(0, min(23, components.hour ?? 0))
        let minute = max(0, min(59, components.minute ?? 0))
        return hour * 60 + minute
    }

    private func ensureLocaleStrings(_ state: inout TimeState, locale: Locale) {
        let localeID = locale.identifier
        guard state.segmentLocale != localeID else { return }
        state.segmentLocale = localeID
        state.unknownApp = String(localized: "Autre appareil")
        state.remoteOrigin = String(localized: "un autre appareil")
        state.wordsLabel = String(localized: "mots")

        let a = "\u{FFF9}_A_\u{FFFA}"
        let b = Int(987_654_321)
        let c = "\u{FFF9}_C_\u{FFFA}"
        let probeMeta = String(localized: "\(a) · \(b) mots · \(c)")
        if let ra = probeMeta.range(of: a),
           let rb = probeMeta.range(of: "987654321", range: ra.upperBound..<probeMeta.endIndex),
           let rc = probeMeta.range(of: c, range: rb.upperBound..<probeMeta.endIndex) {
            state.metaSegments = (
                String(probeMeta[..<ra.lowerBound]),
                String(probeMeta[ra.upperBound..<rb.lowerBound]),
                String(probeMeta[rb.upperBound..<rc.lowerBound]),
                String(probeMeta[rc.upperBound...])
            )
        } else {
            state.metaSegments = nil
        }

        let probeHelp = String(localized: "\(a) · \(c)")
        if let ra = probeHelp.range(of: a),
           let rc = probeHelp.range(of: c, range: ra.upperBound..<probeHelp.endIndex) {
            state.helpSegments = (
                String(probeHelp[..<ra.lowerBound]),
                String(probeHelp[ra.upperBound..<rc.lowerBound]),
                String(probeHelp[rc.upperBound...])
            )
        } else {
            state.helpSegments = nil
        }
    }
}

/// Ce qu'une ligne de l'historique affiche, calculé une fois par version d'une dictée :
/// le corps de la vue ne formate plus ni date, ni nombre, ni libellé pendant le défilement.
struct HistoryRowItem: Equatable {
    /// Au-delà, ou avec un retour à la ligne, le texte peut dépasser la limite de lignes : il faut le mesurer.
    static let overflowCharacterThreshold = 160

    var id: String
    var time: String
    var text: String
    var mayOverflow: Bool
    var meta: String
    var metaHelp: String
    var status: HistoryStatus
    var targetBundle: String?
    var hasAudio: Bool
    var sourceDeviceName: String?
    var sourceDeviceSymbol: String?
    var isRemoteDevice: Bool
    var remoteAudioHelp: String?

    init(_ record: DictationRecord, localDeviceID: String? = nil, locale: Locale = appLocale) {
        let formatter = HistoryFormatCache.shared
        id = record.id
        time = formatter.time(record.createdAt, locale: locale)
        text = record.finalText
        mayOverflow = Self.textMayOverflow(record.finalText)
        meta = formatter.meta(targetApp: record.targetApp, wordCount: record.wordCount,
                              providerLabel: record.providerLabel, locale: locale)
        metaHelp = formatter.metaHelp(providerLabel: record.providerLabel, model: record.model, locale: locale)
        status = HistoryStatus(record.insertionStatus)
        targetBundle = record.targetBundle
        hasAudio = record.audioPath != nil
        let remote = localDeviceID.map { record.isFromRemoteDevice(localDeviceID: $0) } ?? false
        isRemoteDevice = remote
        sourceDeviceName = remote ? (record.sourceDeviceName ?? formatter.remoteDeviceFallback(locale: locale)) : nil
        if remote {
            switch record.sourceDevicePlatform {
            case DevicePlatform.ios.rawValue: sourceDeviceSymbol = "iphone"
            case DevicePlatform.windows.rawValue: sourceDeviceSymbol = "desktopcomputer"
            default: sourceDeviceSymbol = "laptopcomputer"
            }
            let origin = record.sourceDeviceName ?? formatter.remoteOriginFallback(locale: locale)
            remoteAudioHelp = String(localized: "Enregistré sur \(origin) : l'audio reste sur cet appareil.")
        } else {
            sourceDeviceSymbol = nil
            remoteAudioHelp = nil
        }
    }

    private static func textMayOverflow(_ text: String) -> Bool {
        let utf8 = text.utf8
        if utf8.contains(0x0A), text.contains("\n") { return true }
        guard utf8.count > overflowCharacterThreshold else { return false }
        return text.index(text.startIndex, offsetBy: overflowCharacterThreshold + 1, limitedBy: text.endIndex) != nil
    }
}

/// Mémoire des lignes déjà vues : modèle de ligne et troncature mesurée, par dictée.
/// Une ligne qui revient à l'écran (défilement, retour sur l'écran) n'est ni reformatée ni remesurée.
/// Rien n'est écrit sur disque ; la mémoire suit l'historique (`follow`) et se vide d'un coup si elle dépasse
/// `limit` dictées.
@MainActor
final class HistoryRowCache {
    static let shared = HistoryRowCache()

    /// Résultat d'une mesure : à cette largeur, ce texte dépasse-t-il la limite de lignes ?
    struct Overflow: Equatable {
        var text: String
        var width: CGFloat
        var overflows: Bool
        var collapsedHeight: CGFloat = 0

        /// `nil` : à mesurer. Une largeur nulle veut dire « pas encore connue » (ligne qui réapparaît) :
        /// la dernière mesure fait foi, puis la vraie largeur la confirme ou demande une nouvelle mesure.
        func overflows(text: String, width: CGFloat) -> Bool? {
            guard self.text == text else { return nil }
            guard width > 0 else { return overflows }
            return abs(self.width - width) < 0.5 ? overflows : nil
        }
    }

    let limit: Int
    private var items: [String: (record: DictationRecord, item: HistoryRowItem)] = [:]
    private var overflowByID: [String: Overflow] = [:]

    init(limit: Int = 5_000) {
        self.limit = max(limit, 1)
    }

    var itemCount: Int { items.count }
    var overflowCount: Int { overflowByID.count }

    func item(for record: DictationRecord, localDeviceID: String? = nil) -> HistoryRowItem {
        let remote = localDeviceID.map { record.isFromRemoteDevice(localDeviceID: $0) } ?? false
        if let cached = items[record.id], cached.record == record, cached.item.isRemoteDevice == remote { return cached.item }
        let item = HistoryRowItem(record, localDeviceID: localDeviceID)
        if items[record.id] == nil, items.count >= limit { items.removeAll(keepingCapacity: true) }
        items[record.id] = (record, item)
        return item
    }

    func measurement(id: String, text: String, width: CGFloat) -> Overflow? {
        guard let measure = overflowByID[id], measure.overflows(text: text, width: width) != nil else { return nil }
        return measure
    }

    func overflows(id: String, text: String, width: CGFloat) -> Bool? {
        measurement(id: id, text: text, width: width)?.overflows
    }

    func store(_ overflow: Overflow, id: String) {
        guard overflow.width > 0 else { return }
        if overflowByID[id] == nil, overflowByID.count >= limit { overflowByID.removeAll(keepingCapacity: true) }
        overflowByID[id] = overflow
    }

    /// Une ligne de cette dictée est gardée (modèle ou mesure).
    func contains(id: String) -> Bool {
        items[id] != nil || overflowByID[id] != nil
    }

    /// Suit l'historique de l'app, relu après chaque dictée : une dictée supprimée quitte la mémoire avec sa mesure,
    /// une dictée modifiée sera recalculée, et une dictée relue à l'identique prend la place de sa copie. Ni texte
    /// supprimé ni seconde copie de l'historique ne restent ici pendant les jours où l'app reste ouverte.
    func follow(_ history: [DictationRecord], previous: [DictationRecord]) {
        guard !items.isEmpty || !overflowByID.isEmpty else { return }
        var present = Set<String>(minimumCapacity: history.count)
        for record in history {
            present.insert(record.id)
            if let cached = items[record.id] {
                if cached.record == record {
                    items[record.id] = (record, cached.item.sharing(record))
                } else {
                    items[record.id] = nil
                }
            }
            if let overflow = overflowByID[record.id] {
                if overflow.text == record.finalText {
                    overflowByID[record.id] = overflow.sharing(record.finalText)
                } else {
                    overflowByID[record.id] = nil
                }
            }
        }
        for record in previous where !present.contains(record.id) {
            items[record.id] = nil
            overflowByID[record.id] = nil
        }
    }

    func removeAll() {
        items.removeAll()
        overflowByID.removeAll()
    }
}

private extension HistoryRowItem {
    /// La même ligne, avec les textes de cette version de la dictée (égale à celle qui l'a calculée).
    func sharing(_ record: DictationRecord) -> HistoryRowItem {
        var item = self
        item.id = record.id
        item.text = record.finalText
        item.targetBundle = record.targetBundle
        return item
    }
}

private extension HistoryRowCache.Overflow {
    func sharing(_ text: String) -> HistoryRowCache.Overflow {
        var overflow = self
        overflow.text = text
        return overflow
    }
}
