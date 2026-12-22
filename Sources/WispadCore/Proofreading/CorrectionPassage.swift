import Foundation

/// Une longue dictée se corrige par passages : une phrase terminée part pendant que la suite se dit (`StableSegments`). Chaque
/// passage connaît ce qui le précède ; le garde-fou et les finitions relisent ensuite le texte entier (`TextCleaner.join`).
enum CorrectionPassage {
    /// Ouverture de paragraphe proposée dans une réponse acceptée : une espace pour le garde-fou, une ligne vide ou rien à la fin
    /// (`layOut`).
    static let paragraph: Character = "\u{2029}"

    /// Message d'un passage. La consigne système ne change pas : son cache sert à toutes les dictées.
    static func userText(_ request: CorrectionRequest) -> String {
        guard request.autoParagraphs else { return CorrectionPrompt.userText(request) }
        var plain = request
        plain.autoParagraphs = false
        return (CorrectionPrompt.language(for: request) == .french ? note : englishNote) + "\n" + CorrectionPrompt.userText(plain)
    }

    private static let note = """
    Passage d'une dictée plus longue, dont la suite arrive à part. Paragraphes : ne coupe pas de ligne ; écris « ¶ » juste avant chaque phrase qui ouvre un nouveau paragraphe (nouveau sujet, nouvelle étape, formule de fin), la première comprise si le texte juste avant le curseur parle d'autre chose.
    """

    private static let englishNote = """
    Passage of a longer dictation; what follows comes separately. Paragraphs: do not break lines; write "¶" right before each sentence that opens a new paragraph (new topic, new step, closing), including the first one if the text just before the cursor is about something else.
    """

