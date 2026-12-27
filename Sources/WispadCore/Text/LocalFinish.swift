import Foundation

/// Dernières retouches d'une dictée, sur le Mac et sans modèle. Une transcription que personne ne corrige les reçoit toutes ;
/// une correction déjà faite, seulement les formats et la grammaire que le code garantit mieux qu'un modèle.
/// Fonction pure, et repasser sur son propre résultat ne change plus rien.
public enum LocalFinish {
    public enum Source: Sendable {
        /// Texte de la reconnaissance vocale, sans correction (moteur du Mac, service coupé ou muet).
        case transcript
        /// Texte rendu par le modèle de correction, passé par le garde-fou.
        case correction
    }

    public static func apply(_ text: String, from source: Source, request: CorrectionRequest) -> String {
        guard text.contains(where: { $0.isLetter || $0.isNumber }) else { return text }
        let language = CorrectionPrompt.language(for: request)
        guard language.hasGrammar else { return PlainFinish.apply(text, from: source, request: request, language: language) }
        let english = language == .english
        guard source == .transcript else { return finish(text, from: source, request: request, english: english) }
        var text = text
        let glossary = PersonalTerms.Glossary(request.dictionary)
        // Une retouche en rapproche parfois une autre (« deux, euh, deux points ») : on repasse tant que le texte change.
        for _ in 0..<passes {
            let written = trimmed(write(trimmed(text), request: request, glossary: glossary, english: english))
            let finished = fit(finish(written, from: source, request: request, english: english), request: request)
            guard finished != text else { break }
            text = finished
        }
        return text
    }

    private static let passes = 4

    /// Relecture coupée dans Réglages : la personne veut ses mots. Les « euh » partent, la ponctuation et le code dictés, les nombres et
    /// les dates prennent leur forme écrite, un mot du dictionnaire dit lettre pour lettre prend la sienne. Aucun autre mot n'est
    /// ajouté, remplacé ni retiré : ni « ne », ni « il », ni reprise, ni répétition, ni mot qui sonne pareil.
    public static func keepingWords(_ text: String, request: CorrectionRequest) -> String {
        guard text.contains(where: { $0.isLetter || $0.isNumber }) else { return text }
        let language = CorrectionPrompt.language(for: request)
        guard language.hasGrammar else { return PlainFinish.apply(text, from: .transcript, request: request, language: language) }
        let english = language == .english
        var text = text
        for _ in 0..<passes {
            var written = Hesitations.removeSounds(trimmed(text), english: english)
            written = DictatedCode.apply(written, english: english)
            written = DictatedAddress.apply(written, english: english)
            written = PlainTerms.apply(written, dictionary: request.dictionary, language: language)
            written = DictatedPunctuation.apply(written, english: english, lines: request.structureDictation)
            written = DictatedNumbers.apply(written, numbers: request.numberFormat, dates: request.dateFormat, english: english)
            written = DateTimeWriter.apply(trimmed(written), format: request.dateFormat, english: english)
            written = NumberWriter.apply(written, format: request.numberFormat, english: english)
            if request.structureDictation { written = DictationStructure.format(written) }
            written = DictationStructure.collapseLoneItem(written, transcript: request.transcript)
            written = fit(written, request: request)
            guard written != text else { break }
            text = written
        }
        return text
    }

    /// De la parole au texte : ce qu'un modèle aurait compris, limité à ce qui est sûr.
    private static func write(_ text: String, request: CorrectionRequest, glossary: PersonalTerms.Glossary, english: Bool) -> String {
        var text = Hesitations.remove(text, english: english)
        // Avant les mots répétés : « tiret tiret force » en est un pour eux.
        text = DictatedCode.apply(text, english: english)
        // Avant l'élision : « il faut que, il faut que… » n'est pas « qu'il faut ».
        text = WrittenGrammar.removeRestarts(text, english: english)
        if !english { text = WrittenGrammar.removeRepeatedWords(Hesitations.elide(text)) }
        text = DictatedAddress.apply(text, english: english)
        text = DictatedSymbols.apply(text, english: english)
        text = DictatedCode.packages(PersonalTerms.apply(text, glossary: glossary, english: english))
        if !english { text = FamiliarWords.apply(text, dictionary: request.dictionary) }
        text = DictatedPunctuation.apply(text, english: english, lines: request.structureDictation)
        text = SpokenRepair.apply(text, dictionary: request.dictionary, english: english)
        return DictatedNumbers.apply(text, numbers: request.numberFormat, dates: request.dateFormat, english: english)
    }

