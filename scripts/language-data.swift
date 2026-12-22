// Demande à macOS les mots français et anglais dont les tests du texte ont besoin, et attend leur arrivée.
// Usage : swift scripts/language-data.swift
import Foundation
import NaturalLanguage

func isKnown(_ word: String, _ language: NLLanguage) -> Bool {
    let tagger = NLTagger(tagSchemes: [.lemma])
    tagger.string = word
    tagger.setLanguage(language, range: word.startIndex..<word.endIndex)
    return tagger.tag(at: word.startIndex, unit: .word, scheme: .lemma).0 != nil
}

for (word, language) in [("maisons", NLLanguage.french), ("houses", .english)] where !isKnown(word, language) {
    print("Demande à macOS les mots de « \(language.rawValue) »…")
    NLTagger.requestAssets(for: language, tagScheme: .lemma) { _, _ in }
    let end = Date().addingTimeInterval(300)
    while !isKnown(word, language) {
        guard Date() < end else {
            print("Toujours absents après 5 minutes.")
            exit(1)
        }
        Thread.sleep(forTimeInterval: 2)
    }
}
print("Mots français et anglais présents.")
