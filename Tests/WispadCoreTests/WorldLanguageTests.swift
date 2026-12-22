import Foundation
import Testing
@testable import WispadCore

/// Les douze langues sans grammaire connue : leur texte ne doit jamais être abîmé par une règle française ou anglaise.
@Suite("Langues de dictée")
struct WorldLanguageTests {
    private func finished(_ text: String, _ language: DictationLanguage, before: String? = nil, dictionary: [String] = [],
                          from source: LocalFinish.Source = .transcript) -> String {
        var request = CorrectionRequest(transcript: text, dictionary: dictionary, language: language)
        request.textBeforeCursor = before
        return LocalFinish.apply(text, from: source, request: request)
    }

    private func checked(_ said: String, _ written: String, _ language: DictationLanguage, dictionary: [String] = [], context: String? = nil,
                         alternative: String? = nil) -> String {
        FidelityGuard.check(transcript: said, corrected: written, context: context, dictionary: dictionary, alternative: alternative, language: language)
    }

    // MARK: Deviner

    @Test("Vingt phrases par langue, toutes reconnues, quelle que soit la langue du Mac", arguments: DictationLanguage.allCases.filter { $0 != .auto })
    func guess(_ language: DictationLanguage) {
        for likely in [DictationLanguage.french, .english, .german, .japanese] {
            for phrase in WorldPhrases.all[language] ?? [] {
                #expect(TranscriptLanguage.guess(phrase, likely: likely) == language, "\(phrase) (\(likely.rawValue))")
            }
        }
        #expect(WorldPhrases.all[language]?.count == 20)
    }

    @Test("Un texte trop court garde la langue de la personne")
    func shortTexts() {
        #expect(TranscriptLanguage.guess("OK", likely: .german) == .german)
        #expect(TranscriptLanguage.guess("OK", likely: .french) == .french)
        #expect(TranscriptLanguage.guess("会議", likely: .japanese) == .japanese)
        #expect(TranscriptLanguage.guess("", likely: .french) == .french)
    }

    @Test("La langue du Mac se lit dans tous ses codes")
    func systemCodes() {
        #expect(DictationLanguage.preferred(["pt-BR", "en-US"]) == .portuguese)
        #expect(DictationLanguage.preferred(["zh-Hant-TW"]) == .chinese)
        #expect(DictationLanguage.preferred(["sv-SE", "de-DE"]) == .english)
        #expect(DictationLanguage.named("auto") == nil)
        #expect(DictationLanguage.auto.openAICodes(onThisMac: [.german, .french, .korean]) == ["fr", "en", "de", "ko"])
        #expect(DictationLanguage.auto.openAICodes(onThisMac: [.french]) == ["fr", "en"])
        #expect(DictationLanguage.arabic.openAICodes == ["ar"] && DictationLanguage.auto.xaiCode == nil)
    }

    // MARK: Finitions

    @Test("Un texte juste ressort intact", arguments: WorldPhrases.others)
    func intact(_ language: DictationLanguage) {
        let phrases = WorldPhrases.all[language] ?? []
        for text in phrases + [phrases.joined(separator: language.isUnspaced ? "" : " ")] {
            #expect(finished(text, language) == text)
            #expect(finished(text, language, before: "") == text)
            #expect(finished(text, language, dictionary: ["Wispad", "GitHub", "Claude Code"]) == text)
            #expect(finished(text, language, from: .correction) == text)
            #expect(checked(text, text, language) == text)
            #expect(FranglaisNormalizer.normalize(text, language: language) == text)
            #expect(FranglaisNormalizer.normalize(text, language: .auto) == text)
            #expect(SpeakerAgreementRule.apply(text, agreement: .feminine, language: language) == text)
        }
    }

    @Test("Hésitations retirées, majuscule posée, espaces en trop ôtées", arguments: [
        (DictationLanguage.german, "ähm, ich komme  am, äh, Montag.", "Ich komme am Montag."),
        (.german, "Äpfel, äh, Birnen und Er um acht.", "Äpfel, Birnen und Er um acht."),
        (.spanish, "ehm, ¿vienes a la, eh..., a la cena?", "¿Vienes a la, eh..., a la cena?"),
        (.italian, "ehm, arrivo alle nove.", "Arrivo alle nove."),
        (.portuguese, "hum, chego às nove.", "Chego às nove."),
        (.dutch, "eh, ijs is lekker.", "IJs is lekker."),
        (.dutch, "'s avonds eten we soep.", "'s avonds eten we soep."),
        (.polish, "yyy, przyjdę jutro.", "Przyjdę jutro."),
        (.greek, "εεε, θα έρθω αύριο.", "Θα έρθω αύριο."),
        (.arabic, "اممم، سأصل غدًا.", "سأصل غدًا."),
        (.chinese, "呃，我明天到。 我们九点见。", "我明天到。我们九点见。"),
        (.japanese, "えーと、明日 行きます。 九時に会いましょう。", "明日行きます。九時に会いましょう。"),
        (.japanese, "この PR を見てください。", "この PR を見てください。"),
        (.korean, "으음, 내일 갈게요.", "내일 갈게요."),
        (.vietnamese, "ờm, mai tôi đến.", "Mai tôi đến."),
    ])
    func finishes(_ language: DictationLanguage, _ said: String, _ written: String) {
        #expect(finished(said, language) == written)
    }

