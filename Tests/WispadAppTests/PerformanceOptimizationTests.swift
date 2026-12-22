import AppKit
import AVFoundation
import Foundation
import Testing
@testable import WispadApp
@testable import WispadCore

@Suite(.timeLimit(.minutes(1)))
struct PerformanceOptimizationTests {
    @Test func audioInputDevicesCacheResolvesKnownAndUnknownUIDsCleanly() {
        let devices = AudioInputDevices.all()
        let again = AudioInputDevices.all()
        #expect(devices == again)
        if let first = devices.first {
            #expect(AudioInputDevices.all().contains(where: { $0.uid == first.uid }))
        }
        if let defaultDevice = AudioInputDevices.systemDefault() {
            #expect(devices.contains(where: { $0.uid == defaultDevice.uid }) || !defaultDevice.uid.isEmpty)
        }
        #expect(AudioInputDevices.deviceID(for: "non-existent-uid-\(UUID().uuidString)") == nil)
    }

    @Test func asyncWAVWriterFlushesAllQueuedAudioOnClose() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("wispad-wav-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let url = dir.appendingPathComponent("capture.wav")
        let writer = try AsyncWAVWriter(url: url, sampleRate: 16_000)
        let chunkSize = 640 // 320 samples (20 ms @ 16 kHz)
        let chunkCount = 25
        for step in 0..<chunkCount {
            var bytes = Data(count: chunkSize)
            bytes.withUnsafeMutableBytes { raw in
                guard let samples = raw.bindMemory(to: Int16.self).baseAddress else { return }
                for i in 0..<(chunkSize / 2) {
                    samples[i] = Int16((step * 17 + i) % 1000)
                }
            }
            writer.append(bytes)
        }
        let closed = writer.close()
        // Appends after close must be ignored cleanly.
        writer.append(Data(repeating: 1, count: chunkSize))

        let data = try Data(contentsOf: closed.url)
        let expectedPayloadBytes = chunkCount * chunkSize
        #expect(data.count == 44 + expectedPayloadBytes)
        #expect(String(decoding: data.prefix(4), as: Unicode.ASCII.self) == "RIFF")
        #expect(abs(closed.duration - Double(chunkCount) * 0.02) < 0.001)
    }
}

@MainActor
@Suite(.serialized, .inputZoneExclusive, .timeLimit(.minutes(1)))
struct TextInserterProbeOptimizationTests {
    @MainActor
    private final class ProbeBox {
        var field: InsertionField
        var fullReads = 0
        var fastProbes = 0
        init(field: InsertionField) { self.field = field }
    }

    @Test func fastProbeSkipsRepeatedFullAXValueReadsAndPerformsFinalVerification() async {
        let board = NSPasteboard(name: .init("wispad-probe-opt-" + UUID().uuidString))
        defer { board.releaseGlobally() }
        board.clearContents()
        board.setString("Initial", forType: .string)

        let element = AXUIElementCreateApplication(52_525)
        let box = ProbeBox(field: InsertionField(
            element: element, value: "Alpha", before: "Alpha",
            role: "AXTextArea", hasTextCursor: true,
            selection: NSRange(location: 5, length: 0), characterCount: 5
        ))
        let context = DictationContext()
        context.pid = 52_525

        var system = InsertionSystem()
        system.trusted = { true }
        system.frontmostPID = { 52_525 }
        system.keyboardPID = { nil }
        system.bundleID = { _ in "com.apple.TextEdit" }
        system.appName = { _ in "TextEdit" }
        system.secureInput = { false }
        system.modifiersStillHeld = { _ in 0 }
        system.locate = { _ in nil }
        system.click = { _ in nil }
        system.latestClick = { nil }
        system.pointer = { nil }
        system.remember = { _, _, _ in }
        system.findProbableInput = { _ in nil }
        system.focusProbableInput = { _, _, _ in false }
        system.editable = { _ in true }
        system.replaceSelection = { _, _ in false }
        system.typeText = { _ in false }
        system.clipboard = ClipboardKeeper(board)
        system.confirmationLimit = 0.45
        system.lateConfirmationLimit = 0.5
        system.clipboardHold.unread = 0
        system.postPaste = { _ in true }
        system.read = { _ in
            box.fullReads += 1
            // Same length & stationary cursor arrival only visible on full read at deadline.
            return box.field
        }
        system.probeConfirmation = { _, _ in
            box.fastProbes += 1
            if box.fastProbes >= 2 {
                // First fast probes see unchanged metadata; full final read verifies value.
                box.field.value = "Alpha Bravo"
            }
            return .unchanged
        }

        let status = await TextInserter.insert("Bravo", context: context, system: system)
        #expect(status == .inserted)
        #expect(box.fastProbes >= 2)
        // Initial pre-paste read + single final verification read (skipped intermediate full AX reads).
        #expect(box.fullReads == 2)
    }

    @Test func fastProbeReadsFullValueImmediatelyOnceMetadataChanges() async {
        let board = NSPasteboard(name: .init("wispad-probe-change-" + UUID().uuidString))
        defer { board.releaseGlobally() }
        board.clearContents()
        board.setString("Initial", forType: .string)

        let element = AXUIElementCreateApplication(52_526)
        let box = ProbeBox(field: InsertionField(
            element: element, value: "Alpha", before: "Alpha",
            role: "AXTextArea", hasTextCursor: true,
            selection: NSRange(location: 5, length: 0), characterCount: 5
        ))
        let context = DictationContext()
        context.pid = 52_526

        var system = InsertionSystem()
        system.trusted = { true }
        system.frontmostPID = { 52_526 }
        system.keyboardPID = { nil }
        system.bundleID = { _ in "com.apple.TextEdit" }
        system.appName = { _ in "TextEdit" }
        system.secureInput = { false }
        system.modifiersStillHeld = { _ in 0 }
        system.locate = { _ in nil }
        system.click = { _ in nil }
        system.latestClick = { nil }
        system.pointer = { nil }
        system.remember = { _, _, _ in }
        system.findProbableInput = { _ in nil }
        system.focusProbableInput = { _, _, _ in false }
        system.editable = { _ in false }
        system.replaceSelection = { _, _ in false }
        system.typeText = { _ in false }
        system.clipboard = ClipboardKeeper(board)
        system.confirmationLimit = 0.5
        system.lateConfirmationLimit = 0.6
        system.clipboardHold.unread = 0
        system.postPaste = { _ in true }
        system.read = { _ in
            box.fullReads += 1
            return box.field
        }
        system.probeConfirmation = { _, _ in
            box.fastProbes += 1
            if box.fastProbes >= 3 {
                box.field.value = "Alpha Charlie"
                box.field.characterCount = 13
                return .changed
            }
            return .unchanged
        }

        let status = await TextInserter.insert("Charlie", context: context, system: system)
        #expect(status == .inserted)
        #expect(box.fastProbes == 3)
        #expect(box.fullReads == 2)
    }

    @Test func waitForModifierReleaseHandlesZeroLimitCleanly() async {
        let held = await TextInserter.waitForModifierRelease(limit: 0, flags: { [.maskShift, .maskAlphaShift] },
                                                             shortcut: { DictationShortcut() })
        #expect(held == ModifierMask.shift)
    }
}
