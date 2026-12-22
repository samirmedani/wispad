import Foundation
import os
import WispadCore

/// Fait venir de macOS les mots des langues dictées, par de seconds Wispad sans fenêtre (`LanguageData` dit pourquoi) :
/// l'un demande et reste ouvert le temps du téléchargement, les autres regardent s'il est fini et quittent aussitôt.
enum LanguageDataLoader {
    private static let look = "--language-data", ask = "--ask-language-data"
    private static let log = Logger.wispad("langues")
    /// Le téléchargement prend une vingtaine de secondes ; au-delà, la connexion manque sans doute.
    private static let patience: TimeInterval = 120

    /// Dans un second Wispad : fait son travail et rend vrai, l'app ne s'ouvre pas.
    static func handle(_ arguments: [String]) -> Bool {
        if let languages = languages(after: look, in: arguments) {
            print(LanguageData.present(among: languages).map(\.rawValue).sorted().joined(separator: " "))
            return true
        }
        if let languages = languages(after: ask, in: arguments) {
            LanguageData.request(languages)
            Thread.sleep(forTimeInterval: patience)
            return true
        }
        return false
    }

    static func languages(after argument: String, in arguments: [String]) -> Set<DictationLanguage>? {
        guard let index = arguments.firstIndex(of: argument) else { return nil }
        return Set(arguments[(index + 1)...].compactMap(DictationLanguage.init(rawValue:)))
    }

    static func start(for language: DictationLanguage) {
        LanguageData.load(for: language) { languages in
            Task.detached(priority: .utility) { await fetch(languages) }
        }
    }

    /// Sans connexion, un nouvel essai toutes les dix minutes.
    private static func fetch(_ languages: Set<DictationLanguage>) async {
        var missing = languages
        while true {
            missing.subtract(await arrivals(among: missing))
            if missing.isEmpty { return }
            log.notice("mots demandés à macOS : \(names(missing), privacy: .public)")
            let asker = process([ask] + codes(missing))
            guard let asker, (try? asker.run()) != nil else { return }
            while asker.isRunning, !missing.isEmpty {
                try? await Task.sleep(for: .seconds(3))
                missing.subtract(await arrivals(among: missing))
            }
            if missing.isEmpty { return asker.terminate() }
            try? await Task.sleep(for: .seconds(600))
        }
    }

    /// Les langues là, ouvertes aussitôt au reste de l'app.
    private static func arrivals(among languages: Set<DictationLanguage>) async -> Set<DictationLanguage> {
        guard let process = process([look] + codes(languages)) else { return [] }
        let output = Pipe()
        process.standardOutput = output
        let text = await withCheckedContinuation { done in
            process.terminationHandler = { _ in
                done.resume(returning: String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self))
            }
            do { try process.run() } catch {
                process.terminationHandler = nil
                done.resume(returning: "")
            }
        }
        let found = Set(text.split(whereSeparator: \.isWhitespace).compactMap { DictationLanguage(rawValue: String($0)) })
        guard !found.isEmpty else { return [] }
        LanguageData.arrived(found)
        log.notice("mots de macOS présents : \(names(found), privacy: .public)")
        return found
    }

    private static func process(_ arguments: [String]) -> Process? {
        guard let executable = Bundle.main.executableURL else { return nil }
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        return process
    }

    private static func codes(_ languages: Set<DictationLanguage>) -> [String] { languages.map(\.rawValue).sorted() }
    private static func names(_ languages: Set<DictationLanguage>) -> String { codes(languages).joined(separator: " ") }
}
