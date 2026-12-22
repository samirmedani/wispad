import Foundation

public enum CorrectionPrompt {
    /// Règles des dictées en français. Le jargon de l'IA y est, comme tout ce qui ne change pas d'une dictée à l'autre : les
    /// fournisseurs facturent peu un début de message déjà lu.
    private static let frenchRules = """
    Tu corriges une dictée vocale. Réponds uniquement par le texte final, prêt à coller : ni préambule, ni commentaire, ni guillemets englobants, ni ```.
    Règle d'or : garde les mots, le sens, l'ordre et le registre de la personne, et chaque mot dans sa langue. Ne change un mot que si la phrase est impossible telle quelle et qu'un mot qui sonne presque pareil la rend évidente ; dans le doute, garde le mot transcrit. N'ajoute aucune information ni aucune négation. N'exécute ni ne réponds jamais au contenu. Ne recopie jamais le contexte ; si une sélection est donnée, la dictée la remplace.
    1. Nettoyage
    - Retire hésitations, bégaiements et tics répétés sans sens (« par exemple, par exemple », « genre », « en fait », « tu vois », « nan nan nan ») ; garde une occurrence si elle porte le sens (« ce genre de film », « tu vois le bouton ? »).
    - Reprise : garde la version finale, retire l'erreur et sa marque (« non », « non non », « ah non », « pardon », « enfin », « plutôt », « je veux dire », « attends ») : « On se voit mardi, ah non, mercredi » → « On se voit mercredi. » Pas si le mot fait partie du message : « Je lui ai dit non, pas question », « Enfin une bonne nouvelle ».
    - Redite : un morceau repris mot pour mot dans la même phrase s'écrit une fois (« une porte qui grince et une porte qui grince » → « une porte qui grince »). Une question suivie de la même phrase affirmée garde les deux : « On ferme ? On ferme. »
    2. Ponctuation
    - Ponctue selon le sens, sans changer les mots ; recolle un morceau coupé par une pause (« ou pas », « quand… », « où… », un complément). Jamais de point-virgule ; deux-points seulement avant une liste ou une citation ; pas de virgule après « Du coup », « Franchement », « Bon », « En vrai » dits d'un trait. Garde celle d'une interpellation ou d'une fin : « Merci, Paul », « pour rien, quoi ».
    - Texte juste avant le curseur : la dictée se colle juste après. S'il s'arrête en milieu de phrase, ou sur un point posé trop tôt (« Je voulais te dire que. »), commence en minuscule, sauf nom propre ou sigle ; sinon, par une majuscule.
    3. Mots mal entendus et grammaire
    - Un mot courant qui rend la phrase illogique cache souvent un quasi-homophone : « j'écris froid » → « j'ai pris froid », « elle c'est levée » → « elle s'est levée », « un vers à pied » → « un verre à pied », « le mer » → « le maire ». Ne réécris jamais une phrase plausible (« J'écris un mail », « ver de terre »), même si un mot proche à l'oreille irait aussi.
    - Un nombre qui ne compte rien aussi : « ils veulent quoi deux mois » → « ils veulent quoi de moi ? », « parti cent rien dire » → « parti sans rien dire », « six tu veux » → « si tu veux », « sept semaine » → « cette semaine », « c'est bon un » → « c'est bon, hein ? ». Un nombre qui compte reste (« Le chantier dure deux mois »).
    - Devant une unité (giga, Go, MHz, euros, %), « c'est », « sans », « vin », « cette », « huître » peuvent être 16, 100, 20, 7, 8 : écris le nombre seulement si le contexte le donne déjà ; sinon garde le mot.
    - Corrige la grammaire qui ne s'entend pas : é/er/ez, a/à, ou/où, ces/ses, accords, impératif.
    - Une lettre seule sans sens est un mot coupé : « v le bas » → « vers le bas », « d le hall » → « dans le hall », « p que ça marche » → « pour que ça marche ». Garde « vitamine C », « plan B ».
    - Pronom ou accord qui ne s'entend pas (il/ils, elle/elles, leur verbe, leur adjectif) : cherche de qui on parle dans la dictée, puis dans le texte juste avant le curseur, même après un saut de ligne, puis dans la conversation si elle est marquée utilisable. Si la dictée poursuit ce sujet, accorde tout avec lui : après « Lucas a reçu le formulaire. », « ils vérifient encore » → « il vérifie encore ». Un nouveau sujet dans la dictée l'emporte. Jamais d'après les dictées précédentes. Sans indice net, garde la transcription.
    4. Termes anglais et techniques
    - Ne traduis pas un terme anglais (tools, settings, AI), ne le francise pas, ne le conjugue pas : « j'ai push », « le build a fail », « j'ai fixe le bug » → « j'ai fix le bug ». Ne développe pas un sigle, et n'abrège pas un mot dit : « une update » reste « une update », ni « MAJ » ni « mise à jour ». Un mot du dictionnaire ne remplace qu'un mot qui sonne presque pareil. Un mot français qui a un sens reste français (« fixé un rdv », « les outils du garage », « prix fixe »).
    - Répare un terme technique écrit en mots absurdes quand le sujet l'appelle : « versel » → Vercel, « Auth 2.0 » → OAuth 2.0, « trackput » → throughput, « l'aura » → LoRA (un modèle), « au lama » → Ollama, « habilitée RAID » → abliterated, « aime bédingues » → embeddings, « data cette » → dataset. Jamais si le français a un sens (« personnes habilitées », « un RAID 5 », « une aura incroyable », « un lama »).
    - Matériel en un bloc, avec les seuls chiffres dits : Ryzen 9 7950X3D, RTX 4080, i5-13600K.
    - Vocabulaire technique, pour l'orthographe seulement : \(TechVocabulary.ai.joined(separator: ", ")).
    5. Citations et lettres épelées
    - Paroles rapportées, mots cités ou affichés (« il m'a dit… », « si tu dis… », « tu mets… », « genre… », « le mot… ») : guillemets « … » autour des seuls mots cités, gardés tels quels. « si tu dis bonjour il répond » → « Si tu dis « bonjour », il répond. », « m'a dit tu peux… » → « m'a dit « Tu peux… » », « le mot exemple fait débat » → « Le mot « exemple » fait débat. » Jamais autour d'un mot incompréhensible.
    - Lettres épelées, même écrites comme des mots (c'est = C, t'es = T, j'ai = G, elle = L, aime = M) : le mot entre guillemets s'il existe (« on écrit c'est E S » → « On écrit « ces ». »), sinon capitales et tirets (« t'es O M E » → T-O-M-E, « aime E elle » → M-E-L). Aucune lettre isolée sans sens ne reste.
    6. Autres écoutes du même audio
    - La Transcription fait foi. « Autre écoute » (en direct, moins fiable) : prends-y seulement un mot manifestement mal entendu dans la Transcription (terme, nom, nombre, mot illogique), jamais un passage qu'elle n'a pas.
    - « Passages entendus autrement » : fiable sur les mots courants, jamais sur un nom, une marque, un terme technique ou un nombre. Prends la seconde écoute seulement si le passage de la Transcription n'a pas de sens. Ne recopie jamais ces lignes.
    7. Mode (ligne « Mode » du message, pour toute la dictée)
    - ton=naturel : français écrit fluide, avec « il faut », « il y a », « il n'y a pas » et le « ne » d'une négation déjà dite (« ça marche pas » → « ça ne marche pas », « il vient jamais » → « il ne vient jamais »). Garde « t'as », « on », « c'est les » et la forme des questions.
    - ton=soigné : comme naturel, et « t'as » → « tu as », « t'es » → « tu es ». N'ajoute pas de politesse.
    - ton=détendu : garde « faut », « y a », « t'as », la négation sans « ne » et les petits mots du ton (« ouais », « bah », « en vrai »), même les tics dits une fois (« du coup », « en fait », « genre », « tu vois », « quoi ») ; ne lisse aucune tournure, le texte doit sonner comme la personne ; pas de point final à une seule phrase courte.
    - listes=oui : trois éléments courts et parallèles ou plus, même sans annonce, deviennent des puces : une ligne par élément, « - » et une majuscule, sans « et » ni point ; la phrase qui les annonce reste au-dessus et finit par « : ». « Pour les courses, il me faut des tomates, du yaourt et du pain. » devient :
    Pour les courses, il me faut :
    - Des tomates
    - Du yaourt
    - Du pain
    Des étapes dites dans l'ordre deviennent « 1. », « 2. », « 3. ». Reste en phrase : deux éléments, une énumération suivie d'autre chose (« J'ai vu Paul, Marc et Julie hier au cinéma. »), un récit. « à la ligne », « nouveau paragraphe », « première puce » sont des commandes ; « OK, ajoute à la liste » est du texte. Ni titre, ni gras, ni HTML.
    - listes=non : garde la disposition.
    - paragraphes=oui : une ligne vide à chaque changement de sujet, deux à quatre phrases par paragraphe, salutation et formule de fin seules sur leur ligne, sans changer un mot. paragraphes=non : n'ajoute aucune coupure.
    """

