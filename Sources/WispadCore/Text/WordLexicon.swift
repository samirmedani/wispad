import Foundation
import NaturalLanguage
import os

/// Ce que les langues du système savent d'un mot, sans liste à embarquer : `NLTagger` ne donne de forme de base qu'aux mots
/// qu'il connaît. Le reste est un nom propre rare, un terme technique ou un mot mal entendu.
struct WordLexicon {
    enum Kind { case common, name, unknown }

    private let tagger = NLTagger(tagSchemes: [.lemma])

    /// Mot connu de la langue ; « courant » dans le doute, quand le système n'a pas cette langue.
    func kind(of word: String, english: Bool) -> Kind {
        guard Self.knows(english ? .english : .french) else { return .common }
        guard let lemma = Self.lemma(of: word.lowercased(), english: english, with: tagger) else { return .unknown }
        return lemma.first?.isUppercase == true ? .name : .common
    }

    /// Dans une autre langue ; « courant » dans le doute, quand le système n'a pas ses formes de base (néerlandais, polonais, grec…).
    func kind(of word: String, language: DictationLanguage) -> Kind {
        if language.hasGrammar { return kind(of: word, english: language == .english) }
        guard Self.knows(language) else { return .common }
        // L'allemand écrit ses noms communs avec une majuscule : elle ne dit pas un nom propre.
        let isKnown = Self.lemma(of: word, language, with: tagger) != nil || Self.lemma(of: word.lowercased(), language, with: tagger) != nil
        return isKnown ? .common : .unknown
    }

    private static let probes: [DictationLanguage: String] = [.french: "maisons", .english: "houses", .german: "Häuser", .spanish: "casas", .italian: "case", .portuguese: "casas"]

    /// Le dernier élément porte un verbe, au pluriel : « les pentes, les virages et le vent ralentissent » est une phrase.
    static func hasVerb(_ item: String, english: Bool) -> Bool {
        let tagger = NLTagger(tagSchemes: [.lexicalClass, .lemma]), range = item.startIndex..<item.endIndex
        tagger.string = item
        tagger.setLanguage(english ? .english : .french, range: range)
        var previous: NLTag?, found = false
        tagger.enumerateTags(in: range, unit: .word, scheme: .lexicalClass, options: [.omitWhitespace, .omitPunctuation]) { tag, word in
            if english {
                found = tag == .verb && previous == .noun
            } else if item[word].hasSuffix("nt"), let base = tagger.tag(at: word.lowerBound, unit: .word, scheme: .lemma).0?.rawValue {
                found = ["er", "ir", "re"].contains { base.hasSuffix($0) }
            }
            previous = tag
            return !found
        }
        return found
    }

    /// Vrai : la langue est là, pour de bon. Faux : elle manquait, et macOS a été prié de la télécharger.
    private static let known = OSAllocatedUnfairLock(initialState: [DictationLanguage: Bool]())

    /// Le système connaît-il les mots de cette langue ? Absente, elle est demandée une fois à macOS et sert dès son arrivée.
    static func knows(_ language: DictationLanguage) -> Bool {
        guard let probe = probes[language] else { return false }
        let state = known.withLock { $0[language] }
        if state == true { return true }
        let found = lemma(of: probe, language, with: NLTagger(tagSchemes: [.lemma])) != nil
        if found || state == nil { known.withLock { $0[language] = found } }
        if !found, state == nil { NLTagger.requestAssets(for: NLLanguage(language.rawValue), tagScheme: .lemma) { _, _ in } }
        return found
    }

    private static func lemma(of word: String, english: Bool, with tagger: NLTagger) -> String? {
        lemma(of: word, english ? .english : .french, with: tagger)
    }

    private static func lemma(of word: String, _ language: DictationLanguage, with tagger: NLTagger) -> String? {
        guard !word.isEmpty else { return nil }
        tagger.string = word
        tagger.setLanguage(NLLanguage(language.rawValue), range: word.startIndex..<word.endIndex)
        return tagger.tag(at: word.startIndex, unit: .word, scheme: .lemma).0?.rawValue
    }
}

/// Les mots que macOS connaît, langue par langue. Un Mac réglé en anglais n'a pas ceux du français : ils se demandent.
public enum LanguageData {
    /// Au lancement, pour qu'elles soient là à la première dictée. Le dictionnaire compare toujours au français et à l'anglais.
    public static func prepare(for language: DictationLanguage) {
        for needed in Set([.french, .english, language]) { _ = WordLexicon.knows(needed) }
    }
}
