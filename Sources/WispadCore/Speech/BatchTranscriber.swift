import Foundation

public enum BatchTranscriber {
    /// Un long enregistrement dépasse la limite d'envoi des services (25 Mo, treize minutes) : il part en plusieurs morceaux,
    /// coupés dans une pause.
    public static func transcribe(fileURL: URL, request: SpeechRequest) async throws -> String {
        try await inPieces(fileURL: fileURL) { try await transcribeLive(fileURL: $0, request: request) }
    }

    static func inPieces(fileURL: URL, maxChunkBytes: Int = WAVChunker.defaultMaxChunkBytes,
                         transcribe: (URL) async throws -> String) async throws -> String {
        let split = try await BlockingQueue.run(label: "wispad.audio-decoupe") {
            try WAVChunker.splitIfNeeded(fileURL: fileURL, maxChunkBytes: maxChunkBytes)
        }
        defer { for temporary in split.temporaryURLs { try? FileManager.default.removeItem(at: temporary) } }
        var parts: [String] = []
        for url in split.urls {
            try Task.checkCancellation()
            let part = try await transcribe(url).trimmingCharacters(in: .whitespacesAndNewlines)
            if !part.isEmpty { parts.append(part) }
        }
        return parts.joined(separator: " ")
    }

    /// Transport substituable dans les tests, comme pour la correction : aucune clé ni requête réelle. `readFile` : la
    /// lecture de l'audio, remplacée dans les tests.
    static func transcribe(fileURL: URL, request: SpeechRequest, transport: TextCleaner.HTTPTransport,
                           readFile: (@Sendable (URL) throws -> Data)? = nil) async throws -> String {
        guard !request.isLocal else { throw SpeechError.staysHere }
        let (endpoint, fields) = batchEndpointAndFields(for: request)
        let boundary = "WispadBoundary\(UUID().uuidString.replacingOccurrences(of: "-", with: ""))"
        let (body, temporaryAudioURL) = try await buildMultipartData(
            fields: fields,
            fileURL: fileURL,
            boundary: boundary,
            readFile: readFile
        )
        defer {
            if let temporaryAudioURL { try? FileManager.default.removeItem(at: temporaryAudioURL) }
        }
        var http = URLRequest(url: endpoint)
        http.httpMethod = "POST"
        http.setValue("Bearer \(request.apiKey)", forHTTPHeaderField: "Authorization")
        http.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        http.httpBody = body
        http.timeoutInterval = 60
        return try await textResponse(http, language: request.language, transport: transport)
    }

    private static func transcribeLive(fileURL: URL, request: SpeechRequest) async throws -> String {
        guard !request.isLocal else { throw SpeechError.staysHere }
        let (endpoint, fields) = batchEndpointAndFields(for: request)
        let boundary = "WispadBoundary\(UUID().uuidString.replacingOccurrences(of: "-", with: ""))"
        let multipartURL = try await buildMultipartFile(fields: fields, fileURL: fileURL, boundary: boundary)
        defer { try? FileManager.default.removeItem(at: multipartURL) }
        var http = URLRequest(url: endpoint)
        http.httpMethod = "POST"
        http.setValue("Bearer \(request.apiKey)", forHTTPHeaderField: "Authorization")
        http.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        http.timeoutInterval = 60
        let (data, response) = try await TextCleaner.sharedSession.upload(for: http, fromFile: multipartURL)
        return try parseTextResponse(data: data, response: response, language: request.language)
    }

    static func batchEndpointAndFields(for request: SpeechRequest) -> (URL, [(String, String)]) {
        switch request.provider {
        case .xai:
            var fields: [(String, String)] = [
                ("model", request.fileModel),
                ("filler_words", "false")
            ]
            if let language = request.language.xaiCode {
                // En anglais, `format=true` transforme « per second » en « per 2nd ». Ailleurs, le flux ne met rien en forme :
                // l'enregistrement non plus, pour que les deux disent la même chose.
                fields.append(("format", request.language == .french ? "true" : "false"))
                fields.append(("language", language))
            }
            for term in request.keyterms {
                fields.append(("keyterm", term))
            }
            return (URL(string: "https://api.x.ai/v1/stt")!, fields)
        case .openAI:
            var fields = [
                ("model", request.fileModel),
                ("prompt", String(request.prompt.prefix(800)))
            ]
            if let language = request.language.openAICodes.first, request.language != .auto {
                fields.append(("language", language))
            }
            return (URL(string: "https://api.openai.com/v1/audio/transcriptions")!, fields)
        }
    }