    @Test("Après une relecture : le bruit oublié et la majuscule du début, rien d'autre")
    func afterProofreading() {
        #expect(finished("えーと、火曜日に会いましょう。", .japanese, from: .correction) == "火曜日に会いましょう。")
        #expect(finished("ik heb de pull request gemerged", .dutch, before: "", from: .correction) == "Ik heb de pull request gemerged")
        #expect(finished("das liegt auf git hub", .german, before: "Ich glaube,", dictionary: ["GitHub"], from: .correction) == "das liegt auf git hub")
    }

    @Test("Une hésitation seule ne se vide pas, un vrai mot qui lui ressemble reste")
    func realWords() {
        #expect(finished("Er kommt um neun.", .german) == "Er kommt um neun.")
        #expect(finished("Ik ben er al.", .dutch) == "Ik ben er al.")
        #expect(finished("É um bom dia.", .portuguese) == "É um bom dia.")
        #expect(finished("他一直打呃。", .chinese) == "他一直打呃。")
        #expect(finished("Esto es así, este libro no.", .spanish) == "Esto es así, este libro no.")
    }

    @Test("Au milieu d'une phrase, seul un mot courant prend une minuscule")
    func cursor() {
        #expect(finished("Und dann nach Hause.", .german, before: "Wir gehen ins Kino") == "und dann nach Hause.")
        #expect(finished("Anna kommt mit.", .german, before: "Ich glaube, dass") == "Anna kommt mit.")
        #expect(finished("y luego a casa.", .spanish, before: "Vamos al cine.") == "Y luego a casa.")
        #expect(SmartJoin.position(before: "Θυμήθηκες το ψωμί;", language: .greek) == .sentenceStart)
        #expect(SmartJoin.position(before: "明日行きます。") == .sentenceStart)
        #expect(SmartJoin.position(before: "Er sagte „Hallo“", language: .german) == .continuation)
        #expect(SmartJoin.adjust("明日行きます。", before: "こんにちは。") == "明日行きます。")
        #expect(SmartJoin.adjust("und ging.", before: "Er sagte „Hallo“") == " und ging.")
        #expect(SmartJoin.adjust("Wie geht es?", before: "Hallo.") == " Wie geht es?")
    }

    @Test("Le dictionnaire corrige la même suite de lettres, jamais un mot courant")
    func dictionary() {
        #expect(finished("Das liegt auf git hub, nicht hier.", .german, dictionary: ["GitHub"]) == "Das liegt auf GitHub, nicht hier.")
        #expect(finished("このファイルはgithubにあります。", .japanese, dictionary: ["GitHub"]) == "このファイルはGitHubにあります。")
        #expect(finished("Das Haus ist schon alt.", .german, dictionary: ["Schön", "HAUS"]) == "Das Haus ist schon alt.")
        #expect(finished("Schreib an info@github.com bitte.", .german, dictionary: ["GitHub"]) == "Schreib an info@github.com bitte.")
        #expect(finished("Het is een mooi huis.", .dutch, dictionary: ["Mooi"]) == "Het is een mooi huis.")
    }

    // MARK: Garde-fou

    /// La même phrase telle qu'un moteur la donne sans ponctuation ni majuscule.
    private func bare(_ text: String, _ language: DictationLanguage) -> String {
        PlainTokens(text, language).keys.joined(separator: " ")
    }

    @Test("Ponctuation, majuscules et guillemets remis : gardés", arguments: WorldPhrases.others)
    func punctuated(_ language: DictationLanguage) {
        for text in WorldPhrases.all[language] ?? [] where !text.contains(where: \.isNumber) {
            #expect(checked(bare(text, language), text, language) == text)
        }
    }

