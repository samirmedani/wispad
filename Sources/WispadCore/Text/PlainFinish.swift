import Foundation

/// Finitions d'une langue dont Wispad ne connaît pas la grammaire (`DictationLanguage.hasGrammar`) : ce qui vaut partout, rien de
/// plus. Bords et espaces, hésitations sans ambiguïté, mots du dictionnaire, majuscule du début. Ni nombre, ni date, ni liste :
/// dans le doute, le texte dit reste.
enum PlainFinish {
    static func apply(_ text: String, from source: LocalFinish.Source, request: CorrectionRequest, language: DictationLanguage) -> String {
        let words = LanguageWords.of(language)
        var result = spaced(text)
        // Une dictée faite d'une seule hésitation la garde : la personne l'a peut-être voulue.
        let quiet = PlainHesitations.remove(result, language: language, words: words)
        if quiet.contains(where: { $0.isLetter || $0.isNumber }) { result = spaced(quiet) }
        // Le modèle a lu le dictionnaire, et sait où un mot n'en est pas un.
        if source == .transcript { result = PlainTerms.apply(result, dictionary: request.dictionary, language: language) }
        return fit(result, request: request, language: language)
    }

    // MARK: Espaces

    /// Sans blanc au bord ni espace double, et sans espace entre deux signes chinois ou japonais : le moteur en laisse une entre
    /// deux phrases. Celle qui sépare un mot latin (« この PR を ») reste.
    static func spaced(_ text: String) -> String {
        var result = ""
        var gap = ""
        for character in text {
            if character.isWhitespace, !character.isNewline, character != "\u{3000}" {
                gap.append(character)
                continue
            }
            if !gap.isEmpty {
                let isGlued = result.last.map { joins($0, character) } ?? true
                if !isGlued, !character.isNewline, result.last?.isNewline != true { result.append(gap.count == 1 ? gap : " ") }
                gap = ""
            }
            result.append(character)
        }
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Ces deux signes se suivent sans espace.
    static func joins(_ left: Character, _ right: Character) -> Bool {
        left.isWidePunctuation || right.isWidePunctuation || left.isUnspacedScript && right.isUnspacedScript
    }

    // MARK: Majuscule du début

    private static func fit(_ text: String, request: CorrectionRequest, language: DictationLanguage) -> String {
        switch SmartJoin.position(before: request.textBeforeCursor, language: language) {
        case .continuation: return SmartJoin.fit(text, before: request.textBeforeCursor, language: language)
        case .quoteStart: return text
        case .sentenceStart, .unknown:
            let first = text.prefix { !$0.isWhitespace }
            // Une adresse, un fichier, « npm » du dictionnaire : écrits en minuscules partout.
            let isTerm = first.dropLast().contains { "@/\\_.:".contains($0) }
                || request.dictionary.contains { $0.first?.isLowercase == true && $0 == first.trimmingCharacters(in: .punctuationCharacters) }
            return isTerm ? text : capitalized(text, language: language)
        }
    }

    static func capitalized(_ text: String, language: DictationLanguage) -> String {
        // « ¿cómo », « „und » : la première lettre est derrière un signe ouvrant ; « 's avonds » et « 3 pommes » restent.
        guard let start = text.firstIndex(where: { !"¿¡«“„‘\"(".contains($0) }) else { return text }
        if language == .dutch, text[start...].hasPrefix("ij") { return text[..<start] + "IJ" + text[start...].dropFirst(2) }
        return text[..<start] + String(text[start...]).capitalizedStart
    }
}

/// « Ich möchte, äh, drei Brötchen » → « Ich möchte, drei Brötchen » : le bruit part avec une virgule, jamais avec un mot.
enum PlainHesitations {
    static func remove(_ text: String, language: DictationLanguage, words: LanguageWords = .init()) -> String {
        guard let pattern = patterns[language] else { return text }
        let source = text as NSString
        let result = NSMutableString(string: text)
        for match in pattern.matches(in: text, range: NSRange(location: 0, length: source.length)).reversed() {
            let sound = match.range(withName: "sound")
            guard sound.location != NSNotFound else { continue }
            let before = source.substring(to: match.range.location), after = source.substring(from: NSMaxRange(match.range))
            let left = source.substring(with: NSRange(location: match.range.location, length: sound.location - match.range.location))
            let right = source.substring(with: NSRange(location: NSMaxRange(sound), length: NSMaxRange(match.range) - NSMaxRange(sound)))
            let previous = before.last { !$0.isWhitespace }, isOpening = previous.map { ".?!…:。？！؟;".contains($0) } ?? true
            let comma = (left + right).first { ",、，،".contains($0) }.map(String.init) ?? ""
            let gap = language.isUnspaced ? "" : " "
            let joint: String
            if isOpening {
                joint = before.isEmpty ? "" : gap
            } else if after.first.map({ $0.isPunctuation || $0.isNewline }) ?? true {
                joint = ""
            } else if comma.isEmpty || isInsideGroup(before, after, words) {
                joint = gap
            } else {
                joint = comma + gap
            }
            result.replaceCharacters(in: match.range, with: joint)
            // La phrase s'ouvre maintenant sur le mot suivant.
            if isOpening, previous != ":" {
                let start = match.range.location + joint.utf16.count
                let rest = NSRange(location: start, length: result.length - start)
                result.replaceCharacters(in: rest, with: PlainFinish.capitalized(result.substring(with: rest), language: language))
            }
        }
        return result as String
    }

