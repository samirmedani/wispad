import Foundation

/// Signes d'un code ou d'un chemin, dits par leur nom : « user underscore id » → « user_id », « tiret tiret force » → « --force »,
/// « git commit tiret m » → « git commit -m », « feature slash login » → « feature/login », « dièse 1a2b3c » → « #1a2b3c ».
/// Un signe dont on parle (« un underscore entre les deux ») reste un mot, et « jour slash nuit » aussi : rien n'y dit un chemin.
enum DictatedCode {
    static func apply(_ text: String, english: Bool) -> String {
        guard text.range(of: #"(?i)tiret|dash|underscore|slash|di[èe]se|hash|localhost|point point|dot dot|deux points|colon"#, options: .regularExpression) != nil else { return text }
        let text = rewrite(writtenSlash, in: text) { groups in
            // L'adresse se finit dans `DictatedAddress` ; ailleurs, le signe est déjà écrit.
            groups[1].range(of: #"\.\p{L}{2,6}(?:/[\p{L}\p{N}._/\-]*)?$"#, options: .regularExpression) != nil ? groups[1] + " slash " : groups[1] + "/"
        }
        return WrittenGrammar.transformingUnprotected(text) { fragment in
            var text = rewrite(dunder, in: fragment) { "__" + $0[1] + "__" }
            text = rewrite(scheme, in: text) { $0[1].lowercased() + "://" }
            text = rewrite(parentFolder, in: text) { $0[1] + " .." + ($0[2].isEmpty ? "" : "/" + $0[2]) }
            text = rewrite(port, in: text) { groups in
                let words = CorrectionLearner.key(groups[2].replacingOccurrences(of: "-", with: " ")).split(separator: " ").map(String.init)
                guard let number = Int(groups[2]).map({ (value: $0, next: words.count) }) ?? SpokenNumbers.parse(words, from: 0), number.value >= 80 else { return nil }
                return groups[1] + ":" + ([String(number.value)] + words.dropFirst(number.next)).joined(separator: " ")
            }
            text = rewrite(longOption, in: text) { option($0, english: english) }
            text = rewrite(namedOption, in: text) { $0[1] + " -" + $0[2] }
            text = rewrite(shortOption, in: text) { groups, before in
                guard before.lowercased().range(of: commands, options: .regularExpression) != nil else { return nil }
                // « curl tiret X », « git branch tiret D » : la capitale est une autre option.
                let isCapital = before.range(of: capitalOptions[groups[1]] ?? "$^", options: [.regularExpression, .caseInsensitive]) != nil
                return "-" + (!groups[2].isEmpty || isCapital ? groups[1].uppercased() : groups[1].lowercased())
            }
            text = rewrite(joinedByUnderscore, in: text) { groups, before in identifier(groups[1], before: before, english: english) }
            text = rewrite(absolute, in: text) { groups in
                guard !groups[2].isEmpty || leadsToPath.contains(CorrectionLearner.key(groups[1].trimmingCharacters(in: .whitespaces))) else { return nil }
                return groups[1] + "/" + groups[0].dropFirst(groups[1].count + "slash ".count).replacingOccurrences(of: #"(?i) slash "#, with: "/", options: .regularExpression)
                    .replacingOccurrences(of: #"(?i) (?:point|dot) "#, with: ".", options: .regularExpression)
            }
            text = rewrite(color, in: text) { colored($0) }
            text = rewrite(channel, in: text) { $0[1] + " #" + $0[2] }
            text = rewrite(either, in: text) { $0[1] + "/" + $0[2] }
            text = rewrite(slashCommand, in: text) { groups in
                let name = groups[2].lowercased()
                return frenchLinks.contains(name) || englishAfter.contains(name) || ["command", "commands", "commandes", "marche", "manque", "works", "key"].contains(name) ? nil : groups[1] + " /" + groups[2]
            }
            text = rewrite(home, in: text) { "~/" + $0[1] }
            return rewrite(branch, in: text) { path($0, english: english) }
        }
    }

    /// « npm install React et React DOM » : un paquet s'écrit en minuscules.
    static func packages(_ text: String) -> String {
        guard text.range(of: installs, options: .regularExpression) != nil else { return text }
        return rewrite(installed, in: text) { groups in
            // « react dom » : le paquet a son trait d'union.
            let words = groups[2].replacingOccurrences(of: #"(?i)\b(?:(react)[ ](dom|router|query|native|icons|select)|(vue)[ ](router)|(next)[ ](auth|themes|intl)|(date)[ ](fns)|(styled)[ ](components)|(node)[ ](fetch)|(lucide)[ ](react)|(framer)[ ](motion))\b"#,
                                                       with: "$1$3$5$7$9$11$13$15-$2$4$6$8$10$12$14$16", options: .regularExpression).components(separatedBy: " ")
            return groups[1] + words.enumerated().map { $0.offset == 0 || $0.element.contains("-") || TechVocabulary.products.contains($0.element) ? $0.element.lowercased() : $0.element }.joined(separator: " ")
        }
    }

    // MARK: Options

    /// « tiret tiret dry tiret run » → « --dry-run », « tiret tiret port égal 3000 » → « --port=3000 ».
    private static func option(_ groups: [String], english: Bool) -> String? {
        let words = groups[2].replacingOccurrences(of: #"(?i) (?:tiret|dash) "#, with: "-", options: .regularExpression)
        // « un double tiret » est un signe dont on parle, « le tiret tiret force » une option.
        let isSign = groups[0].range(of: "(?i)double ", options: .regularExpression) != nil && (english && groups[1].lowercased() == "a" || SpokenText.determiners.contains(CorrectionLearner.key(groups[1])))
        guard !isSign, !(english ? englishAfter : frenchLinks).contains(words.lowercased()), !signs.contains(words.lowercased()) else { return nil }
        return groups[1] + (groups[1].isEmpty ? "" : " ") + "--" + plain(words) + (groups[3].isEmpty ? "" : "=" + groups[3])
    }

    // MARK: Noms

    /// « user underscore id » → « user_id » ; « un underscore entre les deux » en parle.
    private static func identifier(_ spoken: String, before: String, english: Bool) -> String? {
        let parts = spoken.replacingOccurrences(of: #"(?i) (?:underscore|tiret (?:du )?bas) "#, with: "_", options: .regularExpression)
        let words = parts.split(separator: "_").map { $0.lowercased() }
        guard let first = words.first, let last = words.last, !signs.contains(first) else { return nil }
        // « created underscore at » finit par un petit mot.
        let isDated = ["created", "updated", "deleted", "started", "ended", "published"].contains(first) && ["at", "by", "on"].contains(last)
        guard isDated || !(english ? englishAfter : frenchLinks).contains(last) else { return nil }
        // « ajoute underscore test », « la variable underscore user » : le souligné ouvre le nom.
        if leadingUnderscore.contains(CorrectionLearner.key(first)), before.split(separator: " ").suffix(4).allSatisfy({ !holders.contains(CorrectionLearner.key(String($0))) }),
           !english || first != "add" || words.count == 2, let place = parts.firstIndex(of: "_") {
            return parts[..<place] + " " + parts[place...]
        }
        // « The function is add underscore user » : la phrase a dit qu'elle donne un nom.
        let isNaming = before.split(separator: " ").suffix(4).contains { holders.contains(CorrectionLearner.key(String($0))) }
        guard english ? isNaming || !englishBefore.contains(first) : !frenchLinks.contains(first) && !SpokenText.determiners.contains(first) else { return nil }
        // Un nom en minuscules garde sa minuscule en tête de phrase ; « MAX_SIZE » garde ses capitales.
        let opens = before.last { !$0.isWhitespace }.map { ".?!…\n".contains($0) } ?? true
        return opens ? plain(parts) : parts
    }

    /// « Force » → « force » ; « README », « maVariable » restent.
    private static func plain(_ word: String) -> String {
        guard word.first?.isUppercase == true, !word.dropFirst().contains(where: \.isUppercase) else { return word }
        return word.lowercased()
    }

    /// « dièse FF 00 AA » → « #FF00AA », « le ticket dièse 42 » → « #42 » ; « fa dièse » est une note, « le hash 1a2b3c » un nom.
    private static func colored(_ groups: [String]) -> String? {
        let before = groups[1].lowercased(), code = groups[3].filter { !$0.isWhitespace }
        guard !notes.contains(before), !signs.contains(before) else { return nil }
        if groups[2].lowercased() == "hash", SpokenText.determiners.contains(before) || ["commit", "git", "password", "file", "sha", "is"].contains(before) { return nil }
        let isNumber = code.allSatisfy(\.isNumber) && !groups[3].contains(" ") && !["sur", "tape", "tapez", "compose", "composez", "fais", "faites", "press", "dial"].contains(before)
        guard isNumber || [3, 4, 6, 8].contains(code.count) && (code.contains(where: \.isNumber) || code.allSatisfy(\.isUppercase)) else { return nil }
        return groups[1] + (groups[1].isEmpty ? "" : " ") + "#" + code
    }

    // MARK: Chemins

    /// « la branche feature slash login », « source slash composants » : un début ou un mot d'avant dit que c'est un chemin.
    private static func path(_ groups: [String], english: Bool) -> String? {
        let first = groups[2].lowercased(), last = groups[3].lowercased()
        guard english || !frenchLinks.contains(last), !signs.contains(first), !(english ? englishAfter : frenchLinks).contains(first) else { return nil }
        let context = groups[1].split { !$0.isLetter }.suffix(3).map { CorrectionLearner.key(String($0)) }
        // « Streaming services slash prices » : un verbe anglais.
        let isRoot = roots.contains(first) && !(english && sellers.contains(first))
        guard isRoot || context.contains(where: places.contains) else { return nil }
        // « feature slash login tiret mobile » : le nom continue.
        return groups[1] + plain(groups[2]) + "/" + groups[3] + groups[4].replacingOccurrences(of: #"(?i) (?:tiret|dash) "#, with: "-", options: .regularExpression)
    }

    // MARK: Mots

    private static func words(_ text: String) -> Set<String> { Set(text.split(whereSeparator: \.isWhitespace).map(String.init)) }
    private static let frenchLinks = words("""
        le la les un une des de du d au aux et ou à a ce cet cette ces mon ma mes son sa ses que qui quoi où est sont pas plus sans avec par pour dans sur sous \
        entre devant derrière avant après puis mais donc car si comme en y ne se je tu il elle on nous vous ils elles au-dessus partout ici là
        """)
    private static let englishBefore = words("""
        a an the this that with without and or of no use add put remove called as only one two to i we they you he she it should must will would can could not also just really clearly leading trailing \
        findings results report study
        """)
    private static let englishAfter = words("""
        and or between in the a an is are to instead for not character sign with before after but that this these those how why what when where who our their its his her my your \
        at on of from by as means at the, can will should was were
        """)
    private static let signs = words("touche caractère caractere signe symbole mot lettre préfixe prefixe suffixe character sign symbol key prefix suffix tiret slash underscore dash")
    /// Devant un nom qui commence par « _ ».
    private static let leadingUnderscore = words("""
        ajoute ajoutez ajouter mets mettre mettez tape tapez ecris ecrire enleve enlever supprime supprimer remplace renomme avec sans variable methode propriete champ attribut \
        add put type remove rename method property field attribute
        """)
    /// Ce mot annonce le nom d'une fonction, d'une variable…
    private static let holders = words("fonction function methode method variable champ field colonne column constante constant parametre parameter called named appelle nommee nomme appelee helper")
    private static let sellers = words("services features apps models views pages controllers")
    private static let notes = words("do ré re mi fa sol la si ut note")
    private static let roots = words("""
        feature feat features fix bugfix hotfix release chore refactor docs src source sources app apps lib libs api assets public tests test components \
        composants packages origin upstream bin usr var tmp home scripts build dist config utils pages views models services controllers
        """)
    private static let leadsToPath = words("dans in into to vers de from sous under dossier folder fichier file chemin path repertoire directory ls cat cd rm nano vim open ouvre run vi less tail head mkdir chmod chown sur est is")
    /// Options dont la capitale change le sens, selon la commande.
    private static let capitalOptions: [String: String] = Dictionary(uniqueKeysWithValues: "XHLOIFA".map { (String($0), #"\bcurl\b[^|]*$"#) } + [("D", #"\bgit branch\b[^|]*$"#), ("R", #"\b(?:ls|chmod|chown|grep)\b[^|]*$"#)])
    private static let places = words("branche branch dossier chemin repertoire route url endpoint path folder directory fichier file")
    private static let commands = #"(?<![\p{L}\p{N}])(?:git|npm|npx|yarn|pnpm|docker|kubectl|ssh|scp|curl|wget|ls|rm|cp|mv|mkdir|chmod|chown|grep|awk|tar|python3?|pip3?|brew|cargo|sudo|xcodebuild|ffmpeg|rsync)(?![\p{L}\p{N}])[^.?!…\n]*$"#

    // MARK: Motifs

    /// Chaque trouvaille devient ce que rend `write` ; nil la laisse.
    private static func rewrite(_ pattern: NSRegularExpression, in text: String, _ write: ([String]) -> String?) -> String {
        rewrite(pattern, in: text) { groups, _ in write(groups) }
    }

    /// La seconde valeur est le début de la ligne, jusqu'à la trouvaille. Un motif qui la lirait lui-même relirait toute la dictée à
    /// chaque mot : 90 s pour 6 000 mots.
    private static func rewrite(_ pattern: NSRegularExpression, in text: String, _ write: ([String], String) -> String?) -> String {
        let source = text as NSString, output = NSMutableString(string: text)
        for match in pattern.matches(in: text, range: NSRange(location: 0, length: source.length)).reversed() {
            let groups = (0..<match.numberOfRanges).map { match.range(at: $0).location == NSNotFound ? "" : source.substring(with: match.range(at: $0)) }
            let from = max(0, match.range.location - reach), line = source.substring(with: NSRange(location: from, length: match.range.location - from))
            if let written = write(groups, String(line.split(separator: "\n", omittingEmptySubsequences: false).last ?? "")) { output.replaceCharacters(in: match.range, with: written) }
        }
        return output as String
    }

    private static let reach = 300

    private static func expression(_ pattern: String) -> NSRegularExpression { try! NSRegularExpression(pattern: pattern, options: .caseInsensitive) }
    private static let word = #"[\p{L}\p{N}]+"#, name = #"[\p{L}\p{N}]+(?:[._\-][\p{L}\p{N}]+)*"#
    private static let start = #"(?<![\p{L}\p{N}'’_/.\-])"#, end = #"(?![\p{L}\p{N}'’\-])"#
    private static let previous = "(?:(" + word + ")[ ])?"
    /// « exemple.fr/slash tarif » : la transcription a écrit le signe et gardé son nom.
    private static let writtenSlash = expression(#"([\p{L}\p{N}][^\s]*?)[ ]?/[ ]?slash[ ]+(?=[\p{L}\p{N}])"#)
    private static let longOption = expression(start + previous + #"(?:(?:tiret|dash),?[ \-](?:tiret|dash)|double (?:tiret|dash)),?[ ]("# + word + #"(?:[ ](?:tiret|dash)[ ](?!(?:du )?bas|tiret|dash)[\p{L}\p{N}]{2,})*)"#
        + end + #"(?:[ ](?:[ée]gale?|equals)[ ]([\p{L}\p{N}][\p{L}\p{N}._/\-]*[\p{L}\p{N}]|[\p{L}\p{N}]))?"#)
    private static let shortOption = expression(#"(?<=[\p{L}\p{N}"][ ])(?:tiret|dash)[ ](\p{L}|rf|la|al|am|it|lh|xzf|xvf|xf)([ ]majuscule)?"# + end)
    /// « l'option tiret v » : la lettre seule est une option.
    private static let namedOption = expression(#"(?<![\p{L}\p{N}_/.\-])(option|flag|argument|paramètre|parametre|switch|avec|with)[ ](?:tiret|dash)[ ](\p{L})"# + end)
    private static let joinedByUnderscore = expression(start + "(" + word + "(?:[ ](?:underscore|tiret (?:du )?bas)[ ]" + word + ")+)" + end)
    /// « underscore underscore init underscore underscore ».
    private static let dunder = expression(start + "(?:(?:underscore|tiret (?:du )?bas)[ ]){2}(" + word + ")(?:[ ](?:underscore|tiret (?:du )?bas)){2}" + end)
    private static let scheme = expression(start + #"(https?|ftp|ssh)[ ]?(?:deux points|colon|:)[ ]?slash[ ]slash[ ]"#)
    private static let parentFolder = expression(start + #"(cd|ls)[ ](?:point|dot)[ ](?:point|dot)(?:[ ]slash[ ]("# + name + #"))?(?![\p{L}\p{N}'’\-])(?:\.(?=\s*$))?"#)
    /// « localhost deux points 3000 », « -p 8080 deux points 80 ».
    private static let port = expression(#"(?<![\p{L}\p{N}.])(localhost|(?:[0-9]{1,3}\.){3}[0-9]{1,3}|(?<=-p )[0-9]{2,5})[ ](?:deux points|colon)[ ]([0-9]{2,5}|(?:[\p{L}\-]+[ ]){0,5}?[\p{L}\-]+)(?=$|[.,;?!\n ])"#)
    /// « slash etc slash nginx slash nginx point conf » : un chemin depuis la racine du disque.
    private static let absolute = expression(#"(^|[ ]|[\p{L}\p{N}]+[ ])(?<![\p{L}\p{N}])slash[ ](?:etc|usr|var|tmp|home|opt|bin|users|library|applications|dev|srv|mnt|root|private|volumes)((?:[ ]slash[ ]"# + name + ")*)(?:[ ](?:point|dot)[ ](?:conf|log|env|"
        + DictatedAddress.fileEndings + "))?" + end)
    private static let installs = #"(?i)\b(?:npm|yarn|pnpm)[ ](?:install|add|i|uninstall|remove)[ ]"#
    private static let installed = expression(#"("# + installs.dropFirst(4) + #")([^.,;:?!\n]+)"#)
    private static let color = expression(start + previous + #"(di[èe]se|hash)[ ]((?-i:(?:[0-9A-F]{1,3}[ ]){1,7}[0-9A-F]{1,3})|[0-9A-F]{3,8}|[0-9]{1,6})"# + end)
    private static let channel = expression(start + #"(canal|salon|channel)[ ](?:di[èe]se|hash|hashtag)[ ](\p{L}[\p{L}\p{N}\-]*)"# + end)
    private static let either = expression(start + #"(et|and)[ ]slash[ ](ou|or)"# + end)
    private static let home = expression(start + "tilde[ ]slash[ ](" + name + ")" + end)
    private static let slashCommand = expression(start + #"(commande|command|tape|tapes|tapez|tapé|écris|écrit|type|lance|lancez|run|utilise|utilisez|use|route|url|endpoint|path)[ ]slash[ ]("# + name + ")" + end + #"(?![ ]slash)"#)
    private static let branch = expression(#"((?:^|(?<=[.?!…,;:\n]))[^.?!…,;:\n]*?)"# + start + "(" + name + ")[ ]slash[ ](" + name + #")((?:[ ](?:tiret|dash)[ ](?!(?:du )?bas|tiret|dash)[\p{L}\p{N}]{2,})*)"# + end + #"(?![ ]slash)"#)
}