    @Test("Une bonne relecture est gardée", arguments: [
        (DictationLanguage.german, "ähm wir treffen uns am dienstag nein am mittwoch um drei uhr", "Wir treffen uns am Mittwoch um drei Uhr."),
        (.german, "ich ich glaube das ist also gut so", "Ich glaube, das ist gut so."),
        (.german, "die rechnung ist fünf prozent höher und kostet zum beispiel zwanzig euro", "Die Rechnung ist 5 % höher und kostet z. B. 20 €."),
        (.german, "ich habe das seid gestern", "Ich habe das seit gestern."),
        (.german, "wir brauchen äpfel birnen und milch", "Wir brauchen:\n- Äpfel\n- Birnen\n- Milch"),
        (.german, "zuerst aufräumen dann putzen dann kochen", "1. Zuerst aufräumen\n2. Dann putzen\n3. Dann kochen"),
        (.spanish, "cuánto cuestan las 3 entradas", "¿Cuánto cuestan las tres entradas?"),
        (.spanish, "quedamos el lunes perdón el martes a las tres", "Quedamos el martes a las tres."),
        (.spanish, "no se si el viene pero bueno yo si", "No sé si él viene, pero yo sí."),
        (.italian, "ci vediamo lunedì anzi martedì alle nove", "Ci vediamo martedì alle nove."),
        (.italian, "la citta e bella e lui a detto di si", "La città è bella e lui ha detto di sì."),
        (.portuguese, "a reunião é na segunda quer dizer na terça às dez", "A reunião é na terça às dez."),
        (.portuguese, "voce nao esqueceu o pao ne", "Você não esqueceu o pão, né?"),
        (.dutch, "we zien elkaar maandag nee sorry dinsdag om drie uur", "We zien elkaar dinsdag om drie uur."),
        (.dutch, "hij word morgen dertig", "Hij wordt morgen dertig."),
        (.polish, "spotkajmy się w poniedziałek nie przepraszam we wtorek o trzeciej", "Spotkajmy się we wtorek o trzeciej."),
        (.polish, "nie wiem czy on przyjdzie jutro na na obiad", "Nie wiem, czy on przyjdzie jutro na obiad."),
        (.greek, "θα βρεθούμε τη δευτέρα συγγνώμη την τρίτη στις τρεις", "Θα βρεθούμε την Τρίτη στις τρεις."),
        (.greek, "που εισαι τωρα", "Πού είσαι τώρα;"),
        (.arabic, "سنلتقي يوم الاثنين لا آسف يوم الثلاثاء", "سنلتقي يوم الثلاثاء."),
        (.arabic, "ذهبت الى المدرسه امس", "ذهبت إلى المدرسة أمس."),
        (.chinese, "我们星期一不对星期二见面", "我们星期二见面。"),
        (.chinese, "那个我在说一遍他跑的很快", "我再说一遍，他跑得很快。"),
        (.chinese, "百分之二十的人三点到", "20%的人3点到。"),
        (.japanese, "月曜日いや火曜日に会いましょう", "火曜日に会いましょう。"),
        (.japanese, "あしたとうきょうにいきます", "明日東京に行きます。"),
        (.japanese, "あの私パン買いました", "私、パンを買いました。"),
        (.korean, "월요일에 아니 화요일에 만나요", "화요일에 만나요."),
        (.korean, "내일 갈께요 그니까 기다려 주세요", "내일 갈게요. 기다려 주세요."),
        (.vietnamese, "chúng ta gặp nhau thứ hai à không thứ ba nhé", "Chúng ta gặp nhau thứ Ba nhé."),
        (.vietnamese, "toi khong biet anh ay co den khong", "Tôi không biết anh ấy có đến không."),
    ])
    func faithful(_ language: DictationLanguage, _ said: String, _ written: String) {
        #expect(checked(said, written, language) == written)
    }

