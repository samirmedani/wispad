import Foundation
import Testing
@testable import WispadCore

@Suite("Statistiques de la voix")
struct VoiceStatisticsTests {
    /// Mercredi 18 novembre 2026, 15 h UTC.
    private let now = Date(timeIntervalSince1970: 1_795_014_000)
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .iso8601)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }

    private func record(_ words: Int, daysAgo: Int, hour: Int = 9, app: String? = "Mail", said: String? = nil, text: String = "Un texte.") -> DictationRecord {
        let day = calendar.date(byAdding: .day, value: -daysAgo, to: calendar.startOfDay(for: now))!
        return DictationRecord(createdAt: calendar.date(byAdding: .hour, value: hour, to: day)!, finalText: text, rawText: said ?? text,
                               durationSeconds: 30, wordCount: words, provider: "xai", model: "m", targetApp: app,
                               targetBundle: app.map { "test." + $0 }, insertionStatus: "inserted")
    }

    @Test("La semaine compte sept jours, aujourd'hui compris, jours vides compris")
    func week() {
        let stats = VoiceStatistics.make(records: [record(40, daysAgo: 0), record(60, daysAgo: 2), record(10, daysAgo: 6), record(900, daysAgo: 7)],
                                         span: .week, now: now, calendar: calendar)
        #expect(stats.words == 110)
        #expect(stats.dictations == 3)
        #expect(stats.activeDays == 3)
        #expect(stats.unit == .day)
        #expect(stats.buckets.map(\.words) == [10, 0, 0, 0, 60, 0, 40])
    }

    @Test("Une longue période se lit par semaine puis par mois, sans perdre un mot")
    func longSpans() {
        let records = stride(from: 0, to: 700, by: 10).map { record(5, daysAgo: $0) }
        let year = VoiceStatistics.make(records: records, span: .year, now: now, calendar: calendar)
        #expect(year.unit == .week)
        #expect(year.buckets.reduce(0) { $0 + $1.words } == year.words)
        let all = VoiceStatistics.make(records: records, span: .all, now: now, calendar: calendar)
        #expect(all.unit == .month)
        #expect(all.words == 350)
        #expect(all.buckets.reduce(0) { $0 + $1.words } == 350)
    }

    @Test("La plus longue série, les heures et les apps")
    func habits() {
        let stats = VoiceStatistics.make(records: [
            record(10, daysAgo: 0, hour: 9, app: "Notes"), record(30, daysAgo: 1, hour: 14), record(5, daysAgo: 4, hour: 14),
            record(5, daysAgo: 5, hour: 14, app: "Notes"), record(5, daysAgo: 6, hour: 14),
        ], span: .month, now: now, calendar: calendar)
        #expect(stats.bestStreak == 3)
        #expect(stats.byHour[14] == 45)
        #expect(stats.byHour[9] == 10)
        #expect(stats.apps.map(\.name) == ["Mail", "Notes"])
        #expect(stats.apps.first?.words == 40)
    }

    @Test("Débit et temps gagné")
    func pace() {
        let stats = VoiceStatistics.make(records: [record(80, daysAgo: 0)], span: .week, now: now, calendar: calendar)
        #expect(stats.wordsPerMinute == 160)
        #expect(stats.savedSeconds(typingWordsPerMinute: 40) == 90)
        #expect(stats.savedSeconds(typingWordsPerMinute: 0) == 0)
    }

    @Test("La fidélité compte les mots dits qui restent, pas la ponctuation")
    func fidelity() throws {
        let said = Array(repeating: "le portail est peint en vert", count: 10).joined(separator: " ")
        let same = VoiceStatistics.make(records: [record(60, daysAgo: 0, said: said, text: said + ".")], span: .week, now: now, calendar: calendar)
        #expect(same.kept == 1)
        let changed = VoiceStatistics.make(records: [record(60, daysAgo: 0, said: said, text: said.replacingOccurrences(of: "vert", with: "bleu"))],
                                           span: .week, now: now, calendar: calendar)
        #expect(abs(try #require(changed.kept) - 50.0 / 60.0) < 0.001)
    }

    @Test("Sans dictée, une courbe plate et aucun chiffre inventé")
    func nothing() {
        let stats = VoiceStatistics.make(records: [], span: .week, now: now, calendar: calendar)
        #expect(stats.words == 0)
        #expect(stats.buckets.count == 7)
        #expect(stats.wordsPerMinute == nil)
        #expect(stats.kept == nil)
    }
}
