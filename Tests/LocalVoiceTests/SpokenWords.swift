import Foundation
@testable import LocalVoice

/// Fausse parole : chaque mot est un son dont l'amplitude porte son numéro. `Reader` le relit sans modèle : un mot perdu,
/// coupé en deux ou écrit deux fois se voit aussitôt.
struct SpokenWords {
    static let base = 6_000
    var pcm = Data()
    private(set) var count = 0
    /// Une phrase sur `sentence` mots.
    static let sentence = 7

    mutating func silence(_ seconds: Double) { append(value: 0, seconds: seconds) }

    mutating func word(_ seconds: Double) {
        append(value: Int16(Self.base + count), seconds: seconds)
        count += 1
    }

    var expected: String { Self.text(0..<count, closing: true) }

    static func text(_ range: Range<Int>, closing: Bool) -> String {
        range.map { index in
            let ends = index % sentence == sentence - 1 || (closing && index == range.upperBound - 1)
            return "m\(index)" + (ends ? "." : "")
        }.joined(separator: " ")
    }

    private mutating func append(value: Int16, seconds: Double) {
        let samples = (0..<Int(seconds * SpeechWindows.sampleRate)).map { ($0.isMultiple(of: 2) ? value : -value).littleEndian }
        samples.withUnsafeBytes { pcm.append(contentsOf: $0) }
    }

    static func random(words: Int, seed: UInt64, pauses: ClosedRange<Double> = 0.03...0.9) -> SpokenWords {
        var generator = Seeded(state: seed)
        var speech = SpokenWords()
        speech.silence(Double.random(in: 0...0.8, using: &generator))
        for _ in 0..<words {
            speech.word(Double.random(in: 0.12...0.6, using: &generator))
            speech.silence(Double.random(in: pauses, using: &generator))
        }
        return speech
    }
}

struct Seeded: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return state ^ (state >> 29)
    }
}

/// Relit `SpokenWords`. Comme le vrai modèle, il pose un point au bout de chaque extrait, même en pleine phrase.
final class Reader: SpeechRecognizing, @unchecked Sendable {
    private let lock = NSLock()
    private var _calls: [Double] = []
    private var _languages: [String?] = []
    var delay: TimeInterval = 0
    var failure: Error?

    /// Durée de chaque extrait transcrit.
    var calls: [Double] { lock.withLock { _calls } }
    var languages: [String?] { lock.withLock { _languages } }

    func transcribe(_ samples: [Float], language: String?, isCancelled: @escaping @Sendable () -> Bool) throws -> Heard {
        if let failure { throw failure }
        let limit = Date().addingTimeInterval(delay)
        repeat {
            if isCancelled() { throw VoiceRuntimeError.cancelled }
            if delay > 0 { Thread.sleep(forTimeInterval: 0.002) }
        } while Date() < limit
        lock.withLock {
            _calls.append(Double(samples.count) / SpeechWindows.sampleRate)
            _languages.append(language)
        }
        var words: [Heard.Word] = []
        var index = 0
        while index < samples.count {
            let value = abs(Int((samples[index] * 32_768).rounded()))
            guard value >= SpokenWords.base else { index += 1; continue }
            let first = index
            while index < samples.count, abs(Int((samples[index] * 32_768).rounded())) == value { index += 1 }
            let number = value - SpokenWords.base
            let ends = number % SpokenWords.sentence == SpokenWords.sentence - 1
            words.append(.init("m\(number)" + (ends ? "." : ""), start: Double(first) / SpeechWindows.sampleRate,
                               end: Double(index) / SpeechWindows.sampleRate))
        }
        if let last = words.indices.last, !words[last].text.hasSuffix(".") { words[last].text += "." }
        return Heard(text: words.map(\.text).joined(separator: " "), words: words)
    }
}