    @Test("Une relecture infidèle est refusée", arguments: [
        // Mot sans rapport, nombre changé, négation retournée, phrase perdue, ajout, jour changé, traduction.
        (DictationLanguage.german, "wir kaufen morgen ein neues auto", "Wir kaufen morgen ein neues Fahrrad."),
        (.german, "das kostet 250 euro im monat", "Das kostet 350 Euro im Monat."),
        (.german, "ich nehme 3 rote und 5 blaue", "Ich nehme 5 rote und 3 blaue."),
        (.german, "das kostet drei euro", "Das kostet vier Euro."),
        (.german, "das kostet 20 euro", "Das kostet 20 %."),
        (.german, "ich komme heute abend mit", "Ich komme heute Abend nicht mit."),
        (.german, "ich komme heute abend nicht mit", "Ich komme heute Abend mit."),
        (.german, "nein ich komme heute abend mit anna", "Ich komme heute Abend mit Anna."),
        (.german, "der termin ist am montag um acht", "Der Termin ist am Sonntag um acht."),
        (.german, "wir sehen uns im juni in köln", "Wir sehen uns im Juli in Köln."),
        (.german, "der klempner kommt am donnerstag und die kinder bleiben zu hause", "Der Klempner kommt am Donnerstag."),
        (.german, "kannst du mir sagen wie spät es ist", "Es ist halb vier."),
        (.german, "ich brauche deine hilfe", "I need your help."),
        (.german, "anna hat peter geholfen", "Peter hat Anna geholfen."),
        (.spanish, "nos vemos el martes en la estación", "Nos vemos el jueves en la estación."),
        // Liste d'une seule puce, ou phrase coupée en deux par la liste.
        (.spanish, "quedamos el martes a las cinco", "Quedamos:\n- El martes a las cinco"),
        (.spanish, "hay que comprar pan queso y arroz para la cena", "Hay que comprar:\n- Pan\n- Queso\n- Arroz\n\npara la cena."),
        (.portuguese, "a reunião é na segunda quer dizer na terça às dez", "A reunião é na terça, quer dizer, na segunda, às dez."),
        (.spanish, "no quiero ir a la playa", "Quiero ir a la playa."),
        (.spanish, "compra tres sillas para la cocina", "Compra tres mesas para la cocina."),
        (.italian, "arrivo alle nove con il treno", "Arrivo alle dieci con il treno."),
        (.italian, "la signora ferrari abita a torino", "La signora Ferrari abita a Milano."),
        (.portuguese, "não vou à festa amanhã", "Vou à festa amanhã."),
        (.portuguese, "o carro está na garagem", "O carro está na oficina."),
        (.dutch, "de vergadering is op dinsdag", "De vergadering is op donderdag."),
        (.dutch, "ik heb geen tijd vandaag", "Ik heb tijd vandaag."),
        (.polish, "spotkanie jest w środę o piątej", "Spotkanie jest w sobotę o piątej."),
        (.polish, "mam trzy koty w domu", "Mam trzy psy w domu."),
        (.greek, "δεν θα έρθω αύριο", "Θα έρθω αύριο."),
        (.greek, "το τρένο φεύγει στις οκτώ", "Το τρένο φεύγει στις εννέα."),
        (.arabic, "لا أريد الذهاب إلى البحر", "أريد الذهاب إلى البحر."),
        (.arabic, "سأصل يوم الخميس مع أخي", "سأصل يوم السبت مع أخي."),
        (.chinese, "我明天不去上海", "我明天去上海。"),
        (.chinese, "会议在三点开始", "会议在四点开始。"),
        (.chinese, "我買了三本書", "我买了三本书。"),
        (.chinese, "我把钥匙放在厨房了", "我把钱包放在厨房了。"),
        (.japanese, "明日は行きません", "明日は行きます。"),
        (.japanese, "鍵を台所に置きました", "財布を台所に置きました。"),
        (.japanese, "会議は三時からです", "会議は五時からです。"),
        (.korean, "내일은 가지 않아요", "내일은 가요."),
        (.korean, "회의는 월요일이에요", "회의는 일요일이에요."),
        (.korean, "열쇠를 부엌에 두고 왔어요", "지갑을 부엌에 두고 왔어요."),
        (.vietnamese, "tôi không thích cà phê", "Tôi thích cà phê."),
        (.vietnamese, "anh ấy mua ba quyển sách", "Anh ấy mua bốn quyển sách."),
    ])
    func unfaithful(_ language: DictationLanguage, _ said: String, _ written: String) {
        #expect(checked(said, written, language) == said)
    }

