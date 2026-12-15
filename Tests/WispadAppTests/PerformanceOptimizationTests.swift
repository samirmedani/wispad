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
        let dummyEngine = AVAudioEngine()
        #expect(!AudioInputDevices.use("non-existent-uid-\(UUID().uuidString)", in: dummyEngine))
    }

    @Test func audioCaptureLoudestChannelFindsPeakAcrossLayoutsAndSilence() throws {
        let layout = try #require(AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_DiscreteInOrder | 3))
        let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, interleaved: false, channelLayout: layout)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 64))
        buffer.frameLength = 64
        let channels = try #require(buffer.floatChannelData)
        for frame in 0..<64 {
            channels[0][frame] = 0.01
            channels[1][frame] = -0.75
            channels[2][frame] = 0.25
        }
        #expect(AudioCapture.loudestChannel(of: buffer) == 1)

        let interleavedFormat = try #require(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 2, interleaved: true))
        let interleavedBuffer = try #require(AVAudioPCMBuffer(pcmFormat: interleavedFormat, frameCapacity: 32))
        interleavedBuffer.frameLength = 32
        let interleavedData = try #require(interleavedBuffer.floatChannelData)[0]
        for frame in 0..<32 {
            interleavedData[frame * 2] = 0.05
            interleavedData[frame * 2 + 1] = -0.45
        }
        #expect(AudioCapture.loudestChannel(of: interleavedBuffer) == 1)

        for frame in 0..<64 {
            channels[0][frame] = 0
            channels[1][frame] = 0
            channels[2][frame] = 0
        }
        #expect(AudioCapture.loudestChannel(of: buffer) == nil)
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

    @MainActor
    @Test func processingBarsSingleIndexLevelMatchesLevelsArray() {
        for reduceMotion in [false, true] {
            for timestamp in [0.0, 0.37, 4.125, 12.9] {
                let array = ProcessingBars.levels(at: timestamp, reduceMotion: reduceMotion)
                #expect(array.count == DictationCoordinator.barCount)
                for index in array.indices {
                    let single = ProcessingBars.level(at: timestamp, index: index, reduceMotion: reduceMotion)
                    #expect(single == array[index])
                }
            }
        }
    }

    @MainActor
    @Test func historyRowModelTimeOverflowAndDayGroupingMatchReferenceFormatting() {
        let baseDate = Date(timeIntervalSince1970: 1_760_000_000)
        let samples: [(offset: TimeInterval, text: String, expectedOverflow: Bool)] = [
            (0, String(repeating: "a", count: 159), false),
            (60, String(repeating: "b", count: 160), false),
            (120, String(repeating: "c", count: 161), true),
            (180, "Ligne un\nLigne deux", true),
            (240, String(repeating: "👨‍👩‍👧‍👦", count: 160), false),
            (300, String(repeating: "👨‍👩‍👧‍👦", count: 161), true),
            (3600 * 14 + 60, "Phrase neutre de verification", false),
        ]

        let enUS = Locale(identifier: "en_US")
        var records: [DictationRecord] = []
        for (index, sample) in samples.enumerated() {
            let date = baseDate.addingTimeInterval(sample.offset)
            let record = DictationRecord(
                id: "opt-row-\(index)",
                createdAt: date,
                finalText: sample.text,
                rawText: sample.text,
                durationSeconds: 3,
                wordCount: 4,
                provider: ProviderID.openAI.rawValue,
                model: "fixture-model",
                targetApp: index == 0 ? nil : "Mail",
                insertionStatus: InsertionStatus.inserted.rawValue
            )
            records.append(record)

            let frItem = HistoryRowItem(record, locale: appLocale)
            #expect(frItem.time == date.formatted(.dateTime.hour().minute().locale(appLocale)))
            #expect(frItem.mayOverflow == sample.expectedOverflow)
            #expect(frItem.metaHelp == String(localized: "\(record.providerLabel) · \(record.model)"))

            let usItem = HistoryRowItem(record, locale: enUS)
            #expect(usItem.time == date.formatted(.dateTime.hour().minute().locale(enUS)))
        }

        let dayGroups = DayGroup.make(records.reversed())
        let groupedCount = dayGroups.reduce(0) { $0 + $1.records.count }
        #expect(groupedCount == records.count)
    }

    @Test func parallelProfileSnapshotMatchesSingleThreadedAnalysisExactly() {
        let calendar = Calendar.current
        let now = Date(timeIntervalSince1970: 1_760_500_000)
        var records: [DictationRecord] = []
        let phrases = [
            ("Bonjour euh merci du coup de verifier le texte", "Bonjour de vérifier le texte"),
            ("Hello you know this fixture basically works well", "Hello this fixture works well"),
            ("Note rapide sans erreur sur le clavier", "Note rapide sans erreur sur le clavier"),
            ("euh euh genre en fait deuxieme exemple neutre", "deuxième exemple neutre"),
        ]

        for i in 0..<240 {
            let daysBack = (i / 3) % 45
            let hourShift = (i * 7) % 23
            let created = calendar.date(byAdding: .hour, value: -(daysBack * 24 + hourShift), to: now) ?? now
            let pair = phrases[i % phrases.count]
            let wordCount = i % 19 == 0 ? -1 : (5 + (i % 17))
            records.append(DictationRecord(
                id: "prof-\(i)",
                createdAt: created,
                finalText: pair.1,
                rawText: pair.0,
                durationSeconds: i % 11 == 0 ? 0 : Double(2 + (i % 9)),
                wordCount: wordCount,
                provider: ProviderID.xai.rawValue,
                model: "fixture-v1",
                targetApp: i % 5 == 0 ? nil : ["Notes", "Mail", "Terminal"][i % 3],
                insertionStatus: InsertionStatus.inserted.rawValue
            ))
        }

        for includeBrain in [false, true] {
            let parts: ProfileBuilder.Parts = includeBrain ? .all : [.rhythm, .days, .words, .tics, .fixes, .languages]
            let request = ProfileRequest(
                period: .all,
                day: calendar.startOfDay(for: now),
                history: 42,
                hidden: ["bonjour"],
                parts: parts,
                brain: includeBrain,
                typingWPM: 45
            )
            let snapshot = ProfileSnapshot.compute(request, records: records, now: now)
            let expected = ProfileBuilder.analyze(records: records, hidden: Set(request.hidden),
                                                  parts: parts, graph: includeBrain, now: now, calendar: calendar)
            let expectedSamples = records.map {
                DictationSample(createdAt: $0.createdAt, wordCount: $0.wordCount,
                                durationSeconds: $0.durationSeconds, usageCategory: $0.usageCategory)
            }
            let expectedSummary = StatsCalculator.summary(samples: expectedSamples, typingWordsPerMinute: request.typingWPM)

            #expect(snapshot.profile == expected.profile)
            #expect(snapshot.graph == expected.graph)
            #expect(abs(snapshot.savedSeconds - expectedSummary.savedSeconds) < 0.0001)
        }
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
        system.bundleID = { _ in "com.apple.TextEdit" }
        system.appName = { _ in "TextEdit" }
        system.secureInput = { false }
        system.modifiersStillHeld = { 0 }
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
        system.pasteboard = board
        system.confirmationLimit = 0.45
        system.lateConfirmationLimit = 0.5
        system.clipboardHold = 0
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
        system.bundleID = { _ in "com.apple.TextEdit" }
        system.appName = { _ in "TextEdit" }
        system.secureInput = { false }
        system.modifiersStillHeld = { 0 }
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
        system.pasteboard = board
        system.confirmationLimit = 0.5
        system.lateConfirmationLimit = 0.6
        system.clipboardHold = 0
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
        let held = await TextInserter.waitForModifierRelease(limit: 0)
        let watched: CGEventFlags = [.maskControl, .maskAlternate, .maskShift, .maskCommand, .maskSecondaryFn]
        let expected = CGEventSource.flagsState(.hidSystemState).intersection(watched).rawValue & ModifierMask.relevant
        #expect(held == expected)
    }
}
