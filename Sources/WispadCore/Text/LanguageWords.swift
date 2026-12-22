import Foundation

/// Le peu que Wispad sait des langues dont il ne connaît pas la grammaire : de quoi retirer un « äh », poser une minuscule au
/// milieu d'une phrase et juger une relecture. Un mot douteux n'y est pas : dans le doute, le texte dit reste.
struct LanguageWords: Sendable {
    /// Bruits d'hésitation qui ne sont jamais un mot (expressions régulières, sans casse).
    var hesitations = ""
    /// Articles et prépositions : ils changent avec la grammaire de la phrase, sans rien dire de neuf. « Sans » n'en est pas.
    var light: Set<String> = []
    /// Autres premiers mots qui prennent une minuscule au milieu d'une phrase. Jamais un mot qui peut être un nom.
    var starts: Set<String> = []
    /// Mots qui renversent le sens. Chinois, japonais et coréen : morceaux de mots.
    var negations: Set<String> = []
    /// Marques d'une reprise : ce qui les précède a pu être remplacé.
    var repairs: [String] = []
    /// Tics de l'oral, retirés sans perte.
    var tics: [String] = []
    /// Formes de « un », qui s'accorde, et nombres que le système n'écrit pas ainsi.
    var numbers: [Int: [String]] = [:]

    func opensLowercase(_ word: String) -> Bool { light.contains(word) || starts.contains(word) }

    static func of(_ language: DictationLanguage) -> LanguageWords { all[language] ?? LanguageWords() }

    private static func set(_ words: String) -> Set<String> { Set(words.split(whereSeparator: \.isWhitespace).map(String.init)) }

