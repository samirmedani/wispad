import AVFoundation
import Foundation
import Testing
import os
@testable import WispadApp
@testable import WispadCore

@Suite(.timeLimit(.minutes(1)))
struct CapturePipelineTests {
    private final class Packets: Sendable {
        let all = OSAllocatedUnfairLock(initialState: [Data]())
        var sizes: [Int] { all.withLock { $0.map(\.count) } }
        var samples: [Int16] {
            all.withLock { packets in packets.flatMap { data in data.withUnsafeBytes { Array($0.bindMemory(to: Int16.self)) } } }
        }
    }

    private func pipeline(_ packets: Packets) throws -> CapturePipeline {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("wispad-capture-\(UUID().uuidString)/voix.wav")
        return try CapturePipeline(url: url, outputs: .init(pcm: { data in packets.all.withLock { $0.append(data) } }))
    }

    private func feed(_ pipeline: CapturePipeline, _ samples: [Float], channels: Int = 1, rate: Double) {
        let batch = Int(rate / 50) * channels
        for start in stride(from: 0, to: samples.count, by: batch) {
            Array(samples[start..<min(start + batch, samples.count)]).withUnsafeBufferPointer {
                pipeline.accept($0, channels: channels, sampleRate: rate)
            }
        }
    }

    @Test(arguments: [16_000.0, 24_000, 44_100, 48_000, 96_000])
    func everyRateBecomesTwentyMillisecondPacketsWithoutLosingTime(rate: Double) throws {
        let packets = Packets()
        let pipeline = try pipeline(packets)
        defer { try? FileManager.default.removeItem(at: pipeline.url.deletingLastPathComponent()) }
        feed(pipeline, tone(Int(rate * 1.21)), rate: rate)
        let recorded = pipeline.close()
        #expect(packets.sizes.dropLast().allSatisfy { $0 == 640 })
        #expect(abs(recorded.duration - 1.21) < 0.01)
        #expect(packets.samples.count == Int((recorded.duration * 16_000).rounded()))
        let file = try AVAudioFile(forReading: recorded.url)
        #expect(file.length == AVAudioFramePosition(packets.samples.count))
    }

    /// Le texte final se demande dès le dernier paquet sorti, avant la fermeture du fichier.
    @Test func closingAnnouncesTheLastPacketBeforeTheFileIsClosed() throws {
        let packets = Packets()
        let pipeline = try pipeline(packets)
        defer { try? FileManager.default.removeItem(at: pipeline.url.deletingLastPathComponent()) }
        feed(pipeline, tone(16_100), rate: 16_000)
        var announced: [(seconds: Double, samples: Int)] = []
        let recorded = pipeline.close { announced.append(($0, packets.samples.count)) }
        #expect(announced.map(\.samples) == [packets.samples.count])
        #expect(announced.map(\.seconds) == [recorded.duration])
    }

    @Test func leadingDigitalZerosAreLeftOutButOnlyForAWhile() throws {
        let packets = Packets()
        let pipeline = try pipeline(packets)
        defer { try? FileManager.default.removeItem(at: pipeline.url.deletingLastPathComponent()) }
        feed(pipeline, [Float](repeating: 0, count: 8_000), rate: 16_000)
        #expect(packets.sizes.isEmpty)
        #expect(pipeline.digitalSilence >= 0.49)
        feed(pipeline, tone(1_600), rate: 16_000)
        #expect(!packets.sizes.isEmpty)
        #expect(pipeline.digitalSilence == 0)
        // Un silence parfait au milieu de l'écoute (micro qui coupe le bruit) passe tel quel.
        let before = packets.sizes.count
        feed(pipeline, [Float](repeating: 0, count: 16_000), rate: 16_000)
        #expect(packets.sizes.count >= before + 49)
        _ = pipeline.close()
    }

    @Test func aMicrophoneThatStaysSilentIsStillHeardAsReady() throws {
        let packets = Packets()
        let pipeline = try pipeline(packets)
        defer { try? FileManager.default.removeItem(at: pipeline.url.deletingLastPathComponent()) }
        feed(pipeline, [Float](repeating: 0, count: 16_000), rate: 16_000)
        #expect(!packets.sizes.isEmpty)
        _ = pipeline.close()
    }

