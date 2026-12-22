import Foundation

/// Ce que la voix a produit sur une période : volume, rythme, habitudes et fidélité. Calculé sur ce Mac, à partir de
/// l'historique ; une dictée sans texte ne compte pas.
public struct VoiceStatistics: Equatable, Sendable {
    public enum Span: String, CaseIterable, Codable, Sendable {
        case week, month, year, all
    }

    /// Un point de la courbe.
    public struct Bucket: Equatable, Sendable {
        public var start: Date
        public var words: Int
    }

    public enum BucketUnit: Equatable, Sendable { case day, week, month }

    public struct App: Equatable, Sendable, Identifiable {
        public var id: String
        public var name: String?
        public var bundleID: String?
        public var words: Int
        public var dictations: Int
    }

    public var words = 0
    public var dictations = 0
    public var audioSeconds = 0.0
    /// Première dictée de la période.
    public var since: Date?
    public var activeDays = 0
    /// Plus longue suite de jours avec au moins une dictée.
    public var bestStreak = 0
    public var unit = BucketUnit.day
    public var buckets: [Bucket] = []
    /// Mots dictés à chaque heure de la journée (24 valeurs).
    public var byHour = Array(repeating: 0, count: 24)
    /// Apps où l'on dicte le plus, de la première à la dernière.
    public var apps: [App] = []
    /// Part des mots dits retrouvés tels quels dans le texte écrit, sur les dictées récentes ; nil si rien à comparer.
    public var kept: Double?

    public init() {}

    public var wordsPerMinute: Double? {
        audioSeconds > 5 ? Double(words) / (audioSeconds / 60) : nil
    }

    /// Temps qu'il aurait fallu en plus pour taper les mêmes mots.
    public func savedSeconds(typingWordsPerMinute: Double) -> Double {
        guard typingWordsPerMinute > 0 else { return 0 }
        return max(0, Double(words) / typingWordsPerMinute * 60 - audioSeconds)
    }

    /// Dictées comparées mot à mot pour `kept` : assez pour une mesure stable, sans relire des années de texte.
    static let compared = 250

    /// `records` du plus récent au plus ancien.
    public static func make(records: [DictationRecord], span: Span, now: Date = Date(), calendar: Calendar = .current) -> VoiceStatistics {
        var result = VoiceStatistics()
        let today = calendar.startOfDay(for: now)
        let start: Date? = switch span {
        case .week: calendar.date(byAdding: .day, value: -6, to: today)
        case .month: calendar.date(byAdding: .day, value: -29, to: today)
        case .year: calendar.date(byAdding: .month, value: -12, to: today)
        case .all: nil
        }
        let kept = records.filter { record in
            record.createdAt <= now && (start.map { record.createdAt >= $0 } ?? true) && record.finalText.contains { !$0.isWhitespace }
        }
        guard let first = kept.last?.createdAt else {
            result.buckets = buckets(from: start ?? today, to: now, unit: .day, words: [:], calendar: calendar)
            return result
        }
        result.since = first
        result.dictations = kept.count

        let origin = start ?? calendar.startOfDay(for: first)
        let length = calendar.dateComponents([.day], from: origin, to: today).day ?? 0
        result.unit = length <= 62 ? .day : length <= 400 ? .week : .month

        var perBucket: [Date: Int] = [:]
        var days = Set<Date>()
        var apps: [String: App] = [:]
        for record in kept {
            let words = max(0, record.wordCount)
            result.words += words
            result.audioSeconds += max(0, record.durationSeconds)
            days.insert(calendar.startOfDay(for: record.createdAt))
            result.byHour[min(23, max(0, calendar.component(.hour, from: record.createdAt)))] += words
            perBucket[bucketStart(record.createdAt, unit: result.unit, calendar: calendar), default: 0] += words
            guard let key = record.targetBundle ?? record.targetApp else { continue }
            var app = apps[key] ?? App(id: key, name: record.targetApp, bundleID: record.targetBundle, words: 0, dictations: 0)
            app.words += words
            app.dictations += 1
            apps[key] = app
        }
        result.activeDays = days.count
        result.bestStreak = longestStreak(days, calendar: calendar)
        result.buckets = buckets(from: origin, to: now, unit: result.unit, words: perBucket, calendar: calendar)
        result.apps = apps.values.sorted { $0.words == $1.words ? $0.id < $1.id : $0.words > $1.words }
        result.kept = keptShare(kept.prefix(compared))
        return result
    }

    private static func bucketStart(_ date: Date, unit: BucketUnit, calendar: Calendar) -> Date {
        switch unit {
        case .day: return calendar.startOfDay(for: date)
        case .week: return calendar.dateInterval(of: .weekOfYear, for: date)?.start ?? calendar.startOfDay(for: date)
        case .month: return calendar.dateInterval(of: .month, for: date)?.start ?? calendar.startOfDay(for: date)
        }
    }

    private static func buckets(from origin: Date, to now: Date, unit: BucketUnit, words: [Date: Int], calendar: Calendar) -> [Bucket] {
        let step: Calendar.Component = switch unit { case .day: .day; case .week: .weekOfYear; case .month: .month }
        var buckets: [Bucket] = []
        var cursor = bucketStart(origin, unit: unit, calendar: calendar)
        while cursor <= now, buckets.count < 600 {
            buckets.append(Bucket(start: cursor, words: words[cursor] ?? 0))
            guard let next = calendar.date(byAdding: step, value: 1, to: cursor), next > cursor else { break }
            cursor = next
        }
        return buckets
    }

    static func longestStreak(_ days: Set<Date>, calendar: Calendar) -> Int {
        var best = 0
        for day in days {
            // Seulement depuis le premier jour d'une suite.
            if let before = calendar.date(byAdding: .day, value: -1, to: day), days.contains(before) { continue }
            var length = 0
            var cursor: Date? = day
            while let current = cursor, days.contains(current) {
                length += 1
                cursor = calendar.date(byAdding: .day, value: 1, to: current)
            }
            best = max(best, length)
        }
        return best
    }

    private static func keptShare(_ records: ArraySlice<DictationRecord>) -> Double? {
        var total = 0, changed = 0
        for record in records where !record.rawText.isEmpty && record.wordCount < 1_200 {
            let words = WordCount.count(record.rawText)
            guard words > 0 else { continue }
            total += words
            if record.rawText != record.finalText { changed += min(words, SaidAndWritten(said: record.rawText, written: record.finalText).removed) }
        }
        guard total >= 40 else { return nil }
        return 1 - Double(changed) / Double(total)
    }
}