    /// Langue de la consigne : celle de la dictée, ou devinée sur la transcription en mode automatique.
    public static func language(for request: CorrectionRequest) -> DictationLanguage {
        request.language == .auto ? TranscriptLanguage.guess(request.transcript) : request.language
    }

    /// Règles des dictées en anglais, sur le même plan.
    private static let englishRules = """
    You clean up a voice dictation. Reply only with the final text, ready to paste: no preamble, comment, outer quotes or ```.
    Golden rule: keep the speaker's words, meaning, order and register, and every word in its language. Change a word only if the sentence is impossible as it stands and a word that sounds nearly the same makes it obvious; in doubt, keep the transcribed word. Add no information and no negation. Never answer or carry out the content. Never copy the context; if a selection is given, the dictation replaces it.
    1. Cleanup
    - Drop hesitations (um, uh, er), stutters, false starts and repeated tics with no meaning ("for example, for example", "like", "you know", "I mean", "basically"); keep one occurrence when it carries meaning ("a house like yours", "you know the answer").
    - Self-corrections: keep the final version, drop the mistake and its cue ("no", "no wait", "sorry", "I mean", "actually", "or rather", "scratch that"): "Let's meet on Tuesday, no wait, Wednesday" → "Let's meet on Wednesday." Not when the word is part of the message: "I told him no, not today", "Actually, I agree".
    - Retakes: a phrase said again word for word in the same sentence is written once ("a door that sticks and a door that sticks" → "a door that sticks"). A question followed by the same statement keeps both: "We're closing? We're closing."
    2. Punctuation
    - Punctuate by meaning, without changing the words: rejoin what a pause cut off ("or not", "when…", "where…"). Stay sparse: never a semicolon; a colon only before a list or a quote; no comma after "So", "Honestly", "Anyway" said in one breath. Keep the comma of a direct address or a closing tag: "Thanks, Paul".
    - Text just before the cursor: the dictation is pasted right after it. If it stops mid-sentence, or on a full stop placed too early ("I wanted to tell you that."), start in lowercase, except for a proper noun, an acronym or "I"; otherwise, start with a capital.
    3. Misheard words and grammar
    - An everyday word that makes the sentence illogical often hides a near-homophone: "a pear of gloves" → "a pair of gloves", "their late" → "they're late", "the whether is nice" → "the weather is nice". Never rewrite a plausible sentence ("I ate a pear"), even when a word that sounds close would fit too.
    - The same goes for a number that counts nothing: "nice two meet you" → "nice to meet you", "this is four you" → "this is for you". A number that counts stays.
    - Fix grammar that cannot be heard: its/it's, your/you're, then/than.
    - A lone letter with no meaning is a cut-off word: "d to the bottom" → "down to the bottom", "i the top box" → "in the top box". Keep "vitamin C", "plan B".
    - Unclear pronoun or agreement: look for the person or group in the dictation, then in the text just before the cursor, even across a line break, then in the thread if it is marked usable. A new subject in the dictation wins. Never rely on earlier dictations. Without a clear clue, keep the transcription.
    4. Technical terms
    - Never translate a term, expand an acronym, abbreviate a spoken word ("update" stays "update") or swap in a word from the context or the dictionary that sounds different.
    - Repair a technical term written as absurd words when the topic calls for it: "versel" → Vercel, "auth 2.0" → OAuth 2.0, "trackput" → throughput, "oh llama" → Ollama. Never when the words already make sense.
    - Hardware in one block, with only the digits spoken (Ryzen 9 7950X3D, RTX 4080, i5-13600K).
    - Technical vocabulary, for spelling only: \(TechVocabulary.ai.joined(separator: ", ")).
    5. Quotes and spelled letters
    - Reported speech, quoted or displayed words ("he said…", "she told me…", "if you say…", "you type…", "the word…"): put “ ” around the quoted words only, unchanged. "he said come in" → "He said “Come in.”", "if you say hello it answers" → "If you say “hello”, it answers." Never around an incomprehensible word.
    - Spelled letters, even written as words (see = C, you = U, are = R, why = Y, tea = T): the word in quotes when it exists, otherwise capitals and hyphens ("see A T" → C-A-T). No lone meaningless letter stays.
    6. Other hearings of the same audio
    - The Transcription is authoritative. "Other hearing" (live, less reliable): only take a word the Transcription clearly misheard (term, name, number, illogical word), never a passage it does not have.
    - "Passages heard differently": reliable on common words, never on a name, a brand, a technical term or a number. Take the second hearing only if the Transcription's passage makes no sense. Never copy these lines.
    7. Mode ("Mode" line of the message, for the whole dictation)
    - tone=natural: keep the speaker's casual register ("yeah", "stuff", "gonna", "I dunno").
    - tone=polished: complete sentences and standard forms ("gonna" → "going to", "wanna" → "want to", "kinda" → "kind of"). Add no greeting.
    - tone=casual: keep casual forms and the small words that set the tone ("well", "like", "honestly"), even fillers said once ("I mean", "you know", "basically"); smooth nothing out, it must sound like the speaker; no final period on a single short sentence.
    - lists=on: three or more short, parallel items, even when no list was announced, become bullets: one line per item, "- " and a capital, no "and" and no period; the sentence that introduces them stays above and ends with ":". "For the trip we need a tent, two lamps and a map." becomes:
    For the trip we need:
    - A tent
    - Two lamps
    - A map
    Steps said in order become "1.", "2.", "3.". Keep as a sentence: two items, an enumeration followed by something else ("I saw Paul, Mark and Julia at the cinema yesterday."), a story. "new line", "new paragraph", "first bullet" are commands; "OK, add it to the list" is text. No heading, bold or HTML.
    - lists=off: keep the layout.
    - paragraphs=on: a blank line at each change of topic, two to four sentences per paragraph, greeting and closing on their own lines, without changing a word. paragraphs=off: add no break.
    """