    @Test func theLoudestChannelIsKeptAtFullLevel() throws {
        let packets = Packets()
        let pipeline = try pipeline(packets)
        defer { try? FileManager.default.removeItem(at: pipeline.url.deletingLastPathComponent()) }
        let voice = tone(16_000, level: 0.5)
        var interleaved = [Float](repeating: 0, count: voice.count * 3)
        for (index, sample) in voice.enumerated() {
            interleaved[index * 3] = sample * 0.01
            interleaved[index * 3 + 2] = sample
        }
        feed(pipeline, interleaved, channels: 3, rate: 16_000)
        _ = pipeline.close()
        let peak = packets.samples.map { abs(Int($0)) }.max() ?? 0
        #expect(abs(Double(peak) / 32_768 - 0.5) < 0.02)
    }

    @Test func anotherMicrophoneContinuesTheSameFile() throws {
        let packets = Packets()
        let pipeline = try pipeline(packets)
        defer { try? FileManager.default.removeItem(at: pipeline.url.deletingLastPathComponent()) }
        feed(pipeline, tone(24_000), rate: 24_000)
        feed(pipeline, tone(48_000), rate: 48_000)
        let recorded = pipeline.close()
        #expect(abs(recorded.duration - 2) < 0.02)
        feed(pipeline, tone(1_600), rate: 16_000)
        #expect(packets.samples.count == Int((recorded.duration * 16_000).rounded()))
    }

    @Test func severalStreamsAreInterleavedAsOneFrame() {
        let tank = SampleTank(sampleRate: 1_000, channels: 3)
        var stereo: [Float] = [1, 2, 11, 12], mono: [Float] = [3, 13]
        let list = AudioBufferList.allocate(maximumBuffers: 2)
        defer { free(list.unsafeMutablePointer) }
        stereo.withUnsafeMutableBytes { first in
            mono.withUnsafeMutableBytes { second in
                list[0] = AudioBuffer(mNumberChannels: 2, mDataByteSize: UInt32(first.count), mData: first.baseAddress)
                list[1] = AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(second.count), mData: second.baseAddress)
                #expect(!tank.write(list.unsafePointer))
            }
        }
        var taken: [Float] = []
        tank.take { samples, channels in
            #expect(channels == 3)
            taken = Array(samples)
        }
        #expect(taken == [1, 2, 3, 11, 12, 13])
        tank.take { _, _ in Issue.record("rien n'attend plus") }
    }

    @Test func theWorkerIsWokenOncePerBatch() {
        let tank = SampleTank(sampleRate: 1_000, channels: 1)
        var samples = [Float](repeating: 0.5, count: 10)
        let list = AudioBufferList.allocate(maximumBuffers: 1)
        defer { free(list.unsafeMutablePointer) }
        samples.withUnsafeMutableBytes { bytes in
            list[0] = AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(bytes.count), mData: bytes.baseAddress)
            // Un lot : 20 ms, soit 20 échantillons à 1 kHz.
            #expect([1, 2, 3, 4].map { _ in tank.write(list.unsafePointer) } == [false, true, false, false])
            tank.take { taken, _ in #expect(taken.count == 40) }
            #expect(!tank.write(list.unsafePointer))
            #expect(tank.write(list.unsafePointer))
        }
    }
}

@Suite(.timeLimit(.minutes(1)))
struct AudioCaptureTests {
    private func directory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("wispad-ecoute-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func files(_ directory: URL) -> [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
    }

    @Test func aListeningWritesItsFileAndGivesItsMicrophoneBack() async throws {
        let directory = try directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let microphone = FakeMicrophone()
        let capture = AudioCapture { _ in [microphone.candidate()] }
        let url = try await capture.start(directory: directory)
        #expect(capture.isRunning)
        microphone.send(tone(16_000))
        let stopped = capture.stop()
        #expect(stopped.url == url)
        #expect(stopped.duration == 1)
        #expect(!capture.isRunning)
        #expect(await waits { microphone.closed == 1 })
        #expect(capture.stop().url == nil)
    }