    private static let all: [DictationLanguage: LanguageWords] = [
        .german: LanguageWords(
            hesitations: "ä+hm*|ö+hm*|h+m{1,}",
            light: set("der die das den dem des ein eine einen einem einer eines im in am an auf aus bei beim mit nach von vom zu zum zur für um über unter vor und"),
            starts: set("oder aber denn dass weil wenn ob als wie ich du er es wir man mich mir dich dir uns euch mein meine dein deine sein seine unser unsere kein keine nicht auch noch schon nur dann da dort hier jetzt heute gestern so sehr sonst deshalb damit dieser diese dieses was wer wo wann warum wieder vielleicht ja nein ohne ist sind war hat haben"),
            negations: set("nicht nichts nie niemals niemand kein keine keinen keinem keiner keines nein"),
            repairs: ["nein", "nee", "ich meine", "ich wollte sagen", "besser gesagt", "entschuldigung", "sorry", "moment", "korrektur"],
            tics: ["also", "halt", "quasi", "sozusagen", "irgendwie", "weißt du", "na ja", "naja"],
            numbers: [1: ["ein", "eine", "einen", "einem", "einer"]]),
        .spanish: LanguageWords(
            hesitations: "e+hm+|e{2,}h*|m{3,}",
            light: set("el la los las un una unos unas de del a al en con por para sobre entre desde hasta hacia y e"),
            starts: set("o u pero porque que si cuando como donde aunque pues entonces también tampoco ya no sí yo tú él nosotros ellos ellas me te se nos lo le les mi mis tu tus su sus este esta esto ese esa eso es está hay muy más menos ahora luego después antes hoy ayer mañana aquí allí solo quizás sin"),
            negations: set("no nunca jamás nada nadie ningún ninguna ninguno tampoco"),
            repairs: ["no", "perdón", "perdona", "digo", "quiero decir", "mejor dicho", "o sea", "espera", "corrijo"],
            tics: ["pues", "bueno", "este", "sabes", "en plan", "vale"],
            numbers: [1: ["un", "una"], 21: ["veintiún", "veintiuna"]]),
        .italian: LanguageWords(
            hesitations: "e+hm+|u+hm+|e{2,}h*|m{3,}",
            light: set("il lo la i gli le l un uno una di del dello della dei degli delle a al allo alla ai agli alle da dal dalla in nel nello nella nei nelle su sul sulla con per tra fra e ed"),
            starts: set("o ma perché che se quando come dove anche poi quindi allora non io tu lui noi voi loro mi ti si ci vi ne mio mia tuo tua suo sua questo questa questi queste quello quella è sono ho c molto più meno adesso ora oggi ieri domani qui lì solo forse sì no senza"),
            negations: set("non no mai niente nulla nessuno nessuna"),
            repairs: ["no", "scusa", "scusate", "anzi", "cioè", "voglio dire", "volevo dire", "aspetta"],
            tics: ["diciamo", "insomma", "tipo", "allora", "sai", "praticamente", "ecco"],
            numbers: [1: ["un", "una"]]),
        .portuguese: LanguageWords(
            hesitations: "h+u+m+|h+ã+m*|a+hn+|é{2,}|m{3,}",
            light: set("o a os as um uma uns umas de do da dos das em no na nos nas num numa por pelo pela para pra com sobre entre até desde ao à aos às e"),
            starts: set("ou mas porque que se quando como onde embora então também já não sim eu tu ele ela nós eles elas você vocês me te lhe meu minha teu tua seu sua este esta isto esse essa isso aquele aquela é está há muito mais menos agora depois antes hoje ontem amanhã aqui ali só talvez sem"),
            negations: set("não nunca jamais nada ninguém nenhum nenhuma"),
            repairs: ["não", "desculpa", "desculpe", "quer dizer", "aliás", "ou melhor", "digo", "espera"],
            tics: ["tipo", "né", "sei lá", "então", "assim", "bom", "sabe"],
            numbers: [1: ["uma"], 2: ["duas"], 14: ["quatorze"]]),
        .dutch: LanguageWords(
            hesitations: "e+hm*|u+hm*|euh+|h+m{1,}",
            light: set("de het een in op aan van voor met bij naar uit om over onder tot door te en"),
            starts: set("of maar want omdat dat als wanneer toen hoe waar ook nog al niet ik jij je hij zij ze wij we jullie mijn jouw zijn haar ons onze hun deze dit die er is was heeft heel meer minder nu dan straks daarna vandaag gisteren morgen hier daar alleen misschien ja nee zonder"),
            negations: set("niet niets nooit geen nee niemand"),
            repairs: ["nee", "sorry", "ik bedoel", "beter gezegd", "wacht", "correctie"],
            tics: ["zeg maar", "eigenlijk", "weet je", "nou", "gewoon", "dus"],
            numbers: [1: ["één"]]),
        .polish: LanguageWords(
            hesitations: "y{2,}m*|e{2,}|h+m{1,}|y+m+",
            light: set("w we z ze na do od u o po za przed przy przez dla pod nad między i"),
            starts: set("a oraz lub albo ale bo ponieważ że żeby jeśli gdy kiedy jak gdzie też także już nie tak ja ty on ona ono my wy oni one mi ci się mój moja moje twój twoja ten ta to te jest są był była bardzo więcej mniej teraz potem dziś dzisiaj wczoraj jutro tu tutaj tam tylko może więc bez"),
            negations: set("nie nigdy nic nikt żaden żadna żadne"),
            repairs: ["nie", "przepraszam", "to znaczy", "znaczy", "a raczej", "chwila", "sorry"],
            tics: ["no", "wiesz", "tak jakby", "jakby", "po prostu"],
            numbers: [1: ["jedna", "jedno", "jedną"], 2: ["dwie", "dwóch"], 3: ["trzech"], 4: ["czterech"]]),
        .greek: LanguageWords(
            hesitations: "ε{2,}μ*|ε+μ+|χ+μ+|μ{3,}",
            light: set("ο η το οι τα του της των τον την τη τους τις ένας μια μία ένα έναν σε στο στη στην στον στα στους στις από με για προς ως μέχρι και κι"),
            starts: set("ή αλλά γιατί επειδή ότι πως αν όταν όπως όπου που επίσης δεν μην θα να εγώ εσύ αυτός αυτή αυτό εμείς εσείς αυτοί μου σου είναι ήταν έχει πολύ πιο τώρα μετά σήμερα χθες αύριο εδώ εκεί μόνο ίσως ναι όχι χωρίς"),
            negations: set("δεν δε μην μη όχι ποτέ τίποτα κανείς κανένας καμία"),
            repairs: ["όχι", "συγγνώμη", "συγνώμη", "εννοώ", "θέλω να πω", "δηλαδή", "μάλλον", "περίμενε"],
            tics: ["λοιπόν", "ξέρεις", "ας πούμε"],
            numbers: [1: ["ένας", "μία", "μια", "έναν"], 3: ["τρεις", "τρία"], 4: ["τέσσερις", "τέσσερα"]]),
        .arabic: LanguageWords(
            hesitations: "[اإأ]?م{3,}|[إأ]م{2,}|آ{2,}ه*",
            light: set("في من إلى على عن مع و"),
            negations: set("لا لم لن ليس ليست"),
            repairs: ["لا", "آسف", "عفوا", "عفوًا", "أقصد", "أعني", "قصدي", "بل", "لحظة"],
            tics: ["يعني", "طيب"],
            numbers: [1: ["واحدة"], 2: ["اثنين", "اثنتين"], 3: ["ثلاث"], 4: ["أربع"], 5: ["خمس"], 6: ["ست"], 7: ["سبع"], 8: ["ثماني"], 9: ["تسع"], 10: ["عشر"]]),
        .chinese: LanguageWords(
            hesitations: "(?<!打)呃+(?!逆)",
            light: set("的 了 吗 呢 吧 啊 地 得 着 们 个 和"),
            negations: set("不 没 沒 无 無"),
            repairs: ["不对", "不對", "不是", "抱歉", "对不起", "對不起", "我是说", "我是說", "我的意思是", "等等", "说错了", "說錯了"],
            tics: ["那个", "那個", "就是", "然后", "然後", "嗯", "啊"],
            numbers: [2: ["两", "兩"]]),
        .japanese: LanguageWords(
            hesitations: "え[ーえ]+っ*と[ーぉ]*|えっ+と[ーぉ]*|あの[ーぉ]+",
            negations: set("ない ません なかった なく"),
            repairs: ["いや", "じゃなくて", "ではなくて", "ではなく", "すみません", "ごめん", "違う", "違った", "間違えた", "訂正"],
            tics: ["あの", "なんか", "まあ", "その", "ええ"],
            numbers: [1: ["一つ"], 2: ["二つ"], 3: ["三つ"]]),
        .korean: LanguageWords(
            hesitations: "으+음+|음{2,}|흠+",
            negations: set("않 못 없 아니"),
            repairs: ["아니", "아니다", "미안", "죄송", "그게 아니라", "말고", "정정"],
            tics: ["그", "저", "뭐", "막", "그러니까", "그니까", "이제", "음", "어"],
            numbers: [1: ["하나", "한"], 2: ["둘", "두"], 3: ["셋", "세"], 4: ["넷", "네"], 5: ["다섯"], 6: ["여섯"], 7: ["일곱"], 8: ["여덟"],
                      9: ["아홉"], 10: ["열"], 11: ["열한"], 12: ["열두"], 20: ["스무", "스물"]]),
        .vietnamese: LanguageWords(
            hesitations: "[ờừ]+m+|ư+m+",
            light: set("của ở tại với cho từ đến trong trên dưới cái một các những và"),
            starts: set("hoặc nhưng vì nên thì là mà nếu khi như cũng đã đang sẽ không có tôi bạn nó chúng họ này đó rất hơn bây hôm sau trước"),
            negations: set("không chẳng chưa đừng chả"),
            repairs: ["không phải", "à không", "nhầm", "xin lỗi", "ý tôi là", "khoan"],
            tics: ["thì", "là", "kiểu như", "kiểu", "à", "ừ", "nói chung"]),
    ]
}
