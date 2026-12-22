import Testing
@testable import WispadCore

struct ChannelPickerTests {
    private func run(_ picker: inout ChannelPicker, _ energies: [Float], seconds: Double) {
        for _ in 0..<Int((seconds / 0.02).rounded()) { picker.note(energies: energies, seconds: 0.02) }
    }

    @Test func theFirstSoundChoosesItsChannelAtOnce() {
        var picker = ChannelPicker()
        run(&picker, [0, 0, 0], seconds: 0.5)
        #expect(picker.channel == 0)
        #expect(picker.note(energies: [0, 0.01, 0.0001], seconds: 0.02) == 1)
    }

    @Test func aKnockNearAnotherInputChangesNothing() {
        var picker = ChannelPicker()
        run(&picker, [0.01, 0.0001], seconds: 1)
        run(&picker, [0.01, 0.4], seconds: 0.08)
        #expect(picker.channel == 0)
        run(&picker, [0.01, 0.0001], seconds: 1)
        #expect(picker.channel == 0)
    }

    @Test func aChannelThatClearlyTakesOverIsFollowed() {
        var picker = ChannelPicker()
        run(&picker, [0.01, 0.0001], seconds: 1)
        run(&picker, [0.00001, 0.02], seconds: 3)
        #expect(picker.channel == 1)
    }

    @Test func aChannelThatDiesIsLeftQuickly() {
        var picker = ChannelPicker()
        run(&picker, [0.01, 0.005], seconds: 1)
        run(&picker, [0, 0.005], seconds: 1)
        #expect(picker.channel == 1)
    }

    @Test func aPauseKeepsTheChosenChannel() {
        var picker = ChannelPicker()
        run(&picker, [0.0001, 0.02], seconds: 1)
        run(&picker, [0.0000004, 0.0000002], seconds: 4)
        #expect(picker.channel == 1)
    }

    @Test func anotherLayoutStartsOver() {
        var picker = ChannelPicker()
        run(&picker, [0, 0, 0.1], seconds: 1)
        #expect(picker.channel == 2)
        #expect(picker.note(energies: [0.1], seconds: 0.02) == 0)
        #expect(picker.note(energies: [0, 0.1], seconds: 0.02) == 1)
    }
}