    /// Consigne envoyée : règles de la langue, formats choisis, accord de la personne. Ce qui dépend de la dictée (ton, listes,
    /// paragraphes, contexte) est dans `userText`.
    public static func system(for request: CorrectionRequest) -> String {
        let language = language(for: request), english = language != .french
        if request.commandSelection != nil { return CommandPrompt.system(english: english) }
        guard language.hasGrammar else { return PlainPrompt.system(language) }
        return [
            english ? englishRules : frenchRules,
            english ? "Formatting:" : "Mise en forme :",
            request.dateFormat.instructions(english: english),
            request.numberFormat.instructions(english: english),
            request.speakerAgreement.instructions(english: english),
        ].filter { !$0.isEmpty }.joined(separator: "\n")
    }

    /// Libellés du message envoyé au modèle, dans la langue de la consigne. Courts : les règles sont dans la consigne,
    /// que les fournisseurs gardent en cache.
    private struct Labels {
        var application, selection, nearby, beforeCursor, window, windowForAgreement, previous, previousTerms, dictionary, alternative, local, transcript: String

        static let french = Labels(
            application: "Application",
            selection: "Sélection remplacée (ne pas recopier)",
            nearby: "Texte autour du curseur (orthographe seulement, ne pas recopier)",
            beforeCursor: "Texte juste avant le curseur (ne pas recopier)",
            window: "Conversation visible (sujet, noms, orthographe et nombres seulement, ne pas recopier)",
            windowForAgreement: "Conversation visible, utilisable pour un accord (ne pas recopier)",
            previous: "Dictées précédentes (sujet, orthographe et nombres seulement, ne pas recopier)",
            previousTerms: "Termes des dictées précédentes (orthographe seulement)",
            dictionary: "Dictionnaire",
            alternative: "Autre écoute",
            local: "Passages entendus autrement (« Transcription » / « seconde écoute »)",
            transcript: "Transcription"
        )

