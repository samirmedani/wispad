import Foundation
import Testing
@testable import WispadApp
@testable import WispadCore

struct DayGroupTests {
    @Test func dictationsAreGroupedByLocalDay() {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        let dates = [today.addingTimeInterval(1), today, today.addingTimeInterval(-1), today.addingTimeInterval(-86_400 * 3), today.addingTimeInterval(-86_400 * 500)]
        let records = dates.enumerated().map { index, date in
            DictationRecord(id: "\(index)", createdAt: date, finalText: "Phrase neutre", rawText: "phrase neutre", durationSeconds: 2, wordCount: 2,
                            provider: "xai", model: "fixture", insertionStatus: InsertionStatus.inserted.rawValue)
        }
        let groups = DayGroup.make(records)
        #expect(groups.map(\.records.count) == [2, 1, 1, 1])
        #expect(groups.prefix(2).map(\.title) == ["Aujourd'hui", "Hier"])
        // Une autre année porte son année, sinon le jour de la semaine suffit.
        #expect(groups[3].title.contains(String(calendar.component(.year, from: dates[4]))))
        #expect(groups[2].title == groups[2].title.capitalizedFirst)
        #expect(DayGroup.make([]).isEmpty)
    }
}
