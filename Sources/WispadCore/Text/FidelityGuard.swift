import Foundation

/// Garde-fou appliqué au texte rendu par le modèle de correction : il ne garde que des retouches fidèles
/// à ce qui a été dit. Le modèle ne doit ni recopier le contexte, ni traduire un mot, ni inventer une marque.
public enum FidelityGuard {
    private static func plainlyHeard(_ transcript: String, english: Bool) -> String {
        let heard = DictatedCode.apply(Hesitations.remove(transcript, english: english), english: english)
        return english ? heard : WrittenGrammar.expandOralSpellings(heard)
    }

    /// Texte à coller : la correction si elle est fidèle, sinon la transcription, retouchée au besoin.
    public static func check(
        transcript: String,
        corrected: String,
        context: String? = nil,
        dictionary: [String] = [],
        previousDictations: [String] = [],
        alternative: String? = nil,
        otherHearings: [String] = [],
        language: DictationLanguage = .french,
        keepRegister: Bool = true
    ) -> String {
        let language = language.spoken(in: transcript)
        guard language.hasGrammar else {
            let isFaithful = PlainGuard.isFaithful(
                transcript: transcript, corrected: corrected, contexts: (context.map { [$0] } ?? []) + previousDictations,
                hearings: (alternative.map { [$0] } ?? []) + otherHearings, dictionary: dictionary, language: language)
            return isFaithful ? corrected : transcript
        }
        // Ce que le code sait lire sans modèle est dit : « tiret tiret amend » vaut « --amend », et un « euh » au milieu d'une année ne la coupe pas.
        let plain = plainlyHeard(transcript, english: language == .english)
        return compare(transcript: plain, corrected: corrected, context: context, dictionary: dictionary, previousDictations: previousDictations,
                       alternative: alternative, otherHearings: otherHearings, language: language, keepRegister: keepRegister) ?? transcript
    }

    /// nil : la correction est refusée en entier.
    private static func compare(
        transcript: String,
        corrected: String,
        context: String?,
        dictionary: [String],
        previousDictations: [String],
        alternative: String?,
        otherHearings: [String],
        language: DictationLanguage,
        keepRegister: Bool
    ) -> String? {
        let heard = locatedWords(in: transcript).map(\.text)
        let grammarReference = language == .english ? transcript : WrittenGrammar.reference(transcript)
        // Autre écoute du même audio : un mot repris de là a été entendu, ce n'est ni une invention ni une traduction.
        // L'écoute locale compte aussi comme entendue ; seule l'autre écoute du fournisseur départage un petit mot
        // (`CorrectionPatch`), car elle suit le même découpage.
        let alsoHeard = ((alternative.map { [$0] } ?? []) + otherHearings).flatMap { locatedWords(in: $0).map(\.text) }
        let locatedCorrected = locatedWords(in: corrected)
        let written = locatedCorrected.map(\.text)
        guard !heard.isEmpty, !written.isEmpty else { return written.isEmpty ? nil : corrected }
        // Une correction enlève des hésitations et ajoute de la ponctuation : elle n'allonge pas le texte.
        // Seuls les mots comptent : les guillemets d'une citation ou un deux-points isolé n'en sont pas.
        let spoken = heard.filter(isWord).count
        if written.filter(isWord).count > spoken + max(4, spoken / 4) {
            // Pas de crédit de mots libre : un dépassement doit correspondre aux seules expansions reconnues.
            guard grammarReference != transcript,
                  WrittenGrammar.matches(reference: grammarReference, corrected: corrected)
            else { return nil }
        }
        if copiesContext(written: written, heard: heard, context: context, additional: previousDictations, alsoHeard: alsoHeard) {
            return nil
        }
        if losesTheDictation(heard: heard, written: written, alsoHeard: alsoHeard) { return nil }
        let repaired = restoreTranslatedWords(
            heard: heard,
            written: written,
            corrected: corrected,
            dictionary: dictionary,
            context: context,
            previousDictations: previousDictations,
            alsoHeard: alsoHeard,
            prelocatedCorrected: locatedCorrected
        )
        // Le ton soigné peut rendre un mot familier plus soutenu ; les autres gardent les mots de la personne.
        let register = keepRegister
            ? restoreRegisterWords(heard: heard, corrected: repaired, prelocatedCorrected: repaired == corrected ? locatedCorrected : nil)
            : repaired
        let restored = restoreUnspokenReferences(
            heard: heard,
            corrected: register,
            alsoHeard: alsoHeard,
            prelocatedCorrected: register == corrected ? locatedCorrected : nil
        )
        // Une année que personne n'a dite (« le trois novembre » → « 03/11/2026 ») est retirée de la date.
        let dated = DateTimeWriter.removingUnspokenYears(from: restored, heard: heard + alsoHeard)
        let locatedDated = dated == corrected ? locatedCorrected : nil
        if spoken <= shortDictationWords,
           changesShortDictation(heard: heard, corrected: dated, alsoHeard: alsoHeard, prelocatedCorrected: locatedDated),
           (grammarReference == transcript || !WrittenGrammar.matches(reference: grammarReference, corrected: dated)) {
            return nil
        }
        // Une transcription sans mot (« … ») dont la réponse n'était qu'une référence inventée : rien ne resterait à coller.
        if dated.allSatisfy(\.isWhitespace) { return nil }
        // Phrase perdue, nombre changé, négation ajoutée, mot remplacé par un autre : les mots dits reprennent leur place.
        guard let faithful = MeaningGuard.repair(
            transcript: transcript,
            corrected: restoreDroppedPercents(heard: transcript, corrected: dated),
            hearings: (alternative.map { [$0] } ?? []) + otherHearings,
            dictionary: dictionary,
            english: language == .english,
            keepRegister: keepRegister
        ) else { return nil }
        // Un petit mot utile retiré (« pas », « vraiment », « si ») reprend sa place dans la correction. Jeter toute
        // la correction pour lui recollait la transcription brute, « euh » compris : 27 dictées réelles sur 31 du
        // 30 au 31 octobre 2026.
        guard let kept = restoringShortInternalWords(
            heard: heard,
            corrected: faithful,
            prelocatedCorrected: faithful == corrected ? locatedCorrected : nil
        ) else { return nil }
        guard let alternative, !alternative.isEmpty else { return kept }
        return CorrectionPatch.keepHeardWord(corrected: kept, transcript: transcript, alternative: alternative)
    }

    /// Un pourcentage dit (« cent pour cent », « 15 % », « fifteen percent ») dont la correction a gardé le nombre
    /// mais perdu le « % » le retrouve : « c'est fiable à 100 » → « c'est fiable à 100% », que la mise en forme des
    /// nombres écrit ensuite au format choisi. Le 28 octobre 2026, un « cent pour cent » dicté est devenu « 100 ».
    /// Seulement quand chaque nombre en cause apparaît autant de fois dans la correction que dans ce qui a été dit :
    /// les occurrences se suivent alors dans le même ordre, et seule celle qui suivait « pour cent » reçoit le signe.
    /// Un nombre réécrit, changé ou mis en lettres laisse le texte tel quel.
    static func restoreDroppedPercents(heard: String, corrected: String) -> String {
        let said = spokenNumbers(heard)
        let percentValues = Set(said.filter(\.isPercent).map(\.value))
        guard !percentValues.isEmpty else { return corrected }
        let written = writtenNumbers(corrected)
        var insertions: [Int] = []
        for value in percentValues {
            let saidHere = said.filter { $0.value == value }
            let writtenHere = written.filter { $0.value == value }
            guard saidHere.count == writtenHere.count else { continue }
            for (spoken, number) in zip(saidHere, writtenHere) where spoken.isPercent && !number.isPercent {
                insertions.append(number.end)
            }
        }
        guard !insertions.isEmpty else { return corrected }
        let result = NSMutableString(string: corrected)
        for location in insertions.sorted(by: >) { result.insert("%", at: location) }
        return result as String
    }

    /// Un nombre d'un texte : sa valeur (« 100 », « 2.5 », « 1250 »), s'il est suivi d'un pourcentage, et la fin de
    /// ses chiffres dans le texte écrit (position UTF-16).
    struct NumberMention: Equatable {
        var value: String
        var isPercent: Bool
        var end: Int = 0
    }