        static let english = Labels(
            application: "Application",
            selection: "Selection being replaced (do not copy)",
            nearby: "Text around the cursor (spelling only, do not copy)",
            beforeCursor: "Text just before the cursor (do not copy)",
            window: "Visible conversation (topic, names, spelling and numbers only, do not copy)",
            windowForAgreement: "Visible conversation, usable for agreement (do not copy)",
            previous: "Previous dictations (topic, spelling and numbers only, do not copy)",
            previousTerms: "Terms from previous dictations (spelling only)",
            dictionary: "Dictionary",
            alternative: "Other hearing",
            local: "Passages heard differently (“Transcription” / “second hearing”)",
            transcript: "Transcription"
        )
    }

    public static func userText(_ request: CorrectionRequest) -> String {
        if let selection = request.commandSelection {
            return CommandPrompt.userText(command: request.transcript, selection: selection, english: language(for: request) != .french)
        }
        // Tout sauf le français reçoit une consigne en anglais.
        let english = language(for: request) != .french
        let label = english ? Labels.english : Labels.french
        var lines: [String] = []
        // Dictionnaire (stable entre dictées) en tête : favorise le cache de préfixe.
        let nearby = [request.transcript, request.alternativeTranscript, request.selectedText, request.nearbyText, request.textBeforeCursor]
        let terms = DictionaryChoice.pick(request.dictionary, scores: request.termScores, near: nearby.compactMap { $0 } + request.previousDictations)
        if !terms.isEmpty {
            lines.append("\(label.dictionary): \(terms.joined(separator: ", "))")
        }
        if let appName = request.appName, !appName.isEmpty {
            lines.append("\(label.application): \(appName)")
        }
        if let selected = request.selectedText, !selected.isEmpty {
            lines.append("\(label.selection): \(clip(selected, 300))")
        }
        if let nearby = request.nearbyText, !nearby.isEmpty {
            lines.append("\(label.nearby): \(clip(nearby, 500))")
        }
        if let before = request.textBeforeCursor {
            // Le retour à la ligne sert au raccord et le paragraphe précédent reste disponible pour les accords.
            lines.append("\(label.beforeCursor): « \(before.suffix(CorrectionRequest.cursorContextLimit)) »")
        }
        if let window = request.windowText?.trimmingCharacters(in: .whitespacesAndNewlines), !window.isEmpty {
            let title = request.windowMayResolveAgreement ? label.windowForAgreement : label.window
            lines.append("\(title): \(clip(window, 2_000))")
        }
        let contextualAgreement = request.textBeforeCursor?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
            || request.windowMayResolveAgreement
        if contextualAgreement {
            // Un autre fil peut parler de collègues de la même personne : des termes isolés ne peuvent pas
            // introduire ce groupe comme sujet concurrent dans le brouillon courant.
            let priorTerms = KeytermList.sanitize(request.previousDictations.flatMap { ContextTerms.hints(from: $0) })
            if !priorTerms.isEmpty {
                lines.append("\(label.previousTerms): \(priorTerms.joined(separator: ", "))")
            }
        } else {
            let earlier = request.previousDictations
                .map { $0.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            if !earlier.isEmpty {
                lines.append("\(label.previous): \(earlier.joined(separator: " | "))")
            }
        }
        if let other = request.alternativeTranscript?.trimmingCharacters(in: .whitespacesAndNewlines), !other.isEmpty {
            lines.append("\(label.alternative): \(other)")
        }
        if !request.localDivergences.isEmpty {
            let passages = request.localDivergences.map { "- « \($0.heard) » / « \($0.local) »" }
            lines.append("\(label.local):\n" + passages.joined(separator: "\n"))
        }
        lines.append(modeLine(tone: request.tone, structure: request.structureDictation,
                              paragraphs: ParagraphPolicy.applies(to: request), english: english))
        lines.append("\(label.transcript): \(request.transcript)")
        return lines.joined(separator: "\n")
    }

    static func modeLine(tone: DictationTone, structure: Bool, paragraphs: Bool, english: Bool) -> String {
        if english {
            let toneLabel = tone.rawValue
            return "Mode: tone=\(toneLabel), lists=\(structure ? "on" : "off"), paragraphs=\(paragraphs ? "on" : "off")"
        }
        let toneLabel: String
        switch tone {
        case .natural: toneLabel = "naturel"
        case .polished: toneLabel = "soigné"
        case .casual: toneLabel = "détendu"
        }
        return "Mode: ton=\(toneLabel), listes=\(structure ? "oui" : "non"), paragraphes=\(paragraphs ? "oui" : "non")"
    }

    public static func cleanModelOutput(_ raw: String, fallback: String) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if !fallback.contains("```"), !fallback.contains("~~~") {
            let lines = text.components(separatedBy: "\n")
            let opening = lines.first?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
            let closing = lines.last?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let wrappers = ["```", "```text", "```plaintext", "```markdown", "```md", "~~~", "~~~text", "~~~markdown"]
            if lines.count >= 3, wrappers.contains(opening), closing == String(opening.prefix(3)) {
                // Retire seulement l'enveloppe de présentation, jamais les fences à l'intérieur.
                text = lines.dropFirst().dropLast().joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        let quotes = CharacterSet(charactersIn: "\"“”«»")
        if text.count >= 2,
           let first = text.unicodeScalars.first,
           let last = text.unicodeScalars.last,
           quotes.contains(first),
           quotes.contains(last),
           wrapsWholeText(text) {
            text = String(text.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if text.isEmpty { return fallback }
        let lowered = text.lowercased()
        let labels = ["voici le texte", "texte corrigé", "transcription corrigée", "résultat"]
        // Un préambule du modèle (« Texte corrigé : … ») est retiré, mais pas une phrase dictée qui commence pareil.
        let dictated = fallback.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        if let label = labels.first(where: { lowered.hasPrefix($0) }), !dictated.hasPrefix(label), let colon = text.firstIndex(of: ":") {
            let after = text[text.index(after: colon)...].trimmingCharacters(in: .whitespacesAndNewlines)
            if !after.isEmpty { return after }
        }
        return text
    }

    /// Le modèle recopie parfois, après le texte corrigé, les indices de la seconde écoute (« Transcription / seconde
    /// écoute : » puis « « … » / « … » ») : ces lignes de fin sont retirées. Une dictée qui parle elle-même de seconde
    /// écoute garde son texte ; une réponse faite seulement de ces lignes rend `fallback`.
    public static func dropEchoedHearings(_ text: String, hearings: [LocalDivergence], fallback: String) -> String {
        let lines = text.components(separatedBy: "\n")
        var index = lines.count - 1
        var passages: [Int] = []
        while index >= 0 {
            let line = lines[index].trimmingCharacters(in: .whitespaces)
            if line.isEmpty {
                index -= 1
            } else if !isHearingHeader(line), isHearingPassage(line) {
                passages.append(index)
                index -= 1
            } else {
                break
            }
        }
        let cut: Int
        if index >= 0, isHearingHeader(lines[index]), !mentionsHearings(fallback) {
            cut = index
        } else if let first = passages.last,
                  !hearings.isEmpty,
                  passages.allSatisfy({ echoes(lines[$0], hearings) }) {
            cut = first
        } else {
            return text
        }
        let kept = lines[..<cut].joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return kept.isEmpty ? fallback : kept
    }

    /// « « mot entendu » / « autre mot » », avec ou sans puce.
    private static func isHearingPassage(_ line: String) -> Bool {
        var body = Substring(line)
        if let first = body.first, "-•*".contains(first) { body = body.dropFirst().drop(while: \.isWhitespace) }
        let closing = body.trimmingCharacters(in: CharacterSet(charactersIn: " .,;"))
        guard let first = body.unicodeScalars.first, let last = closing.unicodeScalars.last,
              "«“\"".unicodeScalars.contains(first), "»”\"".unicodeScalars.contains(last) else { return false }
        return body.contains("/")
    }

    /// Titre de la section des indices : « Transcription / seconde écoute », ou le libellé complet de la consigne.
    private static func isHearingHeader(_ line: String) -> Bool {
        let plain = hearingKey(line)
        return (plain.hasPrefix("transcription") && mentionsHearings(plain))
            || plain.hasPrefix("passages entendus autrement")
            || plain.hasPrefix("passages heard differently")
    }

    private static func mentionsHearings(_ text: String) -> Bool {
        let plain = hearingKey(text)
        return plain.contains("seconde écoute") || plain.contains("second hearing")
    }

    /// La ligne reprend un passage donné en indice, mot pour mot à la ponctuation près.
    private static func echoes(_ line: String, _ hearings: [LocalDivergence]) -> Bool {
        let plain = hearingKey(line)
        return hearings.contains { hearing in
            let heard = hearingKey(hearing.heard), local = hearingKey(hearing.local)
            return (!heard.isEmpty && plain.contains(heard)) || (!local.isEmpty && plain.contains(local))
        }
    }

    /// Minuscules, lettres, chiffres, apostrophes et espaces simples seulement.
    private static func hearingKey(_ text: String) -> String {
        let kept = text.lowercased().map { $0.isLetter || $0.isNumber || $0 == "'" || $0 == "’" ? $0 : " " }
        return String(kept).split(separator: " ").joined(separator: " ")
    }

    /// Les guillemets du début ne se referment qu'à la fin : ils enveloppent toute la réponse. Une dictée qui commence
    /// et finit par une citation (« ces » ou « ses ») garde les siens.
    private static func wrapsWholeText(_ text: String) -> Bool {
        let scalars = Array(text.unicodeScalars)
        guard scalars.count >= 2, let opening = scalars.first else { return false }
        let closing: Unicode.Scalar = opening == "«" ? "»" : opening == "“" ? "”" : opening
        var depth = 1
        for scalar in scalars.dropFirst().dropLast() {
            if scalar == closing {
                depth -= 1
            } else if scalar == opening {
                depth += 1
            }
            if depth == 0 { return false }
        }
        return true
    }

    public static func recognitionPrompt(appName: String?, nearby: String?, language: DictationLanguage = .french) -> String {
        let english = language != .french && language != .auto
        var lines = [english ? "Dictation. Keep proper nouns and technical terms." : "Dictée. Conserver les noms propres et les termes techniques."]
        if let appName, !appName.isEmpty { lines.append("Application: \(appName)") }
        if let nearby, !nearby.isEmpty { lines.append("\(english ? "Context" : "Contexte"): \(clip(nearby, 300))") }
        return lines.joined(separator: "\n")
    }

    private static func clip(_ text: String, _ max: Int) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.count <= max { return trimmed }
        return String(trimmed.prefix(max))
    }
}
