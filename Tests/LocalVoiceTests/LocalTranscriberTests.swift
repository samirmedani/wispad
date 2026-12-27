import Foundation
import Testing
@testable import LocalVoice
import WispadCore

@Suite struct LocalTranscriberTests {
    private let queue = DispatchQueue(label: "tests.voix-locale")

    /// Envoie la parole par paquets de 20 ms, comme le micro.
    private func feed(_ speech: SpokenWords, to transcriber: LocalTranscriber) {
        var offset = 0
        while offset < speech.pcm.count {
            let end = min(offset + 640, speech.pcm.count)
            transcriber.append(speech.pcm[offset..<end])
            offset = end
        }
    }

    @Test(arguments: 0..<40)
    func everyWordIsWrittenOnceAndInOrder(_ seed: Int) async throws {
        var generator = Seeded(state: UInt64(seed) &+ 11)
        let speech = SpokenWords.random(words: Int.random(in: 1...120, using: &generator), seed: UInt64(seed),
                                        pauses: seed % 3 == 0 ? 0.03...0.15 : 0.03...0.9)
        let reader = Reader()
        let transcriber = LocalTranscriber(recognizer: reader, queue: queue, language: "fr")
        // Une file lente, une rapide : les demandes se remplacent, attendent ou s'interrompent.
        reader.delay = seed % 4 == 0 ? 0.01 : 0
        feed(speech, to: transcriber)
        #expect(try await transcriber.finish() == speech.expected)
    }