    @Test("Le contexte n'entre pas dans le texte, un mot d'une autre écoute si")
    func contextAndHearings() {
        let context = "Liebe Frau Schneider, vielen Dank für Ihre freundliche Nachricht vom vergangenen Freitag."
        let said = "danke für die nachricht"
        #expect(checked(said, "Vielen Dank für Ihre freundliche Nachricht vom vergangenen Freitag.", .german, context: context) == said)
        #expect(checked("das haus steht in der gasse", "Das Rathaus steht in der Bergstraße.", .german,
                        alternative: "Das Rathaus steht in der Bergstraße.") == "Das Rathaus steht in der Bergstraße.")
        #expect(checked("das liegt auf git hab", "Das liegt auf GitHub.", .german, dictionary: ["GitHub"]) == "Das liegt auf GitHub.")
    }

    @Test("Une longue dictée se juge vite")
    func longDictation() {
        for language in [DictationLanguage.german, .japanese] {
            let text = Array(repeating: WorldPhrases.all[language]!.joined(separator: " "), count: 12).joined(separator: " ")
            let start = ContinuousClock.now
            #expect(checked(text, text.replacingOccurrences(of: ",", with: ""), language) != "")
            #expect(checked(text, String(text.reversed()), language) == text)
            #expect(ContinuousClock.now - start < .seconds(5))
        }
    }

    // MARK: Comparer deux écoutes

    @Test("Deux écoutes se comparent dans leur langue")
    func equivalence() {
        #expect(TranscriptEquivalence.equivalent("Ähm, das ist schön.", "das ist schön", language: .german))
        #expect(!TranscriptEquivalence.equivalent("Das ist schön.", "Das ist schon.", language: .german))
        #expect(!TranscriptEquivalence.equivalent("Er kommt um acht.", "Kommt acht.", language: .german))
        #expect(!TranscriptEquivalence.equivalent("ma", "má", language: .vietnamese))
        #expect(TranscriptEquivalence.differingWords("我明天去上海", "我明天来上海", language: .chinese) == 1)
        #expect(TranscriptEquivalence.overlaps("我明天去上海。", "明天去上海", language: .chinese))
        #expect(TranscriptConsensus.shouldSkipBatch(stream: "明日は行きます。", localHearing: "明日は行きます", language: .japanese))
        #expect(TranscriptEquivalence.Wording("你好。", language: .chinese) != TranscriptEquivalence.Wording("你好？", language: .chinese))
        #expect(TranscriptEquivalence.Wording("Ähm.", language: .german).isEmpty)
    }

    @Test("Un morceau coupé par une pause ne se recolle qu'en français et en anglais")
    func pauses() {
        var assembler = TranscriptAssembler(language: .german)
        assembler.apply(.partial(text: "Das ist gut.", isFinal: true, speechFinal: true, span: nil))
        assembler.apply(.partial(text: "So machen wir es.", isFinal: true, speechFinal: true, span: nil))
        #expect(assembler.bestText == "Das ist gut. So machen wir es.")
        #expect(!SpeechPause.isHesitation(after: "Das sind die Leute, die", language: .german))
        #expect(SpeechPause.isHesitation(after: "on a choisi la", language: .french))
    }

    // MARK: Nombre de mots

    @Test("Chinois et japonais : deux signes comptent pour un mot")
    func wordCount() {
        #expect(WordCount.count("明日は10時に会議があります") == 7)
        #expect(WordCount.count("我明天去上海。") == 3)
        #expect(WordCount.count("この PR を main に") == 5)
        #expect(WordCount.count("Wir treffen uns um 15:30 Uhr.") == 6)
        #expect(WordCount.count("화요일에 만나요") == 2)
        let diff = SaidAndWritten(said: "我明天去上海", written: "我明天来上海。")
        #expect(diff.changes == 1 && diff.written.map(\.text).joined() == "我明天来上海。")
    }

    // MARK: Consigne

    @Test("La consigne nomme la langue, sans règle ni exemple français ou anglais", arguments: WorldPhrases.others)
    func prompt(_ language: DictationLanguage) {
        let phrase = WorldPhrases.all[language]![0]
        for request in [CorrectionRequest(transcript: phrase, language: language), CorrectionRequest(transcript: phrase, language: .auto)] {
            let system = CorrectionPrompt.system(for: request)
            #expect(system == PlainPrompt.system(language) && !system.contains("the language of the transcription"))
            #expect(LanguageWords.of(language).repairs.prefix(5).allSatisfy(system.contains))
            #expect(!system.contains("Règle") && !system.contains("um, uh") && !system.contains("DD/MM"))
            // Le fournisseur garde ce début en mémoire : aucun réglage ne le change.
            var variant = request
            (variant.tone, variant.structureDictation, variant.autoParagraphs) = (.casual, !request.structureDictation, !request.autoParagraphs)
            (variant.dateFormat.order, variant.speakerAgreement) = (.iso, .feminine)
            #expect(CorrectionPrompt.system(for: variant) == system)
            let user = CorrectionPrompt.userText(request)
            #expect(user.contains("Mode: tone=natural") && user.hasSuffix("Transcription: \(phrase)"))
        }
    }

    @Test("Un nom commun allemand n'est pas un terme à souffler au moteur")
    func hints() {
        #expect(ContextTerms.hints(from: "Der Klempner prüft die Heizung mit GitHub und RTX4080.", language: .german) == ["GitHub", "RTX4080"])
        #expect(ContextTerms.hints(from: "Demain avec Julie", language: .french) == ["Demain", "Julie"])
    }
}
