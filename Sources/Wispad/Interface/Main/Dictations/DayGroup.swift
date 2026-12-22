import Foundation
import WispadCore

/// Les dictées d'une journée.
struct DayGroup: Identifiable {
    var day: Date
    var records: [DictationRecord]
    /// Calculé une fois au regroupement, pas à chaque passage de l'en-tête épinglé.
    var title: String
    var id: Date { day }

    init(day: Date, records: [DictationRecord], title: String? = nil) {
        self.day = day
        self.records = records
        self.title = title ?? Self.title(for: day)
    }

    static func title(for day: Date) -> String {
        let calendar = Calendar.current
        let now = Date()
        let todayStart = calendar.startOfDay(for: now)
        let yesterdayStart = calendar.date(byAdding: .day, value: -1, to: todayStart)
        let currentYear = calendar.component(.year, from: now)
        return title(for: day, calendar: calendar, todayStart: todayStart, yesterdayStart: yesterdayStart, currentYear: currentYear)
    }

    private static func title(for day: Date, calendar: Calendar, todayStart: Date, yesterdayStart: Date?, currentYear: Int) -> String {
        if calendar.isDate(day, inSameDayAs: todayStart) { return String(localized: "Aujourd'hui") }
        if let yesterdayStart, calendar.isDate(day, inSameDayAs: yesterdayStart) { return String(localized: "Hier") }
        let sameYear = calendar.component(.year, from: day) == currentYear
        let style: Date.FormatStyle = sameYear
            ? .dateTime.weekday(.wide).day().month(.wide)
            : .dateTime.day().month(.wide).year()
        return day.formatted(style.locale(appLocale)).capitalizedFirst
    }

    /// Regroupe des dictées déjà triées de la plus récente à la plus ancienne.
    static func make(_ records: [DictationRecord]) -> [DayGroup] {
        guard !records.isEmpty else { return [] }
        let calendar = Calendar.current
        let now = Date()
        let todayStart = calendar.startOfDay(for: now)
        let yesterdayStart = calendar.date(byAdding: .day, value: -1, to: todayStart)
        let currentYear = calendar.component(.year, from: now)
        var groups: [DayGroup] = []
        var currentDay: Date?
        var currentNextDay: Date?
        for record in records {
            let date = record.createdAt
            if let day = currentDay, let next = currentNextDay, date >= day, date < next {
                groups[groups.count - 1].records.append(record)
                continue
            }
            let day = calendar.startOfDay(for: date)
            let next = calendar.date(byAdding: .day, value: 1, to: day)
            if groups.last?.day == day {
                groups[groups.count - 1].records.append(record)
            } else {
                let dayTitle = title(for: day, calendar: calendar, todayStart: todayStart, yesterdayStart: yesterdayStart, currentYear: currentYear)
                groups.append(DayGroup(day: day, records: [record], title: dayTitle))
            }
            currentDay = day
            currentNextDay = next
        }
        return groups
    }
}

extension StringProtocol {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}

/// Dates et nombres des écrans : langue et région de l'utilisateur.
let appLocale = Locale.autoupdatingCurrent