    /// « in, äh, Berlin » : la virgule venait de l'hésitation. « Äpfel, äh, Birnen » garde la sienne.
    private static func isInsideGroup(_ before: String, _ after: String, _ words: LanguageWords) -> Bool {
        let last = before.split { !$0.isLetter }.last?.lowercased(), next = after.prefix { $0.isLetter }.lowercased()
        return last.map(words.light.contains) == true || words.light.contains(next)
    }

    /// Une expression par langue, compilée une fois. Le bruit est un mot entier, sauf en chinois et en japonais, sans espaces.
    private static let patterns: [DictationLanguage: NSRegularExpression] = {
        var patterns: [DictationLanguage: NSRegularExpression] = [:]
        for language in DictationLanguage.allCases {
            let sounds = LanguageWords.of(language).hesitations
            guard !sounds.isEmpty else { continue }
            let edge = language.isUnspaced ? ("", "") : (#"(?<![\p{L}\p{N}'’\-])"#, #"(?![\p{L}\p{N}'’\-])"#)
            let sound = edge.0 + "(?:" + sounds + ")" + edge.1
            let pause = #"(?:[,、，،…]|\.{3})?[ \t\u00A0]*"#
            patterns[language] = try! NSRegularExpression(
                pattern: #"[ \t\u00A0]*[,、，،]?[ \t\u00A0]*(?<sound>"# + sound + "(?:" + pause + sound + ")*)" + pause, options: .caseInsensitive)
        }
        return patterns
    }()
}

/// Mots du dictionnaire personnel dans une langue sans grammaire connue : mêmes lettres seulement (« git hub » → « GitHub »),
/// jamais un mot qui se prononce pareil. Un mot courant de la langue ne change pas.
enum PlainTerms {
    static func apply(_ text: String, dictionary: [String], language: DictationLanguage) -> String {
        var terms: [String: String] = [:]
        for raw in dictionary {
            let term = raw.trimmingCharacters(in: .whitespacesAndNewlines), key = key(term)
            guard key.count >= 2, term.count <= 50, term.contains(where: \.isLetter), terms[key] == nil else { continue }
            terms[key] = term
        }
        guard !terms.isEmpty else { return text }
        let source = text as NSString
        let words = pattern.matches(in: text, range: NSRange(location: 0, length: source.length)).map(\.range)
        let lexicon = WordLexicon()
        let result = NSMutableString(string: text)
        var index = words.count
        while index > 0 {
            index -= 1
            // Le plus long d'abord : « git hub actions » avant « git hub ».
            for start in max(0, index - 3)...index {
                let range = NSUnionRange(words[start], words[index]), written = source.substring(with: range)
                guard let term = terms[key(written)], (start..<index).allSatisfy({ isJoined(words[$0], words[$0 + 1], in: source) }) else { continue }
                defer { index = start }
                let isOpening = source.substring(to: range.location).last { !$0.isWhitespace }.map { ".?!…:\n。？！؟".contains($0) } ?? true
                if term == written || isOpening && term.capitalizedStart == written || !isFree(range, in: source) { break }
                // Un seul mot, en minuscules ou tout en capitales : peut-être un mot de tous les jours (« MIT », « mit »).
                let rest = term.dropFirst(), isMarked = rest.contains(where: \.isNumber) || rest.contains(where: \.isUppercase) && term.contains(where: \.isLowercase)
                let isPlain = start == index && !isMarked
                if isPlain, lexicon.kind(of: written, language: language) == .common { break }
                result.replaceCharacters(in: range, with: term)
                break
            }
        }
        return result as String
    }

    /// Accents compris : ils changent le mot en vietnamien, en grec ou en polonais.
    private static func key(_ text: String) -> String {
        text.precomposedStringWithCanonicalMapping.lowercased().filter { $0.isLetter || $0.isNumber }
    }

    private static func isJoined(_ left: NSRange, _ right: NSRange, in source: NSString) -> Bool {
        let gap = right.location - NSMaxRange(left)
        return gap == 0 || gap == 1 && " -.".contains(source.substring(with: NSRange(location: NSMaxRange(left), length: 1)))
    }

    /// Hors d'une adresse, d'un chemin ou d'un nom de fichier.
    private static func isFree(_ range: NSRange, in source: NSString) -> Bool {
        let before = range.location > 0 ? source.substring(with: NSRange(location: range.location - 1, length: 1)) : " "
        let after = source.substring(from: NSMaxRange(range)).prefix(2)
        return !"@/\\_#.`".contains(before) && !(after.first.map { "@/\\_`".contains($0) } ?? false)
            && !(after.count == 2 && after.first == "." && after.last?.isLetter == true)
    }

    /// Un mot latin se lit à part de l'écriture qui l'entoure (« githubに », « github에 »).
    private static let pattern = try! NSRegularExpression(pattern: #"[\p{Latin}\p{M}\p{N}]+|[[\p{L}\p{M}]--[\p{Latin}]]+"#)
}