    private static let numberPattern = try! NSRegularExpression(
        pattern: #"[0-9]+(?:[ \x{00A0}\x{202F}][0-9]{3})*(?:[.,][0-9]+)?"#)
    private static let spokenTokenPattern = try! NSRegularExpression(
        pattern: #"[0-9]+(?:[ \x{00A0}\x{202F}][0-9]{3})*(?:[.,][0-9]+)?|%|\p{L}+"#)

    /// Valeur comparable d'un nombre écrit en chiffres : sans espace de milliers, décimale avec un point.
    private static func canonical(_ digits: String) -> String {
        digits.filter { !$0.isWhitespace && $0 != "\u{00A0}" && $0 != "\u{202F}" }.replacingOccurrences(of: ",", with: ".")
    }

    /// Nombres de ce qui a été dit, en chiffres ou en lettres, et ceux qui précèdent « pour cent », « percent » ou « % ».
    static func spokenNumbers(_ text: String) -> [NumberMention] {
        let lower = text.lowercased() as NSString
        let raw = spokenTokenPattern.matches(in: lower as String, range: NSRange(location: 0, length: lower.length))
            .map { lower.substring(with: $0.range) }
        // « pour cent », « per cent », « pourcent(s) » et « percent » deviennent « % » avant de lire les nombres en
        // lettres : le « cent » de « pour cent » n'est pas un nombre.
        var tokens: [String] = []
        var index = 0
        while index < raw.count {
            let token = raw[index]
            if (token == "pour" || token == "per"), index + 1 < raw.count, raw[index + 1] == "cent" || raw[index + 1] == "cents" {
                tokens.append("%")
                index += 2
                continue
            }
            tokens.append(["pourcent", "pourcents", "percent"].contains(token) ? "%" : token)
            index += 1
        }
        let spelled = SpokenNumbers.spell(tokens)
        // « deux virgule cinq » → « 2.5 », « two point five » → « 2.5 ».
        var merged: [String] = []
        index = 0
        while index < spelled.count {
            if index + 2 < spelled.count, ["virgule", "point"].contains(spelled[index + 1]),
               spelled[index].allSatisfy(\.isNumber), spelled[index + 2].allSatisfy(\.isNumber) {
                merged.append(spelled[index] + "." + spelled[index + 2])
                index += 3
                continue
            }
            merged.append(spelled[index])
            index += 1
        }
        return merged.indices.compactMap { position in
            let token = merged[position]
            guard let first = token.first, first.isNumber else { return nil }
            return NumberMention(value: canonical(token), isPercent: position + 1 < merged.count && merged[position + 1] == "%")
        }
    }

    /// Nombres en chiffres d'un texte corrigé, chacun avec la fin de ses chiffres et s'il est suivi d'un pourcentage.
    static func writtenNumbers(_ text: String) -> [NumberMention] {
        let ns = text as NSString
        return numberPattern.matches(in: text, range: NSRange(location: 0, length: ns.length)).map { match in
            let end = NSMaxRange(match.range)
            let after = ns.substring(from: end).lowercased()
            let rest = after.drop { $0 == " " || $0 == "\u{00A0}" || $0 == "\u{202F}" }
            let percent = rest.hasPrefix("%") || rest.hasPrefix("pour cent") || rest.hasPrefix("pourcent")
                || rest.hasPrefix("percent") || rest.hasPrefix("per cent")
            return NumberMention(value: canonical(ns.substring(with: match.range)), isPercent: percent, end: end)
        }
    }

    /// Une dictée de trois mots au plus n'offre aucun contexte au modèle : il ne peut qu'y deviner.
    static let shortDictationWords = 3

    /// Remet les mots utiles retirés juste après le mot écrit qui les précédait, avant sa ponctuation (après elle pour un
    /// mot qui tient à la suite : « je », « le », ou un mot que la personne a dit après une pause) : le reste de
    /// la correction (hésitations retirées, négation, ponctuation) est gardé. nil si un trou ne se situe pas.
    static func restoringShortInternalWords(heard: [String], corrected: String) -> String? {
        restoringShortInternalWords(heard: heard, corrected: corrected, prelocatedCorrected: nil)
    }

    private static func restoringShortInternalWords(heard: [String], corrected: String, prelocatedCorrected: [LocatedWord]?) -> String? {
        let located = (prelocatedCorrected ?? locatedWords(in: corrected)).filter { isWord($0.text) }
        let deletions = shortInternalDeletions(heard: heard, corrected: corrected, locatedWordsOnly: located)
        guard !deletions.isEmpty else { return corrected }
        // Une rectification orale perdue (« quatre vis, non, six vis » → « 4 vis ») ou un nombre retiré ne se
        // recolle pas en morceaux : la transcription reste, comme avant.
        for deletion in deletions {
            let keys = deletion.words.map { CorrectionLearner.key($0) }
            // « enfin » seul reste une nuance qu'on remet ; « non, six vis » perdu laisse la transcription.
            if (keys.count > 1 && keys.contains(where: correctionCues.contains))
                || !spokenNumbers(deletion.words.joined(separator: " ")).isEmpty {
                return nil
            }
        }
        let text = corrected as NSString
        let result = NSMutableString(string: corrected)
        for deletion in deletions.sorted(by: { $0.gap > $1.gap }) {
            guard deletion.gap > 0, deletion.gap <= located.count else { return nil }
            let previous = located[deletion.gap - 1]
            let token = text.substring(with: previous.range)
            let closing = token.reversed().prefix { closingMarks.contains($0) }
            if deletion.leads, !closing.isEmpty, deletion.gap < located.count {
                // « Bon, y a » dit « bon je vais » : le mot tient à la suite, il revient après la virgule.
                let next = located[deletion.gap].range, opens = closing.contains { ".!?…".contains($0) }
                let words = deletion.words.joined(separator: " ")
                if opens, deletion.nextIsLowercase {
                    let first = text.rangeOfComposedCharacterSequence(at: next.location)
                    result.replaceCharacters(in: first, with: text.substring(with: first).lowercased())
                }
                result.insert((opens ? words.capitalizedStart : words) + " ", at: next.location)
                continue
            }
            let location = NSMaxRange(previous.range) - String(closing).utf16.count
            result.insert(" " + deletion.words.joined(separator: " "), at: location)
        }
        return result as String
    }

    private static let closingMarks: Set<Character> = Set(".,;:!?…»”\")]")

    /// Groupe de mots utiles retiré : position du premier mot écrit après le trou, et mots dits, tels qu'écrits.
    struct ShortDeletion: Equatable {
        var gap: Int
        var words: [String]
        /// Le groupe tient au mot qui le suit, pas à celui qui le précède.
        var leads = false
        var nextIsLowercase = false
    }

    static func shortInternalDeletions(heard: [String], corrected: String) -> [ShortDeletion] {
        let located = locatedWords(in: corrected).filter { isWord($0.text) }
        return shortInternalDeletions(heard: heard, corrected: corrected, locatedWordsOnly: located)
    }

    private static func shortInternalDeletions(heard: [String], corrected: String, locatedWordsOnly located: [LocatedWord]) -> [ShortDeletion] {
        let saidWords = spokenWords(heard)
        let said = saidWords.map(\.key)
        let written = spokenWords(located.map(\.text)).map(\.key)
        guard said != written else { return [] }
        let sentenceStarts = sentenceStartFlags(heard), breaks = sentenceStartFlags(heard, after: ",;:.!?…»)")
        // Mots des deux textes ramenés à ce qui s'en dit, seulement si un trou reste à juger.
        var counts: ([String: Int], [String: Int])?
        func wordCounts() -> ([String: Int], [String: Int]) {
            if let counts { return counts }
            let both = [heard.joined(separator: " "), corrected].map { text in
                Dictionary(SpokenForm(text).tokens.map { ($0.key, 1) }, uniquingKeysWith: +)
            }
            counts = (both[0], both[1])
            return (both[0], both[1])
        }
        var deletions: [ShortDeletion] = []
        for hunk in CorrectionLearner.replacements(said, written, oneSided: true)
        where hunk.newWords.isEmpty && (1...3).contains(hunk.oldWords.count)
            && hunk.oldStart > 0 && hunk.oldEnd < said.count {
            let removed = hunk.oldWords
            if removed.allSatisfy(TranscriptEquivalence.fillers.contains) { continue }
            if restartsAroundFillers(removed, start: hunk.oldStart, end: hunk.oldEnd, said: said) { continue }
            // Mot déplacé plutôt que perdu : il reste écrit aussi souvent qu'il a été dit.
            if removed.allSatisfy({ word in written.filter { $0 == word }.count >= said.filter { $0 == word }.count }) {
                continue
            }
            // « il y a » et « y a » s'entendent pareil : le ton choisit, pas le garde-fou.
            if removed == ["il"], SpokenTurns.impersonal.contains(said[hunk.oldEnd]) { continue }
            if repeatsNominalSubject(removed, at: hunk.oldStart, heard: said) { continue }
            if let repeated = removed.first, removed.allSatisfy({ $0 == repeated }),
               said[hunk.oldStart - 1] == repeated || said[hunk.oldEnd] == repeated { continue }
            // Bégaiement ou répétition immédiatement voisine : garder une seule occurrence.
            let count = removed.count
            if hunk.oldStart >= count,
               said[(hunk.oldStart - count)..<hunk.oldStart].elementsEqual(removed) { continue }
            if hunk.oldEnd + count <= said.count,
               said[hunk.oldEnd..<(hunk.oldEnd + count)].elementsEqual(removed) { continue }
            if repeatedTics.contains(removed), said.indices.filter({ start in
                start + count <= said.count && said[start..<(start + count)].elementsEqual(removed)
            }).count > 1 { continue }
            // Une reprise retire la valeur remplacée ET sa marque ; « enfin » ou « plutôt » seuls restent une nuance.
            if removed.dropFirst().contains(where: correctionCues.contains) { continue }
            if correctionPhrases.contains(where: { removed.suffix($0.count).elementsEqual($0) }) { continue }
            // Le diff peut accrocher la première occurrence d'un nom répété (« quatre vis, non, six vis »).
            // La reprise après ce nom n'est retirée que si son contenu est réellement écrit juste avant le point
            // de suppression. Les nombres en lettres/chiffres partagent la même comparaison sémantique.
            if correctionCues.contains(removed[0]), removed.last == said[hunk.oldStart - 1], hunk.newStart > 0 {
                let rawHeard = heard.filter(isWord)
                let replacement = rawHeard[(hunk.oldStart + 1)..<hunk.oldEnd].joined(separator: " ")
                if (1...min(4, hunk.newStart)).contains(where: { count in
                    sameCorrectionContents(replacement,
                        located[(hunk.newStart - count)..<hunk.newStart].map(\.text).joined(separator: " "))
                }) { continue }
            }
            // « trois enfants, enfin quatre » → « quatre enfants » : ce qu'annonce la marque est écrit juste avant.
            if removed.count > 1, correctionCues.contains(removed[0]) {
                func keys(_ words: ArraySlice<String>) -> [String] { SpokenForm(words.joined(separator: " ")).tokens.map(\.key) }
                let before = Set(keys(located[max(0, hunk.newStart - 4)..<hunk.newStart].map(\.text)[...]))
                let announced = keys(heard.filter(isWord)[(hunk.oldStart + 1)..<hunk.oldEnd])
                if announced.allSatisfy({ before.contains($0) || lightWords.contains($0) }) { continue }
            }
            // « le serveur en fait il répond » : un marqueur entre le sujet et le pronom qui le reprend.
            if let pronoun = removed.last, OralMarkers.isPhrase(Array(removed.dropLast())), hunk.oldStart >= 2,
               repeatsNominalSubject([pronoun], at: hunk.oldStart, heard: Array(said[..<hunk.oldStart]) + [pronoun] + said[hunk.oldEnd...]) { continue }
            let phrase = saidWords[hunk.oldStart..<hunk.oldEnd].map(\.text)
            if rendersFormatting(removed, phrase: phrase, at: hunk.newStart, written: located, corrected: corrected) { continue }
            let markers = OralMarkers.indices(in: said, range: hunk.oldStart..<hunk.oldEnd) { breaks[$0] }
            if losesNoMeaning((hunk.oldStart..<hunk.oldEnd).filter { !markers.contains($0) }.map { said[$0] },
                              gap: hunk.newStart, written: written, corrected: corrected) { continue }
            // « soixante-huit kilos cinq » → « 68,5 kilos » : rien n'est perdu, tout est écrit aussi souvent que dit.
            let (spoken, rendered) = wordCounts()
            if SpokenForm(phrase.joined(separator: " ")).tokens.allSatisfy({ rendered[$0.key, default: 0] >= spoken[$0.key, default: 1] }) { continue }
            // Phrase orale coupée en deux par la correction : « …quand même et malheureusement… » → « …quand même.
            // Malheureusement… ». La conjonction disparaît avec la ponctuation qui la remplace.
            if removed.allSatisfy({ coordinators.contains($0) || lightWords.contains($0) || TranscriptEquivalence.fillers.contains($0) }),
               hunk.newStart > 0, hunk.newStart <= located.count,
               punctuated(after: located[hunk.newStart - 1].range,
                          before: hunk.newStart < located.count ? located[hunk.newStart].range.location : nil, in: corrected) {
                continue
            }
            // Proposition abandonnée en bord de phrase : « …bloquait tout. Et je, est-ce que tu peux… ».
            if hunk.oldEnd < sentenceStarts.count, sentenceStarts[hunk.oldEnd] || sentenceStarts[hunk.oldStart], removed.allSatisfy({
                lightWords.contains($0) || subjectPronouns.contains($0) || coordinators.contains($0)
                    || TranscriptEquivalence.fillers.contains($0)
            }) { continue }
            let words = (hunk.oldStart..<hunk.oldEnd).filter { !TranscriptEquivalence.fillers.contains(said[$0]) }.map { index -> String in
                let word = saidWords[index].text
                // Majuscule de début de phrase dans la dictée, plus en début de phrase une fois remis.
                guard index < sentenceStarts.count, sentenceStarts[index], word.count > 1,
                      word.dropFirst() == word.dropFirst().lowercased() else { return word }
                return word.prefix(1).lowercased() + word.dropFirst()
            }
            let leads = subjectPronouns.contains(removed[count - 1]) || lightWords.contains(removed[count - 1])
                || (breaks[hunk.oldStart] && !breaks[hunk.oldEnd])
            deletions.append(ShortDeletion(gap: hunk.newStart, words: words, leads: leads,
                                           nextIsLowercase: saidWords[hunk.oldEnd].text.first?.isLowercase == true))
        }
        return deletions
    }

    /// Pour chaque mot dit (même filtre que `spokenWords`), s'il ouvrait une phrase de la dictée, ou suivait un de ces signes.
    private static func sentenceStartFlags(_ heard: [String], after marks: String = ".!?…") -> [Bool] {
        var flags: [Bool] = []
        var opens = true
        for token in heard {
            if !CorrectionLearner.key(strip(token)).isEmpty { flags.append(opens) }
            if let last = token.last { opens = marks.contains(last) }
        }
        return flags
    }

    /// Faux départ repris aussitôt, hésitations comprises : « c'est euh c'est », « les mmh les », « des z, des
    /// zéros », « il peut euh il peut ». Sans les hésitations, le groupe retiré répète ses voisins ou lui-même, ou
    /// commence par l'amorce du mot qui le suit : une consonne seule, ou 3 lettres au plus reprises avec les mots qui
    /// les précédaient. « il a aussi » garde son « a » : un vrai petit mot n'est pas une amorce.
    private static func restartsAroundFillers(_ removed: [String], start: Int, end: Int, said: [String]) -> Bool {
        let content = removed.filter { !TranscriptEquivalence.fillers.contains($0) }
        guard !content.isEmpty else { return true }
        let count = content.count
        if count % 2 == 0, content.prefix(count / 2).elementsEqual(content.suffix(count / 2)) { return true }
        if end + count <= said.count, said[end..<(end + count)].elementsEqual(content) { return true }
        if start >= count, said[(start - count)..<start].elementsEqual(content) { return true }
        // Faux départ aussitôt suivi d'un bégaiement : « une petite, un un cahouet ».
        if end + 1 < said.count, said[end] == said[end + 1] { return true }
        // Amorce : « z » avant « zéros », puis les mots qui la précédaient déjà (« des »).
        if let fragment = content.first, fragment.count <= 3, end < said.count,
           said[end].count > fragment.count, said[end].hasPrefix(fragment) {
            let rest = content.dropFirst()
            if rest.isEmpty { return fragment.count == 1 && !"aeiouy".contains(fragment) }
            return start >= rest.count && said[(start - rest.count)..<start].elementsEqual(rest)
        }
        return false
    }

    private static let signedNumberPattern = try! NSRegularExpression(pattern: #"[+−-]\s*(?=[0-9])"#)

    /// L'équivalence d'écoute ignore une partie de la ponctuation : les valeurs, pourcentages et signes ont
    /// donc leur propre contrôle avant d'autoriser la disparition d'une reprise autour d'un nom répété.
    private static func sameCorrectionContents(_ heard: String, _ written: String) -> Bool {
        func signs(_ text: String) -> [String] {
            let ns = text as NSString
            return signedNumberPattern.matches(in: text, range: NSRange(location: 0, length: ns.length)).map {
                ns.substring(with: $0.range).contains("+") ? "+" : "-"
            }
        }
        return signs(heard) == signs(written) && spokenNumbers(heard) == spokenNumbers(written)
            && TranscriptEquivalence.equivalent(heard, written)
    }

    /// Dislocation orale très bornée (« le voyant il est vert », « le son il a tendance à couper »). Le pronom doit
    /// reprendre un groupe déterminant + nombre/ordinal facultatifs + nom, et un verbe doit le suivre.
    private static func repeatsNominalSubject(_ removed: [String], at offset: Int, heard: [String]) -> Bool {
        guard removed.count == 1, let pronoun = removed.first, let forms = repeatedSubjects[pronoun],
              offset + 1 < heard.count, offset >= 2,
              heard[offset + 1] == forms.verb || !CorrectionPatch.functionWords.union(subjectClitics).contains(heard[offset + 1])
                || ["a", "ont", "va", "vont", "fait", "font"].contains(heard[offset + 1]) else { return false }
        let noun = heard[offset - 1]
        guard noun.contains(where: \.isLetter), !subjectStops.contains(noun) else { return false }
        for length in 2...min(4, offset) {
            let start = offset - length
            guard forms.determiners.contains(heard[start]),
                  start == 0 || !subjectClitics.contains(heard[start - 1]) else { continue }
            let modifiers = Array(heard[(start + 1)..<(offset - 1)])
            if modifiers.isEmpty { return true }
            if modifiers.count == 1, isSubjectNumber(modifiers[0]) || subjectOrdinals.contains(modifiers[0]) { return true }
            if modifiers.count == 2, isSubjectNumber(modifiers[0]), subjectOrdinals.contains(modifiers[1]) { return true }
        }
        return false
    }

    private static func isSubjectNumber(_ word: String) -> Bool {
        Int(word) != nil || SpokenNumbers.parse([word], from: 0)?.next == 1
    }

    private static let repeatedSubjects: [String: (verb: String, determiners: Set<String>)] = [
        "il": ("est", ["le", "un", "ce", "cet", "mon", "ton", "son", "notre", "votre", "leur"]),
        "elle": ("est", ["la", "une", "cette", "ma", "ta", "sa", "notre", "votre", "leur"]),
        "ils": ("sont", ["les", "des", "ces", "mes", "tes", "ses", "nos", "vos", "leurs"]),
        "elles": ("sont", ["les", "des", "ces", "mes", "tes", "ses", "nos", "vos", "leurs"])
    ]
    private static let subjectClitics: Set<String> = ["je", "tu", "il", "elle", "ils", "elles", "nous", "vous", "me", "te", "se", "ne"]
    private static let subjectStops = CorrectionPatch.functionWords.union(subjectClitics).union([
        "et", "ou", "mais", "donc", "car", "que", "qui", "si", "est", "sont", "a", "ont", "pas", "plus", "sans", "avec"
    ])
    private static let subjectOrdinals: Set<String> = [
        "premier", "premiere", "premiers", "premieres", "deuxieme", "deuxiemes", "troisieme", "troisiemes",
        "quatrieme", "quatriemes", "cinquieme", "cinquiemes", "sixieme", "sixiemes"
    ]

    private static let correctionCues: Set<String> = [
        "non", "pardon", "enfin", "plutot", "attends", "no", "sorry", "rather", "actually"
    ]
    private static let correctionPhrases = [
        "je veux dire", "en fait non", "i mean", "no wait", "or rather", "scratch that"
    ].map { $0.split(separator: " ").map(String.init) }
    private static let repeatedTics = ["genre", "en fait", "tu vois", "like", "you know"]
        .map { $0.split(separator: " ").map(String.init) }

    /// Ce qu'une réécriture fidèle retire sans perdre de sens, marqueurs de l'oral déjà ôtés : mots grammaticaux (articles,
    /// prépositions, pronoms, auxiliaires), nombres remis en forme, et mot porteur
    /// repris juste à côté sous une forme proche (« button » → « bouton », « t'as » → « tu as »). Restent jugés : les
    /// négations, les nuances et les compléments (« vraiment », « assez franchement », « dans ce cas »). Mesuré le
    /// 31 octobre 2026 sur 31 vraies dictées : la règle stricte jetait 27 corrections fidèles pour de tels mots.
    private static func losesNoMeaning(_ removed: [String], gap: Int, written: [String], corrected: String) -> Bool {
        let meaningful = removed.filter { word in
            !lightWords.contains(word) && !TranscriptEquivalence.fillers.contains(word) && !word.contains(where: \.isNumber)
                // Une consonne seule est une amorce (« le Twitter v… de Capucine »), pas un mot.
                && !(word.count == 1 && !"aeiouy".contains(word))
        }
        guard !meaningful.isEmpty else { return true }
        // Autour du trou, d'une longueur de plus que le groupe : une reprise peut fusionner ses deux versions.
        let window = written[max(0, gap - removed.count - 3)..<min(written.count, gap + removed.count + 2)]
        return meaningful.allSatisfy { word in
            if let symbol = renderedSymbols[word], corrected.contains(symbol) { return true }
            return window.contains { other in
                // Même mot, ou mot corrigé à l'oreille (« button » → « bouton ») : même initiale, deux lettres
                // d'écart au plus sur six. « presque » n'est pas « reste ».
                other == word || (word.count >= 3 && other.first == word.first && soundsAlike(other, word) >= 0.65)
            }
        }
    }

    /// Mots grammaticaux (clés sans accent ni apostrophe), français puis anglais. « ne » rétabli ou retiré ne change
    /// pas le sens ; les négations (« pas », « jamais », « rien »…), « si », « et », « ou », « mais » et les pronoms
    /// sujets restent jugés : « Je le vois il est prêt » garde son « il », « clair et sera prêt » son « et ».
    static let lightWords: Set<String> = [
        "le", "la", "les", "l", "un", "une", "des", "du", "de", "d", "au", "aux", "ce", "cet", "cette", "ces",
        "mon", "ma", "mes", "ton", "ta", "tes", "son", "sa", "ses", "notre", "nos", "votre", "vos", "leur", "leurs",
        "a", "en", "dans", "sur", "sous", "avec", "pour", "par", "chez", "vers", "que", "qu",
        "qui", "dont", "quand", "comme", "j", "t",
        "me", "m", "te", "se", "s", "lui", "y", "ca", "cela", "c", "cest", "ne", "n", "est", "sont", "suis", "es",
        "ai", "as", "ont", "avait", "etait", "lequel", "laquelle", "lesquels", "lesquelles",
        // Pronom et verbe contractés à l'oral : « t'as », « j'sais », « qu'on », « y a ».
        "jai", "tas", "tes", "tavais", "tetais", "jetais", "quil", "quils", "quelle", "quelles", "quon", "jsuis",
        "jsais", "jpeux", "jveux", "jvais", "ya", "cetait", "sil", "sils", "nest", "na",
        "the", "an", "of", "to", "in", "on", "at", "for", "with", "that", "this", "it", "is",
        "are", "was", "me", "him", "her", "us", "them", "my", "your", "its",
    ]

    static let coordinators: Set<String> = ["et", "ou", "mais", "and", "or", "but"]

    /// Ponctuation écrite entre un mot et le suivant (ou la fin du texte), celle du mot compris.
    private static func punctuated(after previous: NSRange, before next: Int?, in text: String) -> Bool {
        let ns = text as NSString
        let start = previous.location
        let end = next ?? ns.length
        guard end >= start else { return false }
        return ns.substring(with: NSRange(location: start, length: end - start)).contains { ",;:.!?…".contains($0) }
    }

    /// Pronoms sujets : jugés comme des mots porteurs, sauf dans une proposition abandonnée.
    static let subjectPronouns: Set<String> = [
        "je", "tu", "il", "elle", "on", "nous", "vous", "ils", "elles", "i", "you", "he", "she", "we", "they",
    ]

    /// Mots que la correction écrit en symbole : « cetera » → « etc. », « euros » → « € ».
    private static let renderedSymbols: [String: String] = [
        "cetera": "etc", "euros": "€", "euro": "€", "dollars": "$", "dollar": "$", "pourcent": "%", "cent": "%", "arobase": "@",
    ]

    /// Le marqueur oral a bien reçu sa représentation écrite : pas d'exception globale pour une dictée en liste.
    private static func rendersFormatting(_ removed: [String], phrase words: [String], at gap: Int, written: [LocatedWord], corrected: String) -> Bool {
        let phrase = removed.joined(separator: " "), command = SpokenPunctuation.command(saying: words)
        if corrected.contains(where: \.isNewline) {
            if command?.marks.contains("\n") == true { return true }
            if listMarker.firstMatch(in: phrase, range: NSRange(phrase.startIndex..., in: phrase)) != nil { return true }
        }
        let ns = corrected as NSString
        let start = gap > 0 && gap <= written.count ? NSMaxRange(written[gap - 1].range) : 0
        let end = gap < written.count ? written[gap].range.location : ns.length
        let between = ns.substring(with: NSRange(location: start, length: max(0, end - start)))
        if listBoundary.firstMatch(in: between, range: NSRange(between.startIndex..., in: between)) != nil {
            // « deux, gonfler les pneus » → « 2. Gonfler les pneus » : le numéro dit est en tête de sa ligne.
            let rest = removed.filter { !listLinks.contains($0) }, number = SpokenForm(rest.first ?? "").tokens.first?.writtenDigits ?? ""
            if rest.isEmpty || rest.count == 1 && !number.isEmpty && between.contains(number) { return true }
        }
        // « 8h du matin » → « 8h » : sans autre précision, une heure est déjà celle du matin.
        if ["du matin", "in the morning"].contains(phrase), gap > 0, gap <= written.count,
           written[gap - 1].text.range(of: #"(?i)^(?:[0-9]{1,2}(?:h|:)(?:[0-9]{2})?|h|am)$"#, options: .regularExpression) != nil { return true }
        guard let marks = command?.marks ?? (percentPhrases.contains(phrase) ? ["%"] : nil) else { return false }
        // Un guillemet ou une parenthèse entoure toute la suite.
        if command?.isPaired == true, corrected.contains(where: marks.contains) { return true }
        // La ponctuation doit être à la place de la commande, pas seulement ailleurs dans le texte.
        let before = gap > 0 && gap <= written.count ? written[gap - 1].text : ""
        let after = gap < written.count ? written[gap].text : ""
        // « user underscore id » → « user_id » : le signe est dans le mot.
        let inside = marks.contains { "_-/\\#=@.*".contains($0) && (before.dropLast().contains($0) || after.dropFirst().contains($0)) }
        return inside || (punctuationSuffix(before) + between + punctuationPrefix(after)).contains(where: marks.contains)
    }

    private static let listLinks: Set<String> = [
        "et", "and", "puis", "then", "aussi", "also", "dabord", "tout", "ensuite", "apres", "enfin", "finalement", "premier", "deuxieme", "troisieme",
        "first", "firstly", "second", "secondly", "third", "thirdly", "next", "finally", "lastly", "last",
    ]
    private static let listBoundary = try! NSRegularExpression(pattern: #"\n[ \t]*(?:[-*•]|[0-9]+[.)])[ \t]+$"#)
    private static let percentPhrases: Set<String> = ["pour cent", "pour cents", "pourcent", "pourcents", "percent", "per cent"]
    private static let listMarker = try! NSRegularExpression(pattern:
        #"^(?:(?:et|and|puis|then|enfin) )?(?:(?:premier|premiere|deuxieme|second|seconde|troisieme|quatrieme|cinquieme|sixieme|septieme|huitieme|neuvieme|dixieme) (?:puce|point)|(?:premierement|deuxiemement|troisiemement|quatriemement|cinquiemement|sixiemement|septiemement|huitiemement|neuviemement|dixiemement)|(?:first|second|third|fourth|fifth|sixth|seventh|eighth|ninth|tenth) (?:bullet|point)|firstly|secondly|thirdly|fourthly|fifthly)$"#)

    /// À partir de ce nombre de mots dits, on peut juger qu'une correction a perdu la dictée.
    static let judgedDictationWords = 8

    /// La correction a perdu la dictée : sur au moins `judgedDictationWords` mots dits, elle n'en garde même pas un
    /// quart, et elle se compose surtout de mots que personne n'a dits, ou d'aucun mot. Le modèle a répondu à côté
    /// (texte de la fenêtre recopié, réponse à la question dictée, traduction) au lieu de corriger. Le 15 octobre,
    /// 193 mots dits sont devenus « Travaillez avec Codex », trois mots absents de la dictée.
    /// Ne comptent pas comme inventés : les mots entendus par l'autre écoute, et les nombres mis en forme
    /// (« vingt-quatre octobre » → « 24/10 »). Une correction qui ne garde que peu de mots, tous dits (« … non,
    /// oublie tout, écris juste merci » → « Merci. »), reste.
    static func losesTheDictation(heard: [String], written: [String], alsoHeard: [String] = []) -> Bool {
        let said = heard.map { CorrectionLearner.key(strip($0)) }.filter { !$0.isEmpty }
        guard said.count >= judgedDictationWords else { return false }
        // « paul.martin@exemple.fr » rend chaque mot épelé.
        let writtenKeys = written.map(strip).flatMap { word in
            word.contains { "@/_.".contains($0) } ? word.split { !($0.isLetter || $0.isNumber) }.map { CorrectionLearner.key(String($0)) } : [CorrectionLearner.key(word)]
        }.filter { !$0.isEmpty }
        // Plus aucun mot, une ponctuation seule : rien de ce qui a été dit ne reste.
        guard !writtenKeys.isEmpty else { return true }
        if answersInstead(said: said, written: writtenKeys) { return true }
        let kept = Set(writtenKeys)
        guard said.filter(kept.contains).count * 4 < said.count else { return false }
        let known = Set(said).union(alsoHeard.map { CorrectionLearner.key(strip($0)) })
        let words = writtenKeys.filter { !$0.contains(where: \.isNumber) }
        return words.filter { !known.contains($0) }.count * 2 > words.count
    }

    /// À partir de ce nombre de mots dits (hésitations à part), une correction deux fois plus courte est jugée.
    static let answerJudgedWords = 15

    /// Le modèle a répondu à la dictée au lieu de la corriger : le texte rendu fait moins de la moitié des mots dits
    /// (hésitations à part) et moins de 80 % de ses mots suivent la dictée dans l'ordre. Les petits mots d'une
    /// réponse (« un », « de », « ta ») se retrouvent toujours dans une longue dictée : seul l'ordre les départage.
    /// Le 20 décembre 2026, une question de 121 mots dictée dans une page de chat est devenue une réponse d'une phrase.
    /// Une phrase annulée à l'oral (« … oublie tout, écris juste merci beaucoup ») garde des mots dits, dans l'ordre.
    static func answersInstead(said: [String], written: [String]) -> Bool {
        let spoken = said.filter { !TranscriptEquivalence.fillers.contains($0) && !$0.contains(where: \.isNumber) }
        let words = written.filter { !$0.contains(where: \.isNumber) }
        guard spoken.count >= answerJudgedWords, !words.isEmpty, words.count * 2 < spoken.count else { return false }
        return commonSubsequence(words, spoken) * 5 < words.count * 4
    }

    /// Longueur de la plus longue suite de mots communs aux deux textes, dans le même ordre.
    static func commonSubsequence(_ first: [String], _ second: [String]) -> Int {
        var previous = [Int](repeating: 0, count: second.count + 1)
        for word in first {
            var current = [Int](repeating: 0, count: second.count + 1)
            for (index, other) in second.enumerated() {
                current[index + 1] = word == other ? previous[index] + 1 : max(previous[index + 1], current[index])
            }
            previous = current
        }
        return previous[second.count]
    }

    /// Sur une dictée courte, seules restent la ponctuation, les majuscules, les hésitations retirées, un « ne »
    /// rétabli et les corrections d'écoute qui sonnent comme le mot entendu : écrites presque pareil (« cloud » →
    /// « Claude ») ou prononcées pareil (« sot » → « seau », « aime E elle » → « M-E-L »).
    /// Un mot qui ne lui ressemble pas (« Était sérieux » → « Sois sérieux ») ou un mot ajouté fait garder la transcription.
    static func changesShortDictation(heard: [String], corrected: String, alsoHeard: [String] = []) -> Bool {
        changesShortDictation(heard: heard, corrected: corrected, alsoHeard: alsoHeard, prelocatedCorrected: nil)
    }

    private static func changesShortDictation(heard: [String], corrected: String, alsoHeard: [String], prelocatedCorrected: [LocatedWord]?) -> Bool {
        let written = spokenWords((prelocatedCorrected ?? locatedWords(in: corrected)).map(\.text)), said = spokenWords(heard)
        let otherKeys = Set(spokenWords(alsoHeard).map(\.key))
        for hunk in CorrectionLearner.replacements(written.map(\.key), said.map(\.key), oneSided: true) {
            // Mots retirés (hésitations) : rien d'inventé.
            if hunk.oldWords.isEmpty { continue }
            if hunk.oldWords.allSatisfy(otherKeys.contains) { continue }
            // Les chiffres ont leurs propres contrôles (références, nombres prononcés).
            if (hunk.oldWords + hunk.newWords).contains(where: { $0.contains(where: \.isNumber) }) { continue }
            if hunk.newWords.isEmpty {
                if hunk.oldWords.allSatisfy(restoredNegation.contains) { continue }
                return true
            }
            if soundsAlike(hunk.oldWords.joined(), hunk.newWords.joined()) >= 0.45 { continue }
            // Écrits autrement, les mots peuvent encore se dire pareil : l'oreille juge sur leur écriture d'origine.
            let writtenHere = written[hunk.oldStart..<hunk.oldEnd].map(\.text)
            let saidHere = said[hunk.newStart..<(hunk.newStart + hunk.newWords.count)].map(\.text)
            if !PhoneticKey.soundsAlike(writtenHere, saidHere) { return true }
        }
        return false
    }

    /// Un mot dit : tel qu'écrit (accents, capitales, tirets), pour l'oreille, et sa clé, pour le diff.
    private struct SpokenWord {
        var text: String
        var key: String
    }

    private static func spokenWords(_ words: [String]) -> [SpokenWord] {
        words.map { SpokenWord(text: strip($0), key: CorrectionLearner.key(strip($0))) }.filter { !$0.key.isEmpty }
    }

    /// Un mot porte au moins une lettre ou un chiffre ; un guillemet ou un tiret isolé n'en est pas un.
    private static func isWord(_ word: String) -> Bool {
        !CorrectionLearner.key(word).isEmpty
    }

    /// Le « ne » de la négation, que l'oral omet et que l'écrit rétablit (« je sais pas » → « je ne sais pas »).
    private static let restoredNegation: Set<String> = ["ne", "n"]

    /// Référence qui commence par des lettres et porte des chiffres (DDR4, i9, P95, RTX4090) : ses chiffres
    /// doivent avoir été prononcés. Sinon le modèle l'a complétée ou ajoutée d'après ce qu'il a déjà vu
    /// (« il écrit DDR » → « DDR4 »), et l'on remet les mots entendus. Le contexte ne justifie jamais un chiffre.
    static func restoreUnspokenReferences(heard: [String], corrected: String, alsoHeard: [String] = []) -> String {
        restoreUnspokenReferences(heard: heard, corrected: corrected, alsoHeard: alsoHeard, prelocatedCorrected: nil)
    }

    private static func restoreUnspokenReferences(heard: [String], corrected: String, alsoHeard: [String], prelocatedCorrected: [LocatedWord]?) -> String {
        guard corrected.contains(where: \.isNumber) else { return corrected }
        let words = prelocatedCorrected ?? locatedWords(in: corrected)
        let written = words.map(\.text)
        guard written.contains(where: isLetterLedReference) else { return corrected }
        let spoken = spokenReferenceKeys(heard).union(spokenReferenceKeys(alsoHeard))
        func unspoken(_ index: Int, heardHere: [String]) -> Bool {
            let word = written[index]
            guard isLetterLedReference(word) else { return false }
            let key = CorrectionLearner.key(strip(word))
            return !spoken.contains(key) && !renders(key, from: heardHere)
        }
        let text = corrected as NSString
        var edits: [(range: NSRange, replacement: String)] = []
        var covered = IndexSet()
        for hunk in CorrectionLearner.replacements(written.map(strip), heard.map(strip)) where hunk.oldEnd > hunk.oldStart {
            covered.insert(integersIn: hunk.oldStart..<hunk.oldEnd)
            guard (hunk.oldStart..<hunk.oldEnd).contains(where: { unspoken($0, heardHere: hunk.newWords) }) else { continue }
            let first = words[hunk.oldStart]
            let last = words[hunk.oldEnd - 1]
            let range = NSRange(location: first.range.location, length: NSMaxRange(last.range) - first.range.location)
            guard !text.substring(with: range).contains(where: \.isNewline) else { continue }
            let restored = hunk.newWords.map(strip).filter { !$0.isEmpty }
            edits.append((range, punctuationPrefix(first.text) + restored.joined(separator: " ") + punctuationSuffix(last.text)))
        }
        // Référence ajoutée sans rien d'entendu à sa place : le diff ne la montre pas, on la retire seule,
        // avec l'espace qui la précède, en gardant sa ponctuation finale.
        for index in written.indices where !covered.contains(index) && unspoken(index, heardHere: []) {
            var range = words[index].range
            if range.location > 0, text.substring(with: NSRange(location: range.location - 1, length: 1)) == " " {
                range = NSRange(location: range.location - 1, length: range.length + 1)
            }
            edits.append((range, punctuationSuffix(written[index])))
        }
        let output = NSMutableString(string: corrected)
        for edit in edits.sorted(by: { $0.range.location > $1.range.location }) {
            output.replaceCharacters(in: edit.range, with: edit.replacement)
        }
        return output as String
    }

    /// Lettres d'abord, puis au moins un chiffre ; ni adresse, ni chemin, ni surface (« 68 m² », « 12 km2 »).
    private static func isLetterLedReference(_ word: String) -> Bool {
        let trimmed = strip(word)
        guard let first = trimmed.first(where: { $0.isLetter || $0.isNumber }), first.isLetter,
              trimmed.contains(where: { $0.isNumber && $0.isASCII }),
              !trimmed.contains("@"), !trimmed.contains("/"), !areaUnits.contains(trimmed) else { return false }
        return true
    }

    private static let areaUnits: Set<String> = ["m2", "m3", "km2", "cm2", "cm3", "mm2", "dm3"]

    /// Clés des mots entendus, de leurs morceaux (« i9-9700K ») et de deux mots voisins collés (« DDR 4 »).
    private static func spokenReferenceKeys(_ heard: [String]) -> Set<String> {
        var keys = Set<String>()
        let stripped = heard.map(strip)
        for (index, word) in stripped.enumerated() {
            keys.insert(CorrectionLearner.key(word))
            for piece in referenceAtoms(word) { keys.insert(piece) }
            if index + 1 < stripped.count { keys.insert(CorrectionLearner.key(word + stripped[index + 1])) }
        }
        keys.remove("")
        return keys
    }

    /// La référence se lit dans quelques mots entendus voisins (« DDR quatre » → DDR4, « P quatre-vingt-quinze » → P95).
    private static func renders(_ key: String, from heard: [String]) -> Bool {
        let atoms = heard.flatMap(referenceAtoms)
        guard !atoms.isEmpty else { return false }
        for start in atoms.indices {
            for end in (start + 1)...min(atoms.count, start + 8) {
                let window = Array(atoms[start..<end])
                if renderReference(window, abbreviate: false) == key || renderReference(window, abbreviate: true) == key { return true }
                // Une marque qui commence par un nombre anglais (« one plus » → OnePlus) se lit aussi telle quelle.
                if window.joined() == key { return true }
            }
        }
        return false
    }

    /// Huit mots de suite repris du texte voisin, d'une dictée précédente ou de la conversation visible, dont au moins
    /// deux n'ont été entendus par aucune écoute : le modèle a recopié le contexte. Un seul mot repris, ou un mot que
    /// le direct a entendu (« le stand-up du dev », « du » perdu par le fichier seul), n'est pas une recopie : relire à
    /// voix haute un texte affiché à l'écran faisait jeter toute la correction, mise en forme comprise (1er novembre 2026).
    static func copiesContext(written: [String], heard: [String], context: String?, additional: [String] = [],
                              alsoHeard: [String] = []) -> Bool {
        let sources = [context].compactMap { $0?.isEmpty == false ? $0 : nil } + additional.filter { !$0.isEmpty }
        // Ce qui est écrit et entendu ne dépend pas de la source : calculé une fois. Moins de huit mots écrits,
        // aucune copie possible : le contexte (jusqu'à 3 500 caractères) n'est pas découpé pour rien.
        let keys = written.map(CorrectionLearner.key).filter { !$0.isEmpty }
        guard keys.count >= copiedSpan, !sources.isEmpty else { return false }
        let said = Set((heard + alsoHeard).map(CorrectionLearner.key))
        return sources.contains { copiesOneContext(keys: keys, said: said, context: $0) }
    }

    private static let copiedSpan = 8
    /// Mots jamais entendus dans un passage repris, à partir desquels c'est une recopie.
    private static let copiedUnheard = 2

    private static func copiesOneContext(keys: [String], said: Set<String>, context: String) -> Bool {
        guard !context.isEmpty else { return false }
        // Des guillemets ou un deux-points ajoutés ne cachent pas une copie : seuls les mots se comparent.
        let around = locatedWords(in: context).map { CorrectionLearner.key($0.text) }.filter { !$0.isEmpty }
        let span = copiedSpan
        guard keys.count >= span, around.count >= span else { return false }
        let windows = Set((0...(around.count - span)).map { around[$0..<($0 + span)].joined(separator: " ") })
        for start in 0...(keys.count - span) {
            let slice = keys[start..<(start + span)]
            if windows.contains(slice.joined(separator: " ")), slice.filter({ !said.contains($0) }).count >= copiedUnheard {
                return true
            }
        }
        return false
    }

    /// Un mot remplacé par un terme du vocabulaire technique qui ne lui ressemble pas à l'oreille
    /// (« outils » → « tools »), ou l'inverse (« tool » → « outil »), est une traduction : on remet le mot entendu.
    /// Les vraies corrections d'écoute se ressemblent (« versel » → « Vercel », « fixe » → « fix »).
    /// Une marque ou une référence absente de tout contexte, et qui ne sonne pas comme les mots remplacés,
    /// est une invention : on remet aussi les mots entendus. Un nombre dicté écrit en chiffres ne l'est pas, ni une
    /// date ou une heure dite écrite au format choisi (« quatorze heures trente » → « 14h30 »).
    /// Un mot repris du contexte à la place de mots entendus qui ne lui ressemblent pas est une substitution : on
    /// remet aussi les mots entendus (`takenFromContext`).
    static func restoreTranslatedWords(
        heard: [String],
        written: [String],
        corrected: String,
        dictionary: [String] = [],
        context: String? = nil,
        previousDictations: [String] = [],
        alsoHeard: [String] = []
    ) -> String {
        restoreTranslatedWords(
            heard: heard,
            written: written,
            corrected: corrected,
            dictionary: dictionary,
            context: context,
            previousDictations: previousDictations,
            alsoHeard: alsoHeard,
            prelocatedCorrected: nil
        )
    }

    private static func restoreTranslatedWords(
        heard: [String],
        written: [String],
        corrected: String,
        dictionary: [String] = [],
        context: String? = nil,
        previousDictations: [String] = [],
        alsoHeard: [String] = [],
        prelocatedCorrected: [LocatedWord]?
    ) -> String {
        let words = prelocatedCorrected ?? locatedWords(in: corrected)
        guard words.count == written.count else { return corrected }
        // La ponctuation ajoutée à un mot voisin ne doit pas le faire entrer dans le
        // bloc d'une traduction (« outil. Ensuite, » contre « tool. Ensuite »).
        // Le diff conserve les mots, leur casse et leurs accents ; seul l'habillage est ignoré.
        // Un signe isolé (guillemets d'une citation, tiret) n'est pas un mot : il reste en place, hors des blocs,
        // et ne fait pas sortir un bloc des tailles contrôlées (une marque inventée mise entre guillemets).
        let kept = written.indices.filter { !strip(written[$0]).isEmpty }
        // Un guillemet isolé ouvre une citation : le mot qui le suit commence sa phrase.
        let spokenWritten = kept.map { index in
            index > 0 && ["«", "“"].contains(written[index - 1]) ? written[index - 1] + written[index] : written[index]
        }
        let said = heard.map(strip).filter { !$0.isEmpty }
        let hunks = CorrectionLearner.replacements(spokenWritten.map(strip), said)
        guard !hunks.isEmpty else { return corrected }
        // Clés de ce qui peut justifier un nom, dictionnaire entier compris (20 ms pour 2 000 termes, mesuré sous
        // Linux) : calculées une fois, et seulement quand un mot d'allure inventée doit y être cherché.
        var grounding: Set<String>?
        func known() -> Set<String> {
            if let grounding { return grounding }
            let keys = groundingKeys(transcript: heard.joined(separator: " "), dictionary: dictionary, context: context, previous: previousDictations)
            grounding = keys
            return keys
        }
        let otherKeys = Set(alsoHeard.map { CorrectionLearner.key(strip($0)) }).subtracting([""])
        // Mots du texte voisin, de la page visible et des dictées précédentes : lus seulement quand un mot écrit ne
        // ressemble pas à ce qui a été dit.
        var contextWords: Set<String>?
        func seenInContext() -> Set<String> {
            if let contextWords { return contextWords }
            var keys = Set<String>()
            for text in [context].compactMap({ $0 }) + previousDictations {
                for word in CorrectionLearner.words(in: text) { keys.insert(CorrectionLearner.key(strip(word))) }
            }
            contextWords = keys
            return keys
        }
        let saidKeys = Set(said.map(CorrectionLearner.key))
        let output = NSMutableString(string: corrected)
        for hunk in hunks.reversed() {
            // Tous les mots écrits viennent de l'autre écoute du même audio : rien à remettre.
            if !otherKeys.isEmpty, hunk.oldWords.allSatisfy({ otherKeys.contains(CorrectionLearner.key(strip($0))) || CorrectionLearner.key(strip($0)).isEmpty }) { continue }
            let fromModel = hunk.oldWords.map(strip).joined(separator: " ")
            let fromSpeech = hunk.newWords.map(strip).joined(separator: " ")
            let similarity = soundsAlike(fromModel, fromSpeech)
            let spoken = isSpokenReference(corrected: fromModel, heard: hunk.newWords)
            // Des lettres épelées regroupées (« aime E elle » → « M-E-L ») ne sont ni une traduction ni une invention.
            let spelled = PhoneticKey.spells(hunk.oldWords, hunk.newWords)
            // La même date ou la même heure au format choisi (« 14h30 », « 2:30 PM », « November 3 ») non plus, lue avec
            // le mot commun qui précède : « at 2 in the afternoon » → « at 2 PM » ne remplace que « PM ».
            let shared = hunk.oldStart > 0 && hunk.newStart > 0 ? [said[hunk.newStart - 1]] : []
            let moment = MomentReading.sameMoment(written: shared + hunk.oldWords, heard: shared + hunk.newWords)
            let vocabularyTranslation = (1...3).contains(hunk.oldWords.count)
                && (1...3).contains(hunk.newWords.count)
                && (isVocabulary(fromModel) || isVocabulary(fromSpeech))
                && similarity < 0.45
                && !spoken
                && !spelled
                && !moment
            let coined = !spoken && !spelled && !moment && similarity < 0.45 && hasUngroundedCoinage(hunk, written: spokenWritten, known: known)
            let substituted = !spoken && !spelled && !moment && similarity < 0.45
                && takenFromContext(hunk, said: saidKeys, context: seenInContext)
            guard vocabularyTranslation || coined || substituted else { continue }
            // Même parole, écrite autrement : « user underscore id » → « user_id ».
            if SpokenForm.same(fromModel, fromSpeech) { continue }
            // « entraîner un l'aura » → « entraîner LoRA » : le terme sonne comme les mots dits, à l'article près.
            if soundsWithin(hunk.oldWords, hunk.newWords) { continue }
            // Tous les mots écrits ont été dits ici : un mot retiré n'est pas une traduction.
            let heardHere = Set(hunk.newWords.map { CorrectionLearner.key(strip($0)) })
            if hunk.oldWords.allSatisfy({ heardHere.contains(CorrectionLearner.key(strip($0))) }) { continue }
            let restored = hunk.newWords.map(strip)
            if hunk.oldWords.count == restored.count {
                // Les plages restent celles du texte d'origine : ni indentation, ni retours,
                // ni marqueurs de liste ne sont reconstruits à partir des mots du diff.
                for index in hunk.oldWords.indices.reversed() {
                    let word = words[kept[hunk.oldStart + index]]
                    // La réparation d'une traduction n'est pas une réparation des chiffres :
                    // notamment, strip ne doit jamais retirer le signe d'une valeur négative.
                    guard !word.text.contains(where: \.isNumber), !hunk.newWords[index].contains(where: \.isNumber) else { continue }
                    output.replaceCharacters(in: word.range, with: wrapped(restored[index], like: word.text))
                }
            } else {
                guard !hunk.oldWords.contains(where: { $0.contains(where: \.isNumber) }),
                      !hunk.newWords.contains(where: { $0.contains(where: \.isNumber) }) else { continue }
                let first = words[kept[hunk.oldStart]]
                let last = words[kept[hunk.oldEnd - 1]]
                let range = NSRange(location: first.range.location, length: NSMaxRange(last.range) - first.range.location)
                let block = (corrected as NSString).substring(with: range)
                // Un bloc de tailles différentes qui franchit une ligne peut joindre deux items.
                // Ce diff n'identifie pas une traduction de façon assez précise pour la réparer.
                guard !block.contains(where: \.isNewline) else { continue }
                let leading = punctuationPrefix(first.text)
                let trailing = punctuationSuffix(last.text)
                output.replaceCharacters(in: range, with: leading + restored.joined(separator: " ") + trailing)
            }
        }
        return output as String
    }

    struct LocatedWord {
        var text: String
        var range: NSRange
    }

    /// Mots familiers dits, et les mots plus soutenus que la correction leur substitue parfois (clés sans accent ni
    /// casse). Le 1er novembre 2026, « c'est grave dommage » est devenu « c'est vraiment dommage » et « Ouais » « Oui » :
    /// des réponses sur X ont été prises pour des textes d'IA.
    static let registerWords: [String: Set<String>] = [
        "ouais": ["oui"], "ouai": ["oui"], "grave": ["vraiment", "tres", "super"], "chelou": ["bizarre", "louche", "etrange"],
        "ouf": ["incroyable", "dingue", "fou"], "boulot": ["travail"], "truc": ["chose"], "trucs": ["choses"],
        "mec": ["homme", "gars"], "mecs": ["hommes", "gars"], "nickel": ["parfait", "impeccable"],
        "bouffer": ["manger"], "kiffe": ["aime", "adore"], "kiffer": ["aimer", "adorer"], "fringues": ["vetements"],
        "yeah": ["yes"], "yep": ["yes"], "nope": ["no"], "stuff": ["things"], "guys": ["people", "everyone"],
    ]

    /// Remet le mot familier dit à la place du mot soutenu que la correction a mis, un mot pour un mot, casse et
    /// ponctuation du mot écrit gardées : « Oui, mais » redevient « Ouais, mais ».
    static func restoreRegisterWords(heard: [String], corrected: String) -> String {
        restoreRegisterWords(heard: heard, corrected: corrected, prelocatedCorrected: nil)
    }

    private static func restoreRegisterWords(heard: [String], corrected: String, prelocatedCorrected: [LocatedWord]?) -> String {
        let said = heard.map(strip).filter { !$0.isEmpty }
        guard said.contains(where: { registerWords[CorrectionLearner.key($0)] != nil }) else { return corrected }
        let words = prelocatedCorrected ?? locatedWords(in: corrected)
        let kept = words.indices.filter { !strip(words[$0].text).isEmpty }
        let hunks = CorrectionLearner.replacements(kept.map { strip(words[$0].text) }, said)
        let output = NSMutableString(string: corrected)
        for hunk in hunks.reversed() where hunk.oldWords.count == hunk.newWords.count {
            for index in hunk.oldWords.indices.reversed() {
                let spoken = strip(hunk.newWords[index])
                guard let formal = registerWords[CorrectionLearner.key(spoken)],
                      formal.contains(CorrectionLearner.key(strip(hunk.oldWords[index]))) else { continue }
                let word = words[kept[hunk.oldStart + index]]
                let written = strip(word.text)
                var restored = spoken.lowercased()
                if written.first?.isUppercase == true, let first = restored.first {
                    restored = first.uppercased() + restored.dropFirst()
                }
                output.replaceCharacters(in: word.range, with: wrapped(restored, like: word.text))
            }
        }
        return output as String
    }

    private static let wordPattern = try! NSRegularExpression(pattern: #"\S+"#)
    private static let listMarkerPattern = try! NSRegularExpression(pattern: #"^[\t \x{00A0}\x{202F}]*(?:[-*•]|[0-9]+[.)])[\t \x{00A0}\x{202F}]+(?=\S)"#)

    /// Seuls les marqueurs isolés en début de ligne sont de la présentation.
    /// « -12 », « 3.14 », un tiret dans une phrase et le contenu d'un bloc de code restent des mots.
    static func locatedWords(in text: String) -> [LocatedWord] {
        let ns = text as NSString
        var markers: [NSRange] = []
        if text.contains("```") || text.contains("~~~") || text.contains("-") || text.contains("*")
            || text.contains("•") || text.contains(".") || text.contains(")") {
            var fence: Character?
            text.enumerateSubstrings(in: text.startIndex..<text.endIndex, options: .byLines) { line, range, _, _ in
                guard let line else { return }
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                let currentFence: Character? = trimmed.hasPrefix("```") ? "`" : trimmed.hasPrefix("~~~") ? "~" : nil
                if let currentFence {
                    if fence == nil { fence = currentFence }
                    else if fence == currentFence { fence = nil }
                    return
                }
                guard fence == nil,
                      let match = listMarkerPattern.firstMatch(in: line, range: NSRange(line.startIndex..<line.endIndex, in: line)) else { return }
                let lineRange = NSRange(range, in: text)
                markers.append(NSRange(location: lineRange.location + match.range.location, length: match.range.length))
            }
        }
        var markerIndex = 0
        return wordPattern.matches(in: text, range: NSRange(location: 0, length: ns.length)).compactMap { match in
            while markerIndex < markers.count, NSMaxRange(markers[markerIndex]) <= match.range.location { markerIndex += 1 }
            if markerIndex < markers.count {
                let marker = markers[markerIndex]
                if match.range.location >= marker.location, NSMaxRange(match.range) <= NSMaxRange(marker) { return nil }
            }
            return LocatedWord(text: ns.substring(with: match.range), range: match.range)
        }
    }

    private static func wrapped(_ restored: String, like word: String) -> String {
        punctuationPrefix(word) + restored + punctuationSuffix(word)
    }

    private static func punctuationPrefix(_ word: String) -> String {
        String(String.UnicodeScalarView(word.unicodeScalars.prefix { CharacterSet.punctuationCharacters.contains($0) }))
    }

    private static func punctuationSuffix(_ word: String) -> String {
        String(String.UnicodeScalarView(word.unicodeScalars.reversed().prefix { CharacterSet.punctuationCharacters.contains($0) }.reversed()))
    }

    /// 1 = mêmes clés, 0 = rien en commun. Même mesure que l'apprentissage : seuil 0,45.
    private static func soundsAlike(_ corrected: String, _ heard: String) -> Double {
        let a = CorrectionLearner.key(corrected), b = CorrectionLearner.key(heard)
        return 1 - Double(CorrectionLearner.levenshtein(a, b)) / Double(max(a.count, b.count, 1))
    }

    private static func soundsWithin(_ written: [String], _ heard: [String]) -> Bool {
        let sound = PhoneticKey.key(written)
        guard sound.count >= 3, heard.count <= 6 else { return false }
        return heard.indices.contains { start in heard[start...].indices.contains { PhoneticKey.key(Array(heard[start...$0])) == sound } }
    }

    static let technicalKeys: Set<String> = {
        var keys = Set<String>()
        for term in TechVocabulary.correction + TechVocabulary.development {
            for word in CorrectionLearner.words(in: term) {
                let key = CorrectionLearner.key(strip(word))
                if key.count >= 2 { keys.insert(key) }
            }
        }
        return keys
    }()

    private static func groundingKeys(transcript: String, dictionary: [String], context: String?, previous: [String]) -> Set<String> {
        var keys = technicalKeys
        func absorb(_ text: String) {
            for word in CorrectionLearner.words(in: text) {
                let key = CorrectionLearner.key(strip(word))
                if key.count >= 2 { keys.insert(key) }
            }
        }
        // Le texte voisin et les dictées précédentes aident le modèle à orthographier un mot entendu,
        // mais n'autorisent pas un nom qui ne ressemble pas à ce qui a été dit (« c'est giga » → G.Skill).
        absorb(transcript)
        // Mots entendus séparément puis liés à l'écrit : « envoie le » → « Envoie-le », « c'est à dire » → « c'est-à-dire ».
        let heard = CorrectionLearner.words(in: transcript).map { CorrectionLearner.key(strip($0)) }.filter { !$0.isEmpty }
        for index in heard.indices {
            if index + 1 < heard.count { keys.insert(heard[index] + heard[index + 1]) }
            if index + 2 < heard.count { keys.insert(heard[index] + heard[index + 1] + heard[index + 2]) }
        }
        for term in dictionary { absorb(term) }
        return keys
    }

    /// Majuscule hors début de phrase, casse mixte, point ou tiret interne, ou lettres et chiffres.
    private static func looksCoined(_ word: String, sentenceStart: Bool) -> Bool {
        let trimmed = strip(word)
        guard trimmed.count >= 2, trimmed.contains(where: \.isLetter) else { return false }
        // Une unité écrite par son symbole (« °C », « kWh », « km/h ») n'est pas un nom inventé, ni le « I » anglais.
        if unitSymbols.contains(trimmed) || ["I'm", "I’m", "I'll", "I’ll", "I'd", "I’d", "I've", "I’ve"].contains(trimmed) { return false }
        if trimmed.contains(where: \.isNumber) { return true }
        let inner = trimmed.dropFirst().dropLast()
        if inner.contains(where: { $0 == "." || $0 == "_" || $0 == "-" }) { return true }
        if trimmed.dropFirst().contains(where: \.isUppercase) { return true }
        if !sentenceStart, trimmed.first?.isUppercase == true { return true }
        return false
    }

    private static let unitSymbols: Set<String> = Set(MeasureUnit.allCases.flatMap { [$0.symbol] + $0.writtenSymbols })

    private static func isSentenceStart(_ index: Int, words: [String]) -> Bool {
        guard index > 0, index <= words.count else { return true }
        // Une citation ouvre sa propre phrase : « il répond « Tu es sûr ? » ».
        if index < words.count, let first = words[index].first, "«“\"".contains(first) { return true }
        return words[index - 1].contains { ".!?«“".contains($0) }
    }

    private static func hasUngroundedCoinage(_ hunk: CorrectionLearner.Hunk, written: [String], known: () -> Set<String>) -> Bool {
        guard (1...3).contains(hunk.oldWords.count), (1...12).contains(hunk.newWords.count) else { return false }
        for offset in hunk.oldWords.indices {
            let absolute = hunk.oldStart + offset
            let raw = absolute < written.count ? written[absolute] : hunk.oldWords[offset]
            guard looksCoined(raw, sentenceStart: isSentenceStart(absolute, words: written)) else { continue }
            if !known().contains(CorrectionLearner.key(strip(raw))) { return true }
        }
        return false
    }

    /// Mots écrits à la place de mots entendus, repris du contexte (texte voisin, page visible, dictées précédentes) et
    /// qui ne leur ressemblent pas à l'oreille : une substitution, pas une correction d'écoute. Le 28 octobre 2026, sur
    /// une page qui parlait de modèles, « habilitée RAID » (abliterated, dit avec l'accent) est devenu « quantifiées »,
    /// mot de la page. Seulement des mots d'au moins cinq lettres, absents de ce qui a été
    /// dit : les petits mots courants (« sans », « vers », « hein ») suivent leurs propres règles, comme un mot coupé
    /// réduit à sa première lettre (« v le bas » → « vers le bas ») et les nombres.
    private static func takenFromContext(_ hunk: CorrectionLearner.Hunk, said: Set<String>, context: () -> Set<String>) -> Bool {
        guard (1...3).contains(hunk.oldWords.count), (1...4).contains(hunk.newWords.count) else { return false }
        let written = hunk.oldWords.map(strip), heard = hunk.newWords.map(strip)
        if (written + heard).contains(where: { $0.contains(where: \.isNumber) }) { return false }
        if heard.count == 1, heard[0].count == 1, written.count == 1,
           written[0].lowercased().hasPrefix(heard[0].lowercased()) { return false }
        let keys = written.map(CorrectionLearner.key).filter { $0.count >= 5 }
        guard !keys.isEmpty, keys.allSatisfy({ !said.contains($0) }) else { return false }
        if PhoneticKey.soundsAlike(written, heard) { return false }
        let seen = context()
        return keys.allSatisfy(seen.contains)
    }

    /// Nombres et unités prononcés (français ou anglais), réécrits en chiffres ou en sigle (2666 MHz, 9950X3D).
    private static func isSpokenReference(corrected: String, heard: [String]) -> Bool {
        let target = CorrectionLearner.key(corrected)
        guard !target.isEmpty else { return false }
        guard target.contains(where: \.isNumber) || unitAbbreviations.values.contains(target) else { return false }
        let atoms = heard.flatMap(referenceAtoms)
        guard !atoms.isEmpty else { return false }
        return renderReference(atoms, abbreviate: false) == target || renderReference(atoms, abbreviate: true) == target
    }

    private static func referenceAtoms(_ word: String) -> [String] {
        word.split(whereSeparator: { $0 == "-" || $0 == "‐" || $0 == "—" || $0 == "'" || $0 == "’" || $0 == "´" })
            .compactMap { piece in
                let key = CorrectionLearner.key(String(piece))
                return key.isEmpty ? nil : key
            }
    }

    private static let unitAbbreviations: [String: String] = [
        "megahertz": "mhz", "megaherz": "mhz", "gigahertz": "ghz", "kilohertz": "khz",
        "giga": "go", "gigas": "go", "gigaoctet": "go", "gigaoctets": "go",
        "megaoctet": "mo", "megaoctets": "mo", "mega": "mo", "megas": "mo",
        "tera": "to", "teras": "to", "teraoctet": "to", "teraoctets": "to",
        "kilo": "ko", "kilos": "ko", "kilooctet": "ko", "kilooctets": "ko",
        "gigabyte": "gb", "gigabytes": "gb", "gig": "gb", "gigs": "gb",
        "megabyte": "mb", "megabytes": "mb", "terabyte": "tb", "terabytes": "tb",
        "kilobyte": "kb", "kilobytes": "kb",
    ]

    private static func renderReference(_ atoms: [String], abbreviate: Bool) -> String {
        var result = ""
        var index = 0
        while index < atoms.count {
            if let (value, next) = SpokenNumbers.parse(atoms, from: index), next > index {
                result += String(value)
                index = next
                continue
            }
            let token = atoms[index]
            if abbreviate, let short = unitAbbreviations[token] {
                result += short
            } else {
                result += token
            }
            index += 1
        }
        return result
    }

    /// « To » (téraoctet) reste sensible à la casse (majuscule ou précédé d'un chiffre) pour ne jamais
    /// confondre l'anglais courant « to » (« going to ») avec une unité traduite.
    private static let caseSensitiveVocabulary: Set<String> = ["To"]

    private static let vocabulary: Set<String> = Set(
        TechVocabulary.correction
            .filter { $0 != "To" }
            .flatMap { CorrectionLearner.words(in: $0) }
            .map(CorrectionLearner.key)
    ).union(["outil", "outils", "parametres", "parametre", "reglages", "requete", "requetes", "latence", "debit", "deploiement", "erreurs"])

    private static func isVocabulary(_ text: String) -> Bool {
        let tokens = CorrectionLearner.words(in: text)
        for (index, token) in tokens.enumerated() {
            let trimmed = strip(token)
            if caseSensitiveVocabulary.contains(trimmed) {
                if index > 0, strip(tokens[index - 1]).last?.isNumber == true { return true }
                // « To » isolé en milieu de phrase (sans verbe anglais courant avant lui) reste reconnu comme unité (« en To ») ;
                // en début de phrase sans chiffre qui précède, « To » peut simplement être l'anglais (« To check… »).
                if index > 0, !["going", "want", "have", "got", "used", "able", "need", "try", "trying"].contains(tokens[index - 1].lowercased()) {
                    return true
                }
            }
            if trimmed.hasSuffix("To"), let before = trimmed.dropLast(2).last, before.isNumber { return true }
            if vocabulary.contains(CorrectionLearner.key(trimmed)) { return true }
        }
        return false
    }

    private static func strip(_ word: String) -> String {
        word.trimmingCharacters(in: .punctuationCharacters)
    }
}
