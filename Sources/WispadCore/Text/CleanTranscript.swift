import Foundation

/// Dictée courte déjà propre : la correction n'y changerait rien. Règle étroite, seulement **observée** au-delà de cinq mots, car elle ne
/// voit pas un mot mal entendu mais plausible. La trace note si elle aurait collé le texte sans modèle, et si c'était le même. À
/// appliquer plus loin seulement à 99 % de textes identiques, sur au moins 300 dictées acceptées.
public enum CleanTranscript {
    /// Première raison d'appeler le modèle.
    public enum Doubt: String, CaseIterable, Sendable {
        case command, tone, cursor, hearings, length, capital, ending, sentences, number, letter, hesitation, repair, repetition
        case negation, impersonal, oral, quote, list, homophone, spelling
    }

    public static let maximumWords = 25
    /// Appliquée jusqu'ici : « Oui, vas-y. » n'attend pas une seconde qu'un modèle rende le même texte.
    public static let shortWords = 5

    /// Dictée très courte et déjà propre : ce Mac la finit seul. Le ton ne compte pas, ses finitions le suivent, sauf Soigné qui
    /// réécrit. Une autre écoute en désaccord, un mot inconnu, un nombre ou une tournure à reprendre appellent le modèle.
    public static func needsNoModel(_ text: String, request: CorrectionRequest, knownWord: (String) -> Bool) -> Bool {
        guard request.tone != .polished, text.utf8.count <= 80, StableSegments.words(text).count <= shortWords else { return false }
        var request = request
        request.tone = .natural
        return doubt(text, request: request, heardTwice: true, knownWord: knownWord) == nil
    }

    /// `heardTwice` : une autre écoute a exactement les mêmes mots. `knownWord` : mot de l'orthographe, du dictionnaire ou du
    /// vocabulaire technique ; consulté en dernier.
    public static func doubt(_ text: String, request: CorrectionRequest, heardTwice: Bool, knownWord: (String) -> Bool) -> Doubt? {
        if request.commandSelection != nil { return .command }
        if request.tone != .natural { return .tone }
        if let last = request.textBeforeCursor?.trimmingCharacters(in: .whitespaces).last, !last.isNewline, !".!?…".contains(last) {
            return .cursor
        }
        if !heardTwice || !request.localDivergences.isEmpty || request.alternativeTranscript != nil { return .hearings }
        let words = StableSegments.words(text).map(\.key), line = " " + words.joined(separator: " ") + " "
        func says(_ phrases: [String]) -> Bool { phrases.contains { line.contains(" " + $0 + " ") } }
        guard (1...maximumWords).contains(words.count) else { return .length }
        guard text.first?.isUppercase == true else { return .capital }
        guard let last = text.last, ".?!".contains(last), !text.contains("…"), !text.contains(".."), !text.contains(";") else { return .ending }
        if !StableSegments.sentenceEnds(in: text).isEmpty { return .sentences }
        if text.contains(where: \.isNumber) || says(numbers) { return .number }
        if words.contains(where: { $0.count == 1 && !["à", "a", "y", "ô", "i"].contains($0) }) { return .letter }
        if says(hesitations) { return .hesitation }
        if says(repairs) { return .repair }
        if repeats(words) { return .repetition }
        if lacksNegation(words) { return .negation }
        if lacksSubject(words) { return .impersonal }
        if words.contains(where: { word in contractions.contains { word.hasPrefix($0) } }) { return .oral }
        if text.contains(where: { "«»“”\"".contains($0) }) || says(reported) { return .quote }
        if text.contains(":") || text.filter({ $0 == "," }).count >= 2 || StableSegments.structures(text) { return .list }
        if says(homophones) { return .homophone }
        let parts = words.flatMap { $0.split(whereSeparator: { "'-".contains($0) }).map(String.init) }
        return parts.contains { $0.count > 1 && !knownWord($0) } ? .spelling : nil
    }

    private static let numbers = [
        "zéro", "deux", "trois", "quatre", "cinq", "six", "sept", "huit", "neuf", "dix", "onze", "douze", "treize", "quatorze", "quinze",
        "seize", "vingt", "trente", "quarante", "cinquante", "soixante", "cent", "cents", "mille", "million", "millions", "demi", "demie",
        "two", "three", "four", "five", "seven", "eight", "nine", "ten", "eleven", "twelve", "twenty", "thirty", "forty", "fifty",
        "hundred", "thousand", "half",
    ]

    private static let hesitations = [
        "euh", "heu", "hum", "hein", "bah", "ben", "genre", "du coup", "en fait", "tu vois", "tu sais", "voilà", "quoi", "bon", "bref",
        "um", "uh", "like", "you know", "so yeah", "kind of", "sort of", "okay so",
    ]

    private static let repairs = [
        "non", "nan", "pardon", "plutôt", "enfin", "attends", "oups", "désolé", "correction", "finalement", "je veux dire", "je voulais dire",
        "no", "wait", "sorry", "actually", "rather", "oops", "scratch", "i mean",
    ]

    private static let contractions = [
        "s'te", "s'vous", "y'a", "y'avait", "t'façon", "chuis", "chais", "j'suis", "j'sais", "j'vais", "d'la", "p'tit", "ptit", "ouais",
    ]

    private static let reported = [
        "dit", "dis", "disait", "répond", "répondu", "écrit", "écris", "écrire", "s'écrit", "affiche", "s'appelle", "appelé", "mot", "phrase",
        "titre", "lettre", "épelle", "épelé", "mets", "said", "says", "spelled", "word", "tag",
    ]

    /// Paires que l'oreille confond, et que la transcription se trompe à écrire.
    private static let homophones = [
        "son", "sont", "ses", "ces", "s'est", "c'est levé", "c'est levée", "a été", "à été", "vers", "vert", "verre", "ver", "mer", "mère",
        "maire", "sot", "seau", "saut", "compte", "conte", "encre", "ancre", "leur", "leurs", "ou", "où", "quel", "quelle", "qu'elle", "sans",
        "sens", "peu", "peut", "mais", "mes", "pear", "pair", "their", "there", "they're", "your", "you're", "its", "it's", "to", "too",
    ]

    private static func repeats(_ words: [String]) -> Bool {
        (1...3).contains { size in
            words.count >= size * 2 && (0...(words.count - size * 2)).contains {
                words[$0..<$0 + size].elementsEqual(words[($0 + size)..<($0 + size * 2)])
            }
        }
    }

    /// « pas », « jamais », « rien » sans « ne » autour : la correction l'ajouterait.
    private static func lacksNegation(_ words: [String]) -> Bool {
        words.indices.contains { index in
            ["pas", "jamais", "rien", "personne", "aucun", "aucune", "plus"].contains(words[index])
                && !words[max(0, index - 6)..<min(words.count, index + 5)].contains { $0 == "ne" || $0.hasPrefix("n'") }
        }
    }

    /// « Faut partir. », « Y a du monde. » : le sujet manque.
    private static func lacksSubject(_ words: [String]) -> Bool {
        words.indices.contains { index in
            let previous = index > 0 ? words[index - 1] : ""
            if ["faut", "fallait", "faudrait", "faudra", "suffit", "vaut"].contains(words[index]) {
                return previous != "ne" && previous != "il" && !previous.hasSuffix("'il")
            }
            return words[index] == "y" && index + 1 < words.count && words[index + 1].hasPrefix("a") && previous != "il" && !previous.hasSuffix("'il")
        }
    }
}