    /// Formats choisis dans les réglages, puis grammaire écrite du ton : les deux chemins finissent ici.
    private static func finish(_ text: String, from source: Source, request: CorrectionRequest, english: Bool) -> String {
        var text = text
        // Un modèle laisse parfois des nombres en lettres.
        if source == .correction { text = DictatedNumbers.apply(text, numbers: request.numberFormat, dates: request.dateFormat, english: english) }
        if !english { text = ContinuationAgreement.reapply(in: text, after: request.textBeforeCursor) }
        text = DateTimeWriter.apply(text, format: request.dateFormat, english: english)
        text = NumberWriter.apply(text, format: request.numberFormat, english: english)
        if request.structureDictation {
            text = DictationStructure.format(text)
            // Un modèle a déjà choisi ses listes.
            if source == .transcript { text = ObviousLists.format(text, english: english) }
        }
        text = DictationStructure.collapseLoneItem(text, transcript: request.transcript)
        text = WrittenGrammar.removeRetakenPhrases(text)
        if source == .correction, !english {
            if request.tone == .casual { text = SpokenTurns.restoreCasual(text, transcript: request.transcript) }
            if request.numberFormat.smallNumbersInWords { text = SpokenTurns.restoreApproximations(text, transcript: request.transcript) }
        }
        text = TextCleaner.completeWrittenGrammar(text, language: english ? .english : .french, tone: request.tone)
        if !english, request.tone != .casual { text = WrittenNegation.complete(text) }
        switch request.tone {
        case .polished: return WrittenNegation.expandFamiliar(text, english: english)
        case .casual: return isShortMessage(text) ? open(text) : text
        case .natural: return text
        }
    }

    // MARK: Bords du texte

    /// Sans blanc au bord ; un retour à la ligne dicté en dernier reste.
    private static func trimmed(_ text: String) -> String {
        text.replacingOccurrences(of: #"^\s+|[ \t\u00A0\u202F]+(?=\s*$)"#, with: "", options: .regularExpression)
    }

    /// Majuscule selon l'endroit où la dictée arrive.
    private static func fit(_ text: String, request: CorrectionRequest) -> String {
        switch SmartJoin.position(before: request.textBeforeCursor) {
        case .continuation: return SmartJoin.fit(text, before: request.textBeforeCursor)
        case .sentenceStart, .unknown: return opensWithTerm(text, dictionary: request.dictionary) ? text : text.capitalizedStart
        case .quoteStart: return text
        }
    }

    /// Un message court du ton Détendu finit sans point ; « D'accord . » ne laisse pas d'espace derrière lui.
    private static func open(_ text: String) -> String {
        let open = SmartJoin.droppingFinalPeriod(text)
        return open == text ? text : open.trimmingCharacters(in: .whitespaces)
    }

    /// Le premier mot s'écrit en minuscules partout : « npm », « kubectl » du dictionnaire, une adresse, un fichier.
    private static func opensWithTerm(_ text: String, dictionary: [String]) -> Bool {
        let first = String(text.prefix { !$0.isWhitespace })
        if first.dropLast().contains(where: { "@/\\_.:".contains($0) }) { return true }
        let word = first.trimmingCharacters(in: .punctuationCharacters)
        return (TechVocabulary.products + dictionary).contains { $0.first?.isLowercase == true && $0 == word && WordLexicon().kind(of: $0, english: false) != .common }
    }

    private static let shortMessage = 15
    private static func isShortMessage(_ text: String) -> Bool {
        !text.contains(where: \.isNewline) && !text.dropLast().contains { ".?!…".contains($0) } && WordCount.count(text) <= shortMessage
    }
}
