import Foundation
import WispadCore

/// Fait venir de macOS les mots des langues dictées, par un second Wispad sans fenêtre qui s'arrête aussitôt
/// (`LanguageData` dit pourquoi).
enum LanguageDataLoader {
    private static let argument = "--language-data"

    /// Dans le second Wispad : ses langues sont sur la sortie, puis il quitte. Nil dans l'app.
    static func answer(_ arguments: [String]) -> String? {
        guard let index = arguments.firstIndex(of: argument) else { return nil }
        let asked = Set(arguments[(index + 1)...].compactMap(DictationLanguage.init(rawValue:)))
        return LanguageData.request(asked).map(\.rawValue).sorted().joined(separator: " ")
    }

    static func start(for language: DictationLanguage) {
        LanguageData.load(for: language) { languages in
            Task.detached(priority: .utility) { await fetch(languages) }
        }
    }

    /// De près pendant une minute et demie, le temps du téléchargement ; ensuite de loin, jusqu'au retour de la connexion.
    private static func fetch(_ languages: Set<DictationLanguage>) async {
        var missing = languages
        for attempt in 0..<150 {
            let found = await ask(missing)
            LanguageData.arrived(found)
            missing.subtract(found)
            if missing.isEmpty { return }
            try? await Task.sleep(for: .seconds(attempt < 15 ? 2 : 600))
        }
    }

    private static func ask(_ languages: Set<DictationLanguage>) async -> Set<DictationLanguage> {
        guard let executable = Bundle.main.executableURL else { return [] }
        return await withCheckedContinuation { done in
            let process = Process(), output = Pipe()
            process.executableURL = executable
            process.arguments = [argument] + languages.map(\.rawValue).sorted()
            process.standardOutput = output
            process.standardError = FileHandle.nullDevice
            process.terminationHandler = { _ in
                let text = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                done.resume(returning: Set(text.split(whereSeparator: \.isWhitespace).compactMap { DictationLanguage(rawValue: String($0)) }))
            }
            do { try process.run() } catch {
                process.terminationHandler = nil
                done.resume(returning: [])
            }
        }
    }
}
