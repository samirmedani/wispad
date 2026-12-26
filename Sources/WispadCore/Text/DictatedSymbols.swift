import Foundation

/// Signes qui se disent par leur nom, hors ponctuation : « emoji cœur » → ❤️, « hashtag dictée » → « #dictée », « arobase
/// wispad » → « @wispad », « et cetera » → « etc. », « Martin trait d'union Leroy » → « Martin-Leroy ». Un signe dont on parle
/// (« ajoute un emoji cœur », « le hashtag du jour ») reste un mot.
enum DictatedSymbols {
    static func apply(_ text: String, english: Bool) -> String {
        guard text.range(of: #"(?i)[ée]moji|smiley|hashtag|arobase|cet?[eé]ra|cætera|trait d['’]union|esperluette|perluète|et commercial|ampersand"#, options: .regularExpression) != nil else { return text }
        var text = emojis(in: text, pattern: english ? englishEmoji : frenchEmoji, names: english ? englishNames : frenchNames)
        text = replace(etcetera, in: text) { groups in
            // Le point de l'abréviation sert aussi de point final.
            "etc." + (groups[1].isEmpty || groups[1] == "." ? "" : groups[1])
        }
        for (pattern, sign) in [(hashtag, "#"), (mention, "@")] {
            text = replace(pattern, in: text) { groups in
                isNamed(groups[1]) ? nil : groups[1] + groups[2] + sign + groups[3]
            }
        }
        text = replace(hyphen, in: text) { isNamed($0[1]) ? nil : $0[1] + "-" + $0[2] }
        return replace(ampersand, in: text) { _ in "&" }
    }

    /// « un emoji », « l'arobase » : la phrase parle du signe.
    private static func isNamed(_ before: String) -> Bool {
        let word = CorrectionLearner.key(before)
        return before.last.map { "'’".contains($0) } == true || SpokenText.determiners.contains(word) || ["touche", "signe", "symbole", "caractere", "mot", "key", "sign", "symbol", "character"].contains(word)
    }

    /// Chaque trouvaille devient ce que rend `rewrite` ; nil la laisse.
    private static func replace(_ pattern: NSRegularExpression, in text: String, _ rewrite: ([String]) -> String?) -> String {
        let source = text as NSString, output = NSMutableString(string: text)
        for match in pattern.matches(in: text, range: NSRange(location: 0, length: source.length)).reversed() {
            let groups = (0..<match.numberOfRanges).map { match.range(at: $0).location == NSNotFound ? "" : source.substring(with: match.range(at: $0)) }
            if let written = rewrite(groups) { output.replaceCharacters(in: match.range, with: written) }
        }
        return output as String
    }

    // MARK: Emojis

    private static func emojis(in text: String, pattern: NSRegularExpression, names: [String: String]) -> String {
        replace(pattern, in: text) { groups in
            // « Ajoute un emoji cœur », « the heart emoji » : on en parle.
            guard !isNamed(groups[1]), let emoji = names[fold(groups[2])] else { return nil }
            return groups[1] + (groups[1].isEmpty ? "" : " ") + emoji + groups[3].filter { !".,".contains($0) }
        }
    }

    private static func fold(_ name: String) -> String {
        name.lowercased().replacingOccurrences(of: "œ", with: "oe").folding(options: .diacriticInsensitive, locale: nil)
    }

    private static let frenchNames = table("""
        coeur ❤️|coeur rouge ❤️|coeur bleu 💙|coeur vert 💚|coeur jaune 💛|coeur orange 🧡|coeur violet 💜|coeur noir 🖤|coeur blanc 🤍|coeur rose 🩷|\
        coeur brise 💔|pouce 👍|pousse 👍|pouce en l'air 👍|pouce leve 👍|pouce en bas 👎|pouce baisse 👎|mort de rire 😂|rire 😂|qui rit 😂|qui pleure de rire 😂|\
        sourire 🙂|content 😊|heureux 😊|clin d'oeil 😉|triste 😢|qui pleure 😢|pleure 😢|en colere 😠|colere 😠|amoureux 😍|yeux coeur 😍|bisou 😘|\
        lunettes de soleil 😎|cool 😎|reflexion 🤔|qui reflechit 🤔|surpris 😮|choque 😱|gene 😅|sueur 😅|fatigue 😴|dodo 😴|clown 🤡|tete de mort 💀|crane 💀|\
        fete 🎉|confettis 🎉|gateau 🎂|cadeau 🎁|sapin 🎄|feu 🔥|flamme 🔥|fusee 🚀|etoile ⭐|etoiles ✨|paillettes ✨|soleil ☀️|lune 🌙|pluie 🌧️|neige ❄️|\
        cent 💯|100 💯|muscle 💪|bras 💪|applaudissements 👏|bravo 👏|mains jointes 🙏|main jointe 🙏|priere 🙏|merci 🙏|poignee de main 🤝|coucou 👋|salut 👋|main 👋|ok 👌|\
        yeux 👀|oeil 👁️|idee 💡|ampoule 💡|coche ✅|valide ✅|croix ❌|attention ⚠️|interdit ⛔|question ❓|fleche ➡️|telephone 📱|ordinateur 💻|micro 🎤|\
        musique 🎵|photo 📸|video 🎬|livre 📚|calendrier 📅|horloge ⏰|reveil ⏰|argent 💰|voiture 🚗|avion ✈️|maison 🏠|cafe ☕|biere 🍺|pizza 🍕|chat 🐱|\
        chien 🐶|trophee 🏆|couronne 👑|cible 🎯|cadenas 🔒|cle 🔑|poubelle 🗑️|robot 🤖|fantome 👻|france 🇫🇷|drapeau francais 🇫🇷
        """)
    private static let englishNames = table("""
        heart ❤️|red heart ❤️|broken heart 💔|thumbs up 👍|thumbs down 👎|laughing 😂|crying laughing 😂|joy 😂|smile 🙂|smiling 😊|happy 😊|wink 😉|sad 😢|\
        crying 😢|angry 😠|heart eyes 😍|kiss 😘|cool 😎|sunglasses 😎|thinking 🤔|surprised 😮|shocked 😱|sweat 😅|sleeping 😴|clown 🤡|skull 💀|party 🎉|\
        confetti 🎉|cake 🎂|gift 🎁|christmas tree 🎄|fire 🔥|rocket 🚀|star ⭐|sparkles ✨|sun ☀️|moon 🌙|rain 🌧️|snow ❄️|hundred 💯|muscle 💪|clap 👏|\
        clapping 👏|pray 🙏|praying hands 🙏|handshake 🤝|wave 👋|waving 👋|ok 👌|eyes 👀|light bulb 💡|check mark ✅|cross mark ❌|warning ⚠️|phone 📱|\
        laptop 💻|microphone 🎤|music 🎵|camera 📸|book 📚|calendar 📅|clock ⏰|money 💰|car 🚗|plane ✈️|house 🏠|coffee ☕|beer 🍺|pizza 🍕|cat 🐱|dog 🐶|\
        trophy 🏆|crown 👑|target 🎯|lock 🔒|key 🔑|robot 🤖|ghost 👻
        """)

    /// « coeur bleu 💙 » : le nom, une espace, l'emoji.
    private static func table(_ list: String) -> [String: String] {
        Dictionary(list.split(separator: "|").compactMap { entry in
            entry.lastIndex(of: " ").map { (String(entry[..<$0]), String(entry[entry.index(after: $0)...])) }
        }, uniquingKeysWith: { first, _ in first })
    }

    /// Les noms les plus longs d'abord ; les accents et « œ » de la transcription sont facultatifs.
    private static func alternation(_ names: [String: String]) -> String {
        let letters: [Character: String] = ["e": "[eéèêë]", "a": "[aàâ]", "u": "[uùû]", "i": "[iîï]", "o": "[oô]", "c": "[cç]", "'": "['’]", " ": "[ \\-]"]
        return names.keys.sorted { $0.count > $1.count }
            .map { $0.replacingOccurrences(of: "oe", with: "\u{1}").map { $0 == "\u{1}" ? "(?:œ|oe)" : letters[$0] ?? String($0) }.joined() }.joined(separator: "|")
    }

    private static func expression(_ pattern: String) -> NSRegularExpression { try! NSRegularExpression(pattern: pattern, options: .caseInsensitive) }
    private static let word = #"([\p{L}\p{N}]*(?:(?<=[\p{L}\p{N}])['’])?)"#
    private static let frenchEmoji = expression(#"(?<![\p{L}\p{N}])"# + word + #"[,.]?[ ]*\b(?:[ée]moji|smiley) (?:de |d['’]|du )?("# + alternation(frenchNames) + #")(?![\p{L}\p{N}])([.,]?)"#)
    private static let englishEmoji = expression(#"(?<![\p{L}\p{N}])"# + word + #"[,.]?[ ]*\b("# + alternation(englishNames) + #") emoji(?![\p{L}\p{N}])([.,]?)"#)

    // MARK: Autres signes

    private static let etcetera = expression(#"(?<![\p{L}\p{N}])(?:et[ \-]?c(?:e|é|æ|ae)t[eé]ra|ec?c[eé]t[eé]ra)(?![\p{L}\p{N}])([.,]?)"#)
    private static let hashtag = expression(#"(?<![\p{L}\p{N}])"# + word + #"([ ]?)(?<![\p{L}\p{N}])hashtag (?!(?:est|qui|du|de|et|a|is|and|for|ne|sur|pour|avec|support|supports|symbol|sign|key)\b)([\p{L}][\p{L}\p{N}_]*)"#)
    private static let mention = expression(#"(?<![\p{L}\p{N}])"# + word + #"([ ]?)(?<![\p{L}\p{N}])arobase (?!(?:est|qui|que|du|de|et|a|dans|au|en|sur|sous|devant|derrière|avant|après|pour|entre|ne|marche|manque|avec|sans|ou|comme|c|on|il|je|tu)\b)([\p{L}][\p{L}\p{N}_]*)"#)
    private static let hyphen = expression(#"(?<![\p{L}\p{N}])([\p{L}\p{N}]+) trait d['’]union ([\p{L}\p{N}]+)"#)
    /// « Dupont et commercial fils » : entre deux noms, jamais « technique et commercial ».
    private static let ampersand = try! NSRegularExpression(
        pattern: #"(?<=[\p{L}\p{N}] )(?:esperluette|perluète|ampersand|(?<=\p{Lu}[\p{L}]{1,20} )et commercial(?= (?:\p{Lu}|fils|co\b|associés)))(?= [\p{L}\p{N}])"#)
}
