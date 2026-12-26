import Foundation

/// Ponctuation et signes dits à voix haute (« point d'interrogation », « à la ligne », « ouvrez les guillemets »), avec ce qui
/// s'écrit à leur place. Une seule table pour les écrire (`LocalFinish`) et pour ne pas les croire perdus (`MeaningGuard`).
enum SpokenPunctuation {
    /// Commandes sûres : dites, elles ne sont presque jamais le sujet de la phrase.
    static let marks: [(phrase: String, mark: String)] = [
        ("point d'interrogation", "?"), ("point d'exclamation", "!"), ("points de suspension", "…"),
        ("trois petits points", "…"), ("trois points", "…"), ("point virgule", ";"), ("deux points", ":"), ("point final", "."),
        ("virgule", ","), ("point", "."),
        ("question mark", "?"), ("exclamation mark", "!"), ("exclamation point", "!"), ("semicolon", ";"), ("full stop", "."),
        ("dot dot dot", "…"), ("comma", ","), ("colon", ":"), ("period", "."),
    ]
    static let breaks: [(phrase: String, mark: String)] = [
        ("retour à la ligne", "\n"), ("passe à la ligne", "\n"), ("à la ligne", "\n"), ("nouvelle ligne", "\n"), ("saut de ligne", "\n"),
        ("nouveau paragraphe", "\n\n"), ("saute une ligne", "\n\n"),
        ("new line", "\n"), ("next line", "\n"), ("new paragraph", "\n\n"),
    ]
    static let pairs: [(phrase: String, mark: String)] = [
        ("ouvrez les guillemets", "«"), ("ouvre les guillemets", "«"), ("ouvrir les guillemets", "«"), ("guillemet ouvrant", "«"),
        ("fermez les guillemets", "»"), ("ferme les guillemets", "»"), ("fermer les guillemets", "»"), ("guillemet fermant", "»"),
        ("ouvrez la parenthèse", "("), ("ouvre la parenthèse", "("), ("ouvrir la parenthèse", "("), ("ouvre une parenthèse", "("), ("ouvrez une parenthèse", "("), ("parenthèse ouvrante", "("),
        ("fermez la parenthèse", ")"), ("ferme la parenthèse", ")"), ("fermer la parenthèse", ")"), ("parenthèse fermante", ")"),
        ("ouvrez le crochet", "["), ("ouvre le crochet", "["), ("crochet ouvrant", "["), ("fermez le crochet", "]"), ("ferme le crochet", "]"),
        ("crochet fermant", "]"), ("ouvre l'accolade", "{"), ("ouvrez l'accolade", "{"), ("accolade ouvrante", "{"), ("ferme l'accolade", "}"),
        ("fermez l'accolade", "}"), ("accolade fermante", "}"), ("open bracket", "["), ("close bracket", "]"),
        ("open quotes", "“"), ("open quote", "“"), ("close quotes", "”"), ("close quote", "”"), ("end quote", "”"),
        ("open parenthesis", "("), ("close parenthesis", ")"), ("open parentheses", "("), ("close parentheses", ")"),
        ("ouvrez parenthèse", "("), ("ouvre parenthèse", "("), ("ouvrir parenthèse", "("),
        ("fermez parenthèse", ")"), ("ferme parenthèse", ")"), ("fermer parenthèse", ")"),
        ("ouvrez guillemets", "«"), ("ouvre guillemets", "«"), ("ouvrir guillemets", "«"),
        ("fermez guillemets", "»"), ("ferme guillemets", "»"), ("fermer guillemets", "»"),
    ]
    /// Signes d'une adresse, d'un code ou d'un calcul : le modèle les écrit, les finitions locales n'y touchent pas.
    private static let symbols: [(phrase: String, mark: String)] = [
        ("entre guillemets", "«»\"“”"), ("guillemets", "«»\"“”"), ("guillemet", "«»\"“”"), ("quote", "\"“”"), ("unquote", "\"“”"),
        ("ouvrez les parenthèses", "("), ("fermez les parenthèses", ")"), ("entre parenthèses", "()"), ("parenthèse", "()"),
        ("tiret du bas", "_"), ("tiret bas", "_"), ("tiret", "-–—"), ("dash", "-–—"), ("hyphen", "-"), ("puce", "-•*"), ("bullet point", "-•*"),
        ("bullet", "-•*"), ("slash", "/"), ("antislash", "\\"), ("backslash", "\\"), ("dièse", "#"), ("hashtag", "#"), ("hash", "#"),
        ("égal", "="), ("égale", "="), ("equals", "="), ("plus", "+"), ("moins", "-−"), ("minus", "-−"), ("fois", "×x*"), ("times", "×x*"),
        ("étoile", "*"), ("astérisque", "*"), ("dot", "."), ("points", ":…."), ("at", "@"), ("barre", "|/"), ("apostrophe", "'’"),
        ("accolade", "{}"), ("crochet", "[]"), ("euros", "€"), ("cents", "€$"), ("heures", ":"), ("minutes", ":h"), ("pouces", "\""),
        ("retour", "\n"), ("paragraphe", "\n"), ("ligne", "\n"),
    ]

    struct Command {
        let tokens: [String]
        /// Un seul de ces signes suffit à la reconnaître.
        let marks: Set<Character>
        /// Guillemet ou parenthèse : le signe entoure la suite, parfois loin de la commande.
        var isPaired = false
    }

    /// Toutes les commandes, les plus longues d'abord.
    static let spoken: [Command] = ((marks + breaks + symbols).map { command($0) } + pairs.map { command($0, isPaired: true) })
        .sorted { $0.tokens.count > $1.tokens.count }
    private static let byWords = Dictionary(spoken.map { ($0.tokens, $0) }, uniquingKeysWith: { first, _ in first })

    /// La commande que ces mots disent, et rien d'autre.
    static func command(saying words: [String]) -> Command? { byWords[SpokenForm(words.joined(separator: " ")).tokens.map(\.key)] }

    private static func command(_ entry: (phrase: String, mark: String), isPaired: Bool = false) -> Command {
        Command(tokens: SpokenForm(entry.phrase).tokens.map(\.key), marks: Set(entry.mark == "…" ? "….": entry.mark), isPaired: isPaired)
    }
}