    private static func textResponse(_ request: URLRequest, language: DictationLanguage, transport: TextCleaner.HTTPTransport) async throws -> String {
        let (data, response) = try await transport(request)
        return try parseTextResponse(data: data, response: response, language: language)
    }

    private static func parseTextResponse(data: Data, response: URLResponse, language: DictationLanguage) throws -> String {
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            throw SpeechError.failure(APIFailureCause.status(status), "Transcription refusée (HTTP \(status)).")
        }
        let object = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let text = (object?["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        // « 2ᵈᵉ » et « v. » de la mise en forme française : rendus « seconde » et « vers », comme dans le flux en direct.
        guard language.spoken(in: text).hasGrammar else { return text }
        return SpokenAbbreviations.restore(SpokenOrdinals.restore(text))
    }

    private static func appendFormHeader(
        to data: inout Data,
        fields: [(String, String)],
        boundary: String,
        filename: String,
        mimeType: String
    ) {
        for (name, value) in fields {
            data.appendUTF8("--\(boundary)\r\n")
            data.appendUTF8("Content-Disposition: form-data; name=\"\(name)\"\r\n\r\n")
            data.appendUTF8("\(value)\r\n")
        }
        data.appendUTF8("--\(boundary)\r\n")
        data.appendUTF8("Content-Disposition: form-data; name=\"file\"; filename=\"\(filename)\"\r\n")
        data.appendUTF8("Content-Type: \(mimeType)\r\n\r\n")
    }

    private static func buildMultipartData(
        fields: [(String, String)],
        fileURL: URL,
        boundary: String,
        readFile: (@Sendable (URL) throws -> Data)?
    ) async throws -> (Data, URL?) {
        // L'audio est lu/encodé sur une file à lui, jamais sur un fil de Swift concurrency.
        try await BlockingQueue.run(label: "wispad.audio-envoi") {
            let fileData: Data
            let filename: String
            let mimeType: String
            var temporaryFLAC: URL?
            if let readFile {
                fileData = try readFile(fileURL)
                filename = "dictation.wav"
                mimeType = "audio/wav"
            } else if let flacURL = try? AudioCompressor.encodeFLAC(fromWAV: fileURL) {
                temporaryFLAC = flacURL
                fileData = try Data(contentsOf: flacURL)
                filename = "dictation.flac"
                mimeType = "audio/flac"
            } else {
                fileData = try Data(contentsOf: fileURL)
                filename = "dictation.wav"
                mimeType = "audio/wav"
            }
            var body = Data()
            appendFormHeader(to: &body, fields: fields, boundary: boundary, filename: filename, mimeType: mimeType)
            body.append(fileData)
            body.appendUTF8("\r\n--\(boundary)--\r\n")
            return (body, temporaryFLAC)
        }
    }

    private static func buildMultipartFile(
        fields: [(String, String)],
        fileURL: URL,
        boundary: String
    ) async throws -> URL {
        try await BlockingQueue.run(label: "wispad.audio-envoi") {
            let sourceURL: URL
            let filename: String
            let mimeType: String
            var temporaryFLAC: URL?
            if let flacURL = try? AudioCompressor.encodeFLAC(fromWAV: fileURL) {
                temporaryFLAC = flacURL
                sourceURL = flacURL
                filename = "dictation.flac"
                mimeType = "audio/flac"
            } else {
                sourceURL = fileURL
                filename = "dictation.wav"
                mimeType = "audio/wav"
            }
            defer {
                if let temporaryFLAC { try? FileManager.default.removeItem(at: temporaryFLAC) }
            }
            let multipartURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("wispad-upload-\(UUID().uuidString).multipart")
            FileManager.default.createFile(atPath: multipartURL.path, contents: nil, attributes: [.posixPermissions: 0o600])
            let writer = try FileHandle(forWritingTo: multipartURL)
            do {
                var header = Data()
                appendFormHeader(to: &header, fields: fields, boundary: boundary, filename: filename, mimeType: mimeType)
                try writer.write(contentsOf: header)
                let reader = try FileHandle(forReadingFrom: sourceURL)
                defer { try? reader.close() }
                while let chunk = try reader.read(upToCount: 65_536), !chunk.isEmpty {
                    try writer.write(contentsOf: chunk)
                }
                try writer.write(contentsOf: Data("\r\n--\(boundary)--\r\n".utf8))
                try writer.close()
                return multipartURL
            } catch {
                try? writer.close()
                try? FileManager.default.removeItem(at: multipartURL)
                throw error
            }
        }
    }
}

private extension Data {
    mutating func appendUTF8(_ string: String) {
        append(contentsOf: string.utf8)
    }
}