    /// « ¶ » de la réponse, avec ses espaces, en ouverture de paragraphe.
    static func readingParagraphs(_ answer: String) -> String {
        answer.replacingOccurrences(of: #"\s*¶\s*"#, with: String(paragraph), options: .regularExpression)
    }

    /// Paragraphes retenus. Sans voir la suite, le modèle en ouvre volontiers un par phrase : il en faut deux de chaque côté d'une
    /// coupure, sauf une salutation ou une formule de fin, seules sur leur ligne. Une liste reste toujours séparée de la suite.
    static func layOut(_ text: String, inParagraphs: Bool) -> String {
        let blocks = text.split(separator: paragraph).map(String.init), counts = blocks.map(sentenceCount)
        var result = "", current = 0, left = counts.reduce(0, +)
        for (block, count) in zip(blocks, counts) {
            let opens = inParagraphs && (current >= 2 || greets(result)) && (left >= 2 || closes(block))
            if opens || endsInList(result) {
                result += "\n\n"
                current = 0
            } else if !result.isEmpty {
                result += " "
            }
            result += block
            current += count
            left -= count
        }
        return result
    }

    /// Une liste compte pour deux : elle fait un paragraphe à elle seule.
    private static func sentenceCount(_ block: String) -> Int {
        max(StableSegments.sentenceEnds(in: block).count + 1, block.contains(where: \.isNewline) ? 2 : 1)
    }

    /// « Bonjour Claire, »
    private static func greets(_ text: String) -> Bool { text.last == "," && WordCount.count(text) <= 4 }

    /// « Merci encore et bonne journée. »
    private static func closes(_ block: String) -> Bool {
        let words = StableSegments.words(block).map(\.key)
        let line = words.joined(separator: " ") + " "
        return words.count <= 8 && closings.contains { line.hasPrefix($0 + " ") }
    }

    private static let closings = [
        "merci", "bonne", "bonnes", "bon courage", "bon week-end", "à bientôt", "à demain", "à plus", "à très vite", "cordialement",
        "bien à", "bises", "bisous", "thanks", "thank you", "have a", "see you", "best", "kind regards", "take care", "cheers",
    ]

    static func endsInList(_ text: String) -> Bool {
        let line = text[(text.lastIndex(where: \.isNewline).map(text.index(after:)) ?? text.startIndex)...]
        return line.range(of: #"^\s*(?:[-•*]|\d+[.)])\s"#, options: .regularExpression) != nil
    }
}

extension CorrectionRequest {
    /// Cette demande pour un seul passage. `before` : ce que la dictée a dit avant lui, vide pour le premier ; `other` : ce que
    /// l'autre transcription dit à sa place.
    public func passage(_ source: String, after before: String, alternative other: String? = nil) -> CorrectionRequest {
        var passage = self
        passage.transcript = source
        passage.alternativeTranscript = other
        // Devinée sur quelques mots, elle changerait d'un passage à l'autre.
        passage.language = CorrectionPrompt.language(for: self)
        if !before.isEmpty {
            passage.textBeforeCursor = (textBeforeCursor ?? "") + SmartJoin.adjust(before, before: textBeforeCursor)
        }
        passage.localDivergences = localDivergences.compactMap { $0.within(source) }
        return passage
    }
}

extension LocalDivergence {
    /// Le même passage vu dans une seule phrase, sans le mot de contexte pris à la phrase voisine ; nil s'il est ailleurs.
    func within(_ sentence: String) -> LocalDivergence? {
        if sentence.contains(heard) { return self }
        let mine = heard.split(whereSeparator: \.isWhitespace), theirs = local.split(whereSeparator: \.isWhitespace)
        guard mine.count > 1, theirs.count > 1 else { return nil }
        let opening = mine.dropFirst().joined(separator: " "), ending = mine.dropLast().joined(separator: " ")
        if sentence.hasPrefix(opening) { return LocalDivergence(heard: opening, local: theirs.dropFirst().joined(separator: " ")) }
        if sentence.hasSuffix(ending) { return LocalDivergence(heard: ending, local: theirs.dropLast().joined(separator: " ")) }
        return nil
    }

    /// Mêmes mots des deux côtés, à la ponctuation près.
    public func matches(_ other: LocalDivergence) -> Bool {
        TranscriptEquivalence.equivalent(heard, other.heard) && TranscriptEquivalence.equivalent(local, other.local)
    }
}

extension TextCleaner {
    /// Passages corrigés à part, remis bout à bout, relus par le garde-fou, puis finis comme une seule dictée. Un passage sans
    /// réponse garde ce qui a été dit, avec toutes les finitions de ce Mac. nil : le garde-fou refuse l'ensemble.
    public static func join(_ passages: [(source: String, draft: String?)], request: CorrectionRequest) async -> String? {
        let paragraph = CorrectionPassage.paragraph
        var text = "", before = ""
        for (index, passage) in passages.enumerated() {
            let answer = passage.draft
                ?? LocalFinish.apply(passage.source, from: .transcript, request: request.passage(passage.source, after: before))
            before += (before.isEmpty ? "" : " ") + passage.source
            if !text.isEmpty { text.append(answer.first == paragraph || CorrectionPassage.endsInList(text) ? paragraph : " ") }
            let bare = answer.trimmingCharacters(in: .whitespacesAndNewlines)
            text += index < passages.count - 1 ? closed(bare, like: passage.source) : bare
        }
        text = CorrectionPassage.layOut(text, inParagraphs: ParagraphPolicy.applies(to: request))
        let original = request.transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        let kept = faithful(text, transcript: original, request: request)
        guard kept != original || text == original else { return nil }
        return finish(kept, from: .correction, transcript: original, request: request)
    }

    /// Le ton détendu omet le point d'une phrase seule : au milieu d'un texte, celui de la dictée revient.
    private static func closed(_ draft: String, like source: String) -> String {
        let marks = ".?!…", closers = CharacterSet(charactersIn: "»”\"’')]").union(.whitespaces)
        guard !CorrectionPassage.endsInList(draft), let last = draft.trimmingCharacters(in: closers).last, !(marks + ":;,").contains(last),
              let mark = source.trimmingCharacters(in: closers).last, marks.contains(mark) else { return draft }
        return draft + String(mark)
    }
}
