import AVFoundation
import Foundation
import os
import Testing
@testable import WispadCore

struct SpeechNetworkAndConsensusTests {
    private static func makeSampleWAV(durationSeconds: Double = 0.25, sampleRate: Int = 16_000) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("wispad-test-\(UUID().uuidString).wav")
        let count = max(160, Int(Double(sampleRate) * durationSeconds))
        var pcm = Data(capacity: count * 2)
        for i in 0..<count {
            let phase = Double(i) * 440.0 * 2.0 * .pi / Double(sampleRate)
            var sample = Int16(sin(phase) * 12_000)
            withUnsafeBytes(of: &sample) { pcm.append(contentsOf: $0) }
        }
        var wav = WAVHeader.make(dataBytes: pcm.count, sampleRate: sampleRate)
        wav.append(pcm)
        try wav.write(to: url)
        return url
    }

    @Test func flacCompressionProducesValidSmallerLosslessFile() throws {
        let wavURL = try Self.makeSampleWAV(durationSeconds: 0.4)
        defer { try? FileManager.default.removeItem(at: wavURL) }

        let flacURL = try AudioCompressor.encodeFLAC(fromWAV: wavURL)
        defer { try? FileManager.default.removeItem(at: flacURL) }

        let wavSize = (try Data(contentsOf: wavURL)).count
        let flacData = try Data(contentsOf: flacURL)
        #expect(flacData.prefix(4) == Data("fLaC".utf8))
        #expect(flacData.count < wavSize)

        let decoded = try AVAudioFile(forReading: flacURL)
        #expect(decoded.fileFormat.sampleRate == 16_000)
        #expect(decoded.fileFormat.channelCount == 1)
        #expect(decoded.length == 6_400)
    }

    /// Les deux fournisseurs acceptent les codes ISO 639-1 des quatorze langues ; en automatique, rien n'est envoyé. La mise en
    /// forme française du serveur ne touche pas les autres langues, et la réponse revient telle quelle.
    @Test(arguments: DictationLanguage.allCases)
    func eachProviderReceivesItsLanguageCode(language: DictationLanguage) async throws {
        let wavURL = try Self.makeSampleWAV(durationSeconds: 0.2)
        defer { try? FileManager.default.removeItem(at: wavURL) }
        let phrase = language == .auto ? "Er kommt v. 8 Uhr." : WorldPhrases.all[language]![0]
        for provider in ProviderID.allCases {
            let request = SpeechRequest(provider: provider, liveModel: "m", fileModel: "m", apiKey: "fixture-key", language: language, keyterms: [], prompt: "")
            let bodies = OSAllocatedUnfairLock(initialState: [String]())
            let answer = try JSONSerialization.data(withJSONObject: ["text": phrase])
            let text = try await BatchTranscriber.transcribe(fileURL: wavURL, request: request) { http in
                bodies.withLock { $0.append(String(decoding: http.httpBody ?? Data(), as: UTF8.self)) }
                return (answer, HTTPURLResponse(url: http.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            }
            #expect(text == phrase)
            let body = try #require(bodies.withLock { $0 }.first), separator = "\r\n\r\n"
            if language == .auto {
                #expect(!body.contains("name=\"language\""))
            } else {
                #expect(body.contains("name=\"language\"\(separator)\(language.rawValue)\r\n"))
                if provider == .xai { #expect(body.contains("name=\"format\"\(separator)\(language == .french)\r\n")) }
            }
        }
    }

    @Test func batchTranscriberSendsFLACAndDisablesXAIFormatInEnglishWithWAVFallback() async throws {
        let wavURL = try Self.makeSampleWAV(durationSeconds: 0.2)
        defer { try? FileManager.default.removeItem(at: wavURL) }

        final class Capture: @unchecked Sendable {
            private let lock = NSLock()
            var requests: [URLRequest] = []
            func append(_ req: URLRequest) { lock.withLock { requests.append(req) } }
        }
        let capture = Capture()
        let okTransport: TextCleaner.HTTPTransport = { req in
            capture.append(req)
            let res = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (Data(#"{"text":"Sixty frames per second."}"#.utf8), res)
        }

        let englishXAI = SpeechRequest(provider: .xai, liveModel: "grok-voice-transcribe-2.0",
                                       fileModel: "grok-voice-transcribe-2.0", apiKey: "fixture-key",
                                       language: .english, keyterms: [], prompt: "")
        let text = try await BatchTranscriber.transcribe(fileURL: wavURL, request: englishXAI, transport: okTransport)
        #expect(text == "Sixty frames per second.")

        let firstBody = String(decoding: capture.requests[0].httpBody ?? Data(), as: UTF8.self)
        #expect(firstBody.contains(#"name="format"\#( "\r\n\r\n" )false"#))
        #expect(!firstBody.contains(#"name="format"\#( "\r\n\r\n" )true"#))
        #expect(firstBody.contains(#"filename="dictation.flac""#))
        #expect(firstBody.contains("Content-Type: audio/flac"))

        // En français, `format=true` reste actif.
        let frenchXAI = SpeechRequest(provider: .xai, liveModel: "grok-voice-transcribe-2.0",
                                      fileModel: "grok-voice-transcribe-2.0", apiKey: "fixture-key",
                                      language: .french, keyterms: [], prompt: "")
        _ = try await BatchTranscriber.transcribe(fileURL: wavURL, request: frenchXAI, transport: okTransport)
        let secondBody = String(decoding: capture.requests[1].httpBody ?? Data(), as: UTF8.self)
        #expect(secondBody.contains(#"name="format"\#( "\r\n\r\n" )true"#))

        // Repli WAV automatique si le fichier ne peut pas être encodé en FLAC.
        let badWAV = FileManager.default.temporaryDirectory.appendingPathComponent("wispad-bad-\(UUID().uuidString).wav")
        try Data(repeating: 0, count: 64).write(to: badWAV)
        defer { try? FileManager.default.removeItem(at: badWAV) }
        _ = try await BatchTranscriber.transcribe(fileURL: badWAV, request: englishXAI, transport: okTransport)
        let fallbackBody = String(decoding: capture.requests[2].httpBody ?? Data(), as: UTF8.self)
        #expect(fallbackBody.contains(#"filename="dictation.wav""#))
        #expect(fallbackBody.contains("Content-Type: audio/wav"))
    }

    @Test func liveSessionUsesVad025WakesTailContinuationAndDeallocatesCleanly() async throws {
        var endpointURL: URL?
        weak var weakSession: LiveSpeechSession?
        let elapsed: TimeInterval
        do {
            let session = LiveSpeechSession(request: SpeechRequest(
                provider: .xai, liveModel: "grok-voice-transcribe-2.0", fileModel: "grok-voice-transcribe-2.0",
                apiKey: "fixture", language: .french, keyterms: [], prompt: ""
            ))
            weakSession = session
            session.tailFinalWaitSeconds = 8.0
            session.finalReplySeconds = 8.0
            endpointURL = session.endpoint()
            session.handle(.string(#"{"type":"transcript.created"}"#))
            session.send(Data(repeating: 1, count: 3200))

            let start = Date()
            async let finished = session.finish()
            try? await Task.sleep(nanoseconds: 50_000_000)
            // Réveil immédiat via CheckedContinuation dès que endingFinalized + couverture ou done arrive.
            session.handle(.string(#"{"type":"transcript.partial","text":"Bonjour","is_final":true,"speech_final":true,"start":0,"duration":0.1}"#))
            let result = try await finished
            elapsed = Date().timeIntervalSince(start)
            #expect(result.text == "Bonjour")
            session.cancel()
        }
        #expect(elapsed < 4.5)
        let components = URLComponents(url: endpointURL!, resolvingAgainstBaseURL: false)
        let vad = components?.queryItems?.first(where: { $0.name == "vad_threshold" })?.value
        #expect(vad == "0.25")
        // Laisse les files internes (`outbound.async`) relâcher leur référence faible temporaire.
        for _ in 0..<50 where weakSession != nil {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(weakSession == nil)
    }

    @Test func xaiCleanupSendsStableConversationHeaderPerModelAndLanguage() async {
        let capture = HeaderCapture()
        let transport: TextCleaner.HTTPTransport = { req in
            await capture.record(req)
            let res = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            let json = #"{"choices":[{"message":{"content":"Test."},"finish_reason":"stop"}],"usage":{"prompt_tokens":10,"completion_tokens":3}}"#
            return (Data(json.utf8), res)
        }
        let speech = SpeechRequest(
            provider: .xai, liveModel: "fixture", fileModel: "fixture", apiKey: "fixture",
            language: .french, keyterms: [], prompt: "",
            cleanupChoice: .grokNonReasoning, chosenCleanupKey: "fixture", cleanupRelay: .off
        )
        _ = await TextCleaner.clean(transcript: "test un", request: CorrectionRequest(transcript: "test un", language: .french),
                                    speech: speech, enabled: true, transport: transport)
        _ = await TextCleaner.clean(transcript: "test deux", request: CorrectionRequest(transcript: "test deux", language: .french),
                                    speech: speech, enabled: true, transport: transport)
        _ = await TextCleaner.clean(transcript: "test three", request: CorrectionRequest(transcript: "test three", language: .english),
                                    speech: speech, enabled: true, transport: transport)

        let headers = await capture.convIDs
        #expect(headers.count == 3)
        #expect(!headers[0].isEmpty)
        #expect(headers[0] == headers[1])
        #expect(headers[0] != headers[2])
    }

    @Test func prewarmRequestsAreIdempotentZeroCostAndThrottledPerHost() {
        let tracker = TextCleaner.PrewarmTracker()
        let speech = SpeechRequest(
            provider: .xai, liveModel: "fixture", fileModel: "fixture", apiKey: "fixture-voice",
            language: .french, keyterms: [], prompt: "",
            cleanupKey: "fixture-ds-\(UUID().uuidString)", fallbackKey: nil
        )
        let t0 = Date()
        let first = TextCleaner.makePrewarmRequests(for: speech, now: t0, tracker: tracker)
        #expect(first.contains { $0.httpMethod == "HEAD" && $0.url?.host == "api.deepseek.com" })
        #expect(first.contains { $0.httpMethod == "HEAD" && $0.url?.host == "api.x.ai" })

        // Même fenêtre < 60 s : aucune requête répétée.
        let throttled = TextCleaner.makePrewarmRequests(for: speech, now: t0.addingTimeInterval(30), tracker: tracker)
        #expect(throttled.isEmpty)

        // Après 60 s : autorisé de nouveau.
        let renewed = TextCleaner.makePrewarmRequests(for: speech, now: t0.addingTimeInterval(61), tracker: tracker)
        #expect(!renewed.isEmpty)
    }

    @Test func sseStreamingFailsOverOn135sTTFTStallAndAssemblesUsage() async throws {
        let speech = SpeechRequest(
            provider: .xai, liveModel: "fixture", fileModel: "fixture", apiKey: "fixture",
            language: .french, keyterms: [], prompt: "",
            cleanupKey: "fixture-ds", fallbackKey: "fixture-openai"
        )
        // Dictée longue (3 200 car. → budget route = 2,5 + 4,0 = 6,5 s) pour prouver que la bascule 1,35 s déclenche
        // bien avant le délai de route même sous forte contention CPU parallèle.
        let longTranscript = Array(repeating: "Bonjour Paul.", count: 250).joined(separator: " ")
        let halfIndex = longTranscript.index(longTranscript.startIndex, offsetBy: longTranscript.count / 2)
        let part1 = String(longTranscript[..<halfIndex])
        let part2 = String(longTranscript[halfIndex...])
        let escaped1 = part1
        let escaped2 = part2

        let counter = AttemptCounter()
        let streamTransport: TextCleaner.StreamTransport = { req in
            let attempt = await counter.next()
            let res = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            if attempt == 0 {
                // Premier fournisseur muet (TTFT bloqué après headers) -> doit basculer vers 1,35 s au lieu de 6,5 s.
                let stalled = AsyncThrowingStream<String, Error> { continuation in
                    let task = Task {
                        try? await Task.sleep(nanoseconds: 10_000_000_000)
                        continuation.finish()
                    }
                    continuation.onTermination = { _ in task.cancel() }
                }
                return (stalled, res)
            }
            let fast = AsyncThrowingStream<String, Error> { continuation in
                let obj1: [String: Any] = ["choices": [["delta": ["content": escaped1]]]]
                let obj2: [String: Any] = ["choices": [["delta": ["content": escaped2], "finish_reason": "stop"]]]
                if let d1 = try? JSONSerialization.data(withJSONObject: obj1),
                   let s1 = String(data: d1, encoding: .utf8) {
                    continuation.yield("data: \(s1)")
                }
                if let d2 = try? JSONSerialization.data(withJSONObject: obj2),
                   let s2 = String(data: d2, encoding: .utf8) {
                    continuation.yield("data: \(s2)")
                }
                continuation.yield(#"data: {"choices":[],"usage":{"prompt_tokens":120,"prompt_tokens_details":{"cached_tokens":100},"completion_tokens":4}}"#)
                continuation.yield("data: [DONE]")
                continuation.finish()
            }
            return (fast, res)
        }

        let start = Date()
        let outcome = await TextCleaner.clean(
            transcript: longTranscript,
            request: CorrectionRequest(transcript: longTranscript),
            speech: speech,
            enabled: true,
            transport: nil,
            streamTransport: streamTransport
        )
        let elapsed = Date().timeIntervalSince(start)
        #expect(outcome.text == longTranscript)
        #expect(outcome.usage?.api == .openAICleanup)
        #expect(outcome.usage?.tokens == TokenUsage(input: 20, cachedInput: 100, output: 4))
        #expect(outcome.failedUsages.count == 1)
        #expect(outcome.failedUsages.first?.failureCause == .timeout)
        // Prouve que le watchdog 1,35 s a basculé avant le budget de route de 6,5 s.
        #expect(elapsed < 4.5)
    }

    @Test func hybridConsensusGatesBatchVerificationOnNormalizedLCSJaccard() {
        #expect(TranscriptConsensus.defaultMinimumScore == 0.65)
        let agreed = TranscriptConsensus.shouldSkipBatch(
            stream: "On garde vingt gigas pour le test d'aujourd'hui.",
            localHearing: "on garde 20 Go pour le test d'aujourd'hui",
            endingFinalized: true
        )
        #expect(agreed)

        let unfinalized = TranscriptConsensus.shouldSkipBatch(
            stream: "On garde vingt gigas pour le test d'aujourd'hui.",
            localHearing: "On garde vingt gigas pour le test d'aujourd'hui.",
            endingFinalized: false
        )
        #expect(!unfinalized)

        let disagreed = TranscriptConsensus.shouldSkipBatch(
            stream: "Il faut nettoyer le dataset avant l'entraînement.",
            localHearing: "Il faut nettoyer le data cette avant le rangement.",
            endingFinalized: true
        )
        #expect(!disagreed)

        #expect(!TranscriptConsensus.shouldSkipBatch(stream: "", localHearing: "", endingFinalized: true))
        #expect(!TranscriptConsensus.shouldSkipBatch(stream: "Bonjour", localHearing: nil, endingFinalized: true))
    }
}

private actor HeaderCapture {
    private(set) var convIDs: [String] = []
    func record(_ req: URLRequest) {
        convIDs.append(req.value(forHTTPHeaderField: "x-grok-conv-id") ?? "")
    }
}

private actor AttemptCounter {
    private var count = 0
    func next() -> Int {
        defer { count += 1 }
        return count
    }
}
