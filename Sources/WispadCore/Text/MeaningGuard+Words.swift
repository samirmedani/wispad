import Foundation

/// Mots que le contrôle du sens traite à part (clés sans accent ni casse).
extension MeaningGuard {
    static let closingMarks: Set<Character> = Set(".,;:!?…»”\")]")
    static let openingMarks: Set<Character> = Set("«“\"([")
    static let closers: Set<Character> = Set("»”\")]")

    /// Petits mots que l'écrit ajoute, retire ou accorde sans changer le sens.
    static func isLight(_ key: String) -> Bool { light.contains(key) }

    static let light: Set<String> = FidelityGuard.lightWords.union(FidelityGuard.coordinators).union(FidelityGuard.subjectPronouns)
        .union(words("si 1 qu lorsque puisque quoique jusque etc s d am be been has have had do does did will would if then than as by from"))
        // « Quelle est… » perdu change une question en affirmation.
        .subtracting(["quelle", "quelles", "quand"])
    /// Écrits sans être dits : adresse web, moitié de journée, liaison d'un nom de code.
    static let silent: Set<String> = ["https", "http", "www", "am", "pm", "h", "min", "underscore"]
    static let units: Set<String> = {
        let symbols = MeasureUnit.allCases.flatMap(\.writtenSymbols).map(CorrectionLearner.key)
        return Set(symbols).union(["euro", "dollar", "sterling", "pourcent", "degre", "kg", "sec", "jour", "c"]).subtracting([""])
    }()
    static let negations: Set<String> = words("pas rien jamais aucun aucune ni guere nul nulle nullement not never nothing nobody none neither nor cannot")
    static let negativePartners = negations.union(words("plus personne que point sans"))

    /// Marques d'une reprise : ce qui les précède est abandonné.
    static let cues: [[String]] = [
        "je veux dire", "au temps pour moi", "autant pour moi", "laisse tomber", "je recommence", "on recommence", "je reprends", "je me trompe",
        "ou plutot", "en fait", "non", "pardon", "enfin", "plutot", "attends", "correction", "rectification", "oups", "oublie", "annule", "efface",
        "i mean", "scratch that", "forget that", "make that", "or rather", "no", "sorry", "rather", "actually", "wait",
    ].map { $0.split(separator: " ").map(String.init) }
    static let cancellations: Set<String> = ["oublie", "annule", "efface", "laisse", "scratch", "forget"]
    static let cueWords: Set<String> = Set(cues.filter { $0.count == 1 }.flatMap { $0 }).union(["dire", "mean", "ah", "ca", "tout", "that"])

    static let listLinks: [[String]] = [
        "d'abord", "tout d'abord", "premièrement", "deuxièmement", "troisièmement", "quatrièmement", "ensuite", "puis", "après", "enfin", "finalement",
        "pour finir", "aussi", "également", "premier point", "deuxième point", "troisième point", "premier", "deuxième", "troisième", "dernier point",
        "numéro un", "numéro deux", "numéro trois", "petit un", "petit deux", "petit trois", "tiret", "puce", "point",
        "first", "firstly", "second", "secondly", "third", "thirdly", "next", "then", "finally", "lastly", "last", "also",
    ].map { SpokenForm($0).tokens.map(\.key) }.sorted { $0.count > $1.count }

    static let dayParts: [[String]] = [
        "du matin", "du soir", "de l'après-midi", "de la nuit", "in the morning", "in the afternoon", "in the evening", "at night", "minutes",
    ].map { SpokenForm($0).tokens.map(\.key) }
    /// Juste après une heure, ils disent laquelle des deux.
    static let afternoon: [[String]] = ["du soir", "de l'après-midi", "in the afternoon", "in the evening", "pm"].map { SpokenForm($0).tokens.map(\.key) }
    static let dayWords: Set<String> = ["soir", "midi", "nuit", "afternoon", "evening", "tonight", "night", "pm"]

    /// Mots qui s'écrivent en chiffres dans une heure, une fraction ou une quantité.
    static let clockWords: [String: [Int]] = {
        var words: [String: [Int]] = [
            "midi": [12], "noon": [12], "minuit": [0, 24, 12], "midnight": [0, 24, 12], "moitie": [2, 50], "double": [2], "triple": [3], "dozen": [12],
            "dizaine": [10], "douzaine": [12], "quinzaine": [15], "vingtaine": [20], "trentaine": [30], "quarantaine": [40], "cinquantaine": [50],
            "soixantaine": [60], "centaine": [100], "centaines": [100], "millier": [1_000],
        ]
        for word in ["demi", "demie", "demis", "demies", "half"] { words[word] = [30, 5, 50, 2] }
        for word in ["quart", "quarts", "quarter", "quarters"] { words[word] = [15, 45, 25, 75, 4] }
        for word in ["tiers", "third", "thirds", "3e"] { words[word] = [3, 33, 66] }
        return words
    }()

    static let fractionWords: Set<String> = ["demi", "demie", "moitie", "quart", "quarts", "tiers", "half", "quarter", "quarters", "third", "thirds"]

    /// Mots pris pour un nombre à l'écoute, ou l'inverse (« sans » pour « cent »).
    static let homophones: [String: Int] = [
        "sans": 100, "sang": 100, "vin": 20, "vins": 20, "cette": 7, "cet": 7, "set": 7, "huitre": 8, "huitres": 8, "si": 6, "scie": 6, "de": 2,
        "dis": 10, "dit": 10, "saint": 5, "sain": 5, "sein": 5, "treve": 13, "trempe": 30, "ces": 16, "ses": 16, "est": 16,
        "to": 2, "too": 2, "for": 4, "fore": 4, "ate": 8, "won": 1, "free": 3, "tree": 3,
    ]

    /// Terminaisons d'un verbe français, sans accent.
    static let verbEndings = words("e es ee ees er ez ent ons ant ais ait aient a ai as era erai eras eront erait")

    /// Lettres épelées en anglais, telles que l'écoute les écrit.
    static let englishLetters = [
        "tea": "t", "tee": "t", "are": "r", "ar": "r", "you": "u", "why": "y", "see": "c", "sea": "c", "bee": "b", "be": "b", "pea": "p", "queue": "q",
        "cue": "q", "eye": "i", "oh": "o", "owe": "o", "jay": "j", "kay": "k", "ex": "x", "gee": "g", "ell": "l", "em": "m", "en": "n", "ess": "s",
        "eff": "f", "vee": "v", "dee": "d", "zed": "z", "zee": "z",
    ]

    static let abbreviations = [
        "m": "monsieur", "mr": "monsieur", "mlle": "mademoiselle", "pr": "professeur", "st": "saint", "ste": "sainte", "bd": "boulevard",
        "av": "avenue", "tel": "telephone", "p": "page", "ex": "exemple", "cf": "confer", "vs": "versus", "no": "numero", "prof": "professeur",
        "apt": "appartement",
    ]

    /// Mots familiers que le ton soigné peut remplacer.
    static let familiar = words("""
        machin bidule aprem frigo bagnole bagnoles fric thune pote potes gosse gosses bosser bosse bosses flic flics galere galerer foutre foutu \
        merde putain naze marrant rigolo crever creve taf bordel bouffe pige piger flemme relou cool super top dingue fous fout fiche ficher \
        kids stuff awesome crap damn folks cop cops buddy bucks
        """)

    static func words(_ text: String) -> Set<String> {
        Set(text.split(whereSeparator: \.isWhitespace).map(String.init))
    }
}