    @Test func aStuckStartIsAbandonedAndTheNextListeningOpensAtOnce() async throws {
        let directory = try directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let stuck = FakeMicrophone("a", .hangs), healthy = FakeMicrophone("b")
        let broken = OSAllocatedUnfairLock(initialState: true)
        let capture = AudioCapture { _ in [(broken.withLock { $0 } ? stuck : healthy).candidate(limit: 30)] }
        let starting = Task { try await capture.start(directory: directory) }
        #expect(await waits { capture.isRunning })
        capture.abandonStart()
        await #expect(throws: CancellationError.self) { try await starting.value }
        #expect(files(directory).isEmpty)
        broken.withLock { $0 = false }
        _ = try await capture.start(directory: directory)
        #expect(healthy.isOpen)
        // L'ancien appel revient pendant la nouvelle écoute : il ne touche que son propre micro.
        stuck.release()
        try await Task.sleep(nanoseconds: 20_000_000)
        #expect(!stuck.isOpen)
        #expect(healthy.isOpen)
        _ = capture.stop()
    }

    @Test func aRefusedStartLeavesNoFile() async throws {
        let directory = try directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let capture = AudioCapture { _ in [FakeMicrophone("a", .fails).candidate()] }
        await #expect(throws: FakeMicrophone.Refused.self) { _ = try await capture.start(directory: directory) }
        #expect(files(directory).isEmpty)
        #expect(!capture.isRunning)
    }

    @Test func restartingLeavesAListeningThatHearsAlone() async throws {
        let directory = try directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        // Un micro neuf à chaque essai, comme en vrai.
        let tried = OSAllocatedUnfairLock(initialState: [FakeMicrophone]())
        let capture = AudioCapture { _ in
            let microphone = FakeMicrophone()
            tried.withLock { $0.append(microphone) }
            return [microphone.candidate()]
        }
        _ = try await capture.start(directory: directory)
        try await capture.restart()
        #expect(tried.withLock { $0.count } == 2)
        tried.withLock { $0[1] }.send(tone(320))
        try await capture.restart()
        #expect(tried.withLock { $0.count } == 2)
        #expect(await waits { tried.withLock { $0[0] }.closed == 1 })
        _ = capture.stop()
        await #expect(throws: CancellationError.self) { try await capture.restart() }
    }

    @Test func eachListeningKeepsItsOwnOutputs() async throws {
        let directory = try directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let microphone = FakeMicrophone()
        let capture = AudioCapture { _ in [microphone.candidate()] }
        let first = OSAllocatedUnfairLock(initialState: 0), second = OSAllocatedUnfairLock(initialState: 0)
        capture.onPCM = { data in first.withLock { $0 += data.count } }
        _ = try await capture.start(directory: directory)
        capture.onPCM = { data in second.withLock { $0 += data.count } }
        microphone.send(tone(320))
        _ = capture.stop()
        #expect(first.withLock { $0 } == 640)
        #expect(second.withLock { $0 } == 0)
    }

    @Test func microphonesAreTriedFromTheChosenOneToTheMacsOwn() {
        let builtIn = AudioInputDevice(uid: "mac", name: "Micro du Mac", transport: .builtIn)
        let headset = AudioInputDevice(uid: "casque", name: "Casque", transport: .bluetooth)
        let table = AudioInputDevice(uid: "table", name: "Micro de table", transport: .wired)
        let loop = AudioInputDevice(uid: "boucle", name: "Boucle", transport: .virtual)
        let phone = AudioInputDevice(uid: "iphone", name: "iPhone", transport: .continuity)
        let all = [loop, phone, headset, table, builtIn]
        func order(_ chosen: String?, _ system: AudioInputDevice?, _ lost: Set<String> = []) -> [String] {
            AudioInputDevices.order(all, chosen: chosen, systemDefault: system, excluding: lost).map(\.uid)
        }
        #expect(order(nil, headset) == ["casque", "mac", "table"])
        #expect(order("table", headset) == ["table", "casque", "mac"])
        #expect(order("debranche", builtIn) == ["mac", "table"])
        #expect(order(nil, headset, ["casque"]) == ["mac", "table"])
        // Un micro virtuel choisi par l'utilisateur est respecté ; jamais pris de lui-même.
        #expect(order(nil, loop) == ["boucle", "mac", "table"])
    }
}