    /// Le silence qui suit chaque phrase garde sa place et sa durée, que la phrase soit déjà figée ou dans la dernière fenêtre.
    @Test(arguments: 0..<12)
    func pausesFollowTheSentences(_ seed: Int) async throws {
        var speech = SpokenWords(), expected: [SpokenPauses.Mark] = []
        var generator = Seeded(state: UInt64(seed) &+ 5)
        let sentences = 4 + seed
        for sentence in 1...sentences {
            for _ in 0..<SpokenWords.sentence { speech.word(0.3); speech.silence(0.05) }
            // Tranches de 20 ms, comme le niveau du micro.
            let pause = Double(Int.random(in: 10...100, using: &generator)) / 50
            speech.silence(pause)
            if sentence < sentences { expected.append(.init(words: sentence * SpokenWords.sentence, seconds: pause + 0.05)) }
        }
        let transcriber = LocalTranscriber(recognizer: Reader(), queue: queue, language: "fr")
        feed(speech, to: transcriber)
        let text = try await transcriber.finish(), pauses = transcriber.pauses
        #expect(pauses.heard == text)
        #expect(pauses.marks.map(\.words) == expected.map(\.words))
        for (mark, truth) in zip(pauses.marks, expected) { #expect(abs(mark.seconds - truth.seconds) < 0.01) }
    }

    /// « 20 %. » : le moteur ne place pas un signe seul, la phrase finit quand même.
    @Test func aSignAloneStillEndsTheSentence() {
        let heard = Heard(text: "Il monte à 20 %. Peut-être plus.", words: [
            .init("Il", start: 0, end: 0.2), .init("monte", start: 0.2, end: 0.5), .init("à", start: 0.5, end: 0.6), .init("20", start: 0.6, end: 1),
            .init("Peut-être", start: 2.5, end: 2.9), .init("plus.", start: 2.9, end: 3.2),
        ])
        #expect(SpeechWindows.pauses(in: heard) == [.init(words: 5, seconds: 1.5)])
    }

    @Test func aLongDictationLeavesAShortEnd() async throws {
        let speech = SpokenWords.random(words: 200, seed: 5, pauses: 0.05...0.5)
        let reader = Reader()
        let transcriber = LocalTranscriber(recognizer: reader, queue: queue, language: "fr")
        // Au rythme de la file : chaque demande a le temps d'aboutir, comme en vraie dictée.
        var offset = 0
        while offset < speech.pcm.count {
            let end = min(offset + 640, speech.pcm.count)
            transcriber.append(speech.pcm[offset..<end])
            offset = end
            queue.sync {}
        }
        let before = reader.calls.count
        #expect(try await transcriber.finish() == speech.expected)
        #expect(reader.calls.count - before <= 1)
        #expect((reader.calls.last ?? 99) < 15)
        #expect(reader.calls.max()! < 29)
    }

    @Test func aPauseBeforeTheEndLeavesNothingToDo() async throws {
        var speech = SpokenWords()
        speech.word(0.4); speech.silence(0.1); speech.word(0.4); speech.silence(0.6)
        let reader = Reader()
        let transcriber = LocalTranscriber(recognizer: reader, queue: queue, language: "fr")
        let settled = OSAllocatedBox<[Bool]>([])
        transcriber.onText = { _, isSettled in settled.update { $0.append(isSettled) } }
        feed(speech, to: transcriber)
        queue.sync {}
        #expect(reader.calls.count == 1)
        #expect(settled.value == [true])
        #expect(try await transcriber.finish() == "m0 m1.")
        #expect(reader.calls.count == 1)
    }

    @Test func silenceNeverReachesTheModel() async throws {
        let reader = Reader()
        let transcriber = LocalTranscriber(recognizer: reader, queue: queue, language: nil)
        transcriber.append(Data(count: 32_000 * 3))
        #expect(try await transcriber.finish() == "")
        #expect(reader.calls.isEmpty)
    }

    /// Niveau de 20 ms en 20 ms : demandes de transcription faites pendant ce temps.
    private func asks(_ levels: [Double]) -> (count: Int, voice: Bool) {
        var windows = SpeechWindows()
        let count = levels.reduce(0) { $0 + (windows.note(count: 320, rms: $1) == nil ? 0 : 1) }
        return (count, windows.close() != nil || count > 0)
    }

    @Test func aFanIsNotAVoice() {
        for level in [0.002, 0.004, 0.012] {
            var generator = Seeded(state: 3)
            let fan = (0..<1_500).map { _ in level * Double.random(in: 0.8...1.25, using: &generator) }
            #expect(asks(fan).voice == false, "fond à \(level)")
        }
    }

    /// Voix basse dans une pièce calme, voix normale devant un ventilateur, voix qui commence au premier paquet.
    @Test(arguments: [(0.0006, 0.005), (0.004, 0.05), (0.0, 0.08), (0.012, 0.12)])
    func aVoiceIsHeardAboveTheRoom(_ room: Double, _ voice: Double) {
        let syllables = (0..<12).flatMap { _ in [Double](repeating: voice, count: 7) + [Double](repeating: room, count: 2) }
        let pause = [Double](repeating: room, count: 25)
        #expect(asks(syllables + pause).count == 1)
        #expect(asks(pause + syllables + pause + syllables + pause).count == 2)
    }

    /// Une phrase finit souvent bien plus bas qu'elle n'a commencé, et parfois sans aucun creux depuis plusieurs secondes.
    @Test(arguments: [0.004, 0.008, 0.02], [0, 5])
    func aQuietEndingIsNeverLeftOut(_ ending: Double, _ silence: Int) {
        var windows = SpeechWindows()
        var covered = 0
        for frame in 0..<400 { covered = windows.note(count: 320, rms: frame % 40 < 38 ? 0.12 : 0.03)?.upperBound ?? covered }
        for _ in 0..<20 { covered = windows.note(count: 320, rms: ending)?.upperBound ?? covered }
        for _ in 0..<silence { covered = windows.note(count: 320, rms: 0.0004)?.upperBound ?? covered }
        covered = windows.close()?.upperBound ?? covered
        #expect(covered >= 420 * 320)
    }

    @Test func theFirstWordIsKeptWhole() {
        var windows = SpeechWindows()
        // Un début soufflé, puis la voix.
        for _ in 0..<10 { _ = windows.note(count: 320, rms: 0.0004) }
        for _ in 0..<8 { _ = windows.note(count: 320, rms: 0.0012) }
        for _ in 0..<40 { _ = windows.note(count: 320, rms: 0.1) }
        #expect(windows.close()?.lowerBound == 0)
    }

    @Test func packetsOfAnySizeAreHeardTheSameWay() async throws {
        let speech = SpokenWords.random(words: 30, seed: 21)
        for size in [2, 322, 1_920, 64_000] {
            let transcriber = LocalTranscriber(recognizer: Reader(), queue: queue, language: "fr")
            for offset in stride(from: 0, to: speech.pcm.count, by: size) {
                transcriber.append(speech.pcm[offset..<min(offset + size, speech.pcm.count)])
            }
            #expect(try await transcriber.finish() == speech.expected)
        }
    }

    @Test func aShortExtractGetsTheLanguageOfThePerson() async throws {
        let reader = Reader()
        var speech = SpokenWords()
        speech.word(0.5); speech.silence(0.4)
        let transcriber = LocalTranscriber(recognizer: reader, queue: queue, language: nil, likelyLanguage: "fr")
        feed(speech, to: transcriber)
        _ = try await transcriber.finish()
        #expect(reader.languages == ["fr"])
    }

    @Test func cancellingAnswersAtOnceAndWritesNothingMore() async throws {
        let reader = Reader()
        reader.delay = 5
        let transcriber = LocalTranscriber(recognizer: reader, queue: queue, language: "fr")
        let heard = OSAllocatedBox<Int>(0)
        transcriber.onText = { _, _ in heard.update { $0 += 1 } }
        feed(.random(words: 4, seed: 2), to: transcriber)
        let end = Task { try await transcriber.finish() }
        try await Task.sleep(for: .milliseconds(30))
        transcriber.cancel()
        await #expect(throws: CancellationError.self) { try await end.value }
        queue.sync {}
        #expect(heard.value == 0)
        await #expect(throws: CancellationError.self) { try await transcriber.finish() }
    }

    @Test func aFailureIsReportedNotSwallowed() async throws {
        let reader = Reader()
        reader.failure = VoiceRuntimeError.failed("mémoire")
        let transcriber = LocalTranscriber(recognizer: reader, queue: queue, language: "fr")
        feed(.random(words: 4, seed: 3), to: transcriber)
        await #expect(throws: VoiceRuntimeError.failed("mémoire")) { try await transcriber.finish() }
    }

    @Test func aFinishedRecordingGoesThroughTheSameWindows() async throws {
        let speech = SpokenWords.random(words: 90, seed: 9)
        #expect(try await LocalTranscriber.transcribe(pcm: speech.pcm, recognizer: Reader(), queue: queue, language: "fr") == speech.expected)
    }
}

final class OSAllocatedBox<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value
    init(_ value: Value) { stored = value }
    var value: Value { lock.withLock { stored } }
    func update(_ body: (inout Value) -> Void) { lock.withLock { body(&stored) } }
}
