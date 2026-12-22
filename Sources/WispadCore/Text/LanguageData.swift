import Foundation
import NaturalLanguage
import os

/// Les mots que macOS connaît, langue par langue. Un Mac réglé en anglais n'a pas ceux du français : macOS les télécharge
/// quand on les demande, en une vingtaine de secondes.
///
/// Un programme qui pose la moindre question sur une langue absente garde « inconnu » jusqu'à sa fin, même une fois la
/// langue arrivée (mesuré sur macOS 26.7). L'app ne pose donc aucune question elle-même : un court programme séparé
/// (`request`) regarde et demande, puis `arrived` ouvre la langue. Sans `load`, dans les tests, la lecture est directe.
public enum LanguageData {
    /// Les langues dont Apple donne les formes de base.
    public static let supported: Set<DictationLanguage> = [.french, .english, .german, .spanish, .italian, .portuguese]

    private struct State {
        var ready: Set<DictationLanguage> = []
        var asked: Set<DictationLanguage> = []
        var loader: (@Sendable (Set<DictationLanguage>) -> Void)?
    }
    private static let state = OSAllocatedUnfairLock(initialState: State())

    /// Au lancement, avant toute dictée. `loader` fait venir des langues, puis appelle `arrived` ; une langue choisie plus
    /// tard lui est demandée à son premier usage. Le dictionnaire compare toujours au français et à l'anglais.
    public static func load(for language: DictationLanguage, with loader: @escaping @Sendable (Set<DictationLanguage>) -> Void) {
        let first = supported.intersection([.french, .english, language])
        state.withLock {
            $0.loader = loader
            $0.asked = first
        }
        loader(first)
    }

    public static func arrived(_ languages: Set<DictationLanguage>) {
        state.withLock { $0.ready.formUnion(languages) }
    }

    static func isReady(_ language: DictationLanguage) -> Bool {
        guard supported.contains(language) else { return false }
        let (ready, loader, isNew) = state.withLock { state in
            let ready = state.ready.contains(language)
            return (ready, state.loader, !ready && state.loader != nil && state.asked.insert(language).inserted)
        }
        if ready { return true }
        guard let loader else {
            guard isThere(language) else { return false }
            arrived([language])
            return true
        }
        if isNew { loader([language]) }
        return false
    }

    /// Dans le programme séparé seulement : demande à macOS les langues absentes, et rend celles qui sont là.
    public static func request(_ languages: Set<DictationLanguage>) -> Set<DictationLanguage> {
        let missing = languages.intersection(supported).filter { !isThere($0) }
        if !missing.isEmpty {
            for language in missing { NLTagger.requestAssets(for: NLLanguage(language.rawValue), tagScheme: .lemma) { _, _ in } }
            // La demande part pendant ce temps : quitter aussitôt l'annulerait.
            Thread.sleep(forTimeInterval: 4)
        }
        return languages.intersection(supported).subtracting(missing)
    }

    private static func isThere(_ language: DictationLanguage) -> Bool {
        NLTagger.availableTagSchemes(for: .word, language: NLLanguage(language.rawValue)).contains(.lemma)
    }
}
