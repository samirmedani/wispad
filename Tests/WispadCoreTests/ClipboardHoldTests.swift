import Testing
@testable import WispadCore

struct ClipboardHoldTests {
    private let hold = ClipboardHold()

    /// Une app occupée peut lire la dictée tard ; passé ce délai, elle ne la lira plus.
    @Test func withoutAnyReadTheDictationStaysOneSecondAndAHalf() {
        for field in [ClipboardHold.Field.unreadable, .unchanged, .changed] {
            #expect(hold.remaining(elapsed: 1.4, sinceRead: nil, field: field) > 0)
            #expect(hold.remaining(elapsed: 1.5, sinceRead: nil, field: field) == 0)
        }
    }

    /// Première lecture à 12 ms par un autre programme, app visée servie à 400 ms (mesuré le 22 décembre 2026) : la
    /// dictée est encore là. L'ancien contenu revenait à 165 ms.
    @Test func aReadAloneNeverGivesTheClipboardBack() {
        #expect(hold.remaining(elapsed: 0.4, sinceRead: 0.388, field: .unchanged) > 0)
        #expect(hold.remaining(elapsed: 0.4, sinceRead: 0.388, field: .unreadable) > 0)
        #expect(hold.remaining(elapsed: 1.0, sinceRead: 0.988, field: .unreadable) == 0)
        #expect(hold.remaining(elapsed: 2.5, sinceRead: 2.488, field: .unchanged) == 0)
    }

    /// Le champ a changé après la lecture : l'app a collé, il ne reste que ses lectures groupées.
    @Test func aChangedFieldGivesTheClipboardBackAfterTheGroupedReads() {
        #expect(hold.remaining(elapsed: 0.05, sinceRead: 0.04, field: .changed) > 0)
        #expect(hold.remaining(elapsed: 0.2, sinceRead: 0.16, field: .changed) == 0)
    }

    /// Lue au dernier moment : ses lectures groupées ont quand même leur temps.
    @Test func aLateReadKeepsItsGrace() {
        #expect(hold.remaining(elapsed: 1.45, sinceRead: 0.01, field: .unreadable) > 0.1)
        #expect(hold.remaining(elapsed: 2.6, sinceRead: 0.01, field: .unchanged) > 0.1)
    }
}
