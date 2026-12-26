import Testing
@testable import WispadCore

/// Paragraphes d'une longue dictée sans relecture : coupés aux vraies pauses et aux annonces, jamais au milieu d'une idée.
struct SpokenParagraphsTests {
    /// Une dictée où « [1.6] » note le silence qui suit la phrase ; les autres durent 0,3 s.
    private func request(_ spoken: String, english: Bool = false) -> CorrectionRequest {
        var words: [String] = [], marks: [SpokenPauses.Mark] = []
        for part in spoken.split(separator: " ") {
            if part.hasPrefix("["), let seconds = Double(part.dropFirst().dropLast()) {
                marks[marks.count - 1].seconds = seconds
                continue
            }
            words.append(String(part))
            if part.last.map({ ".?!".contains($0) }) == true { marks.append(.init(words: words.count, seconds: 0.3)) }
        }
        let heard = words.joined(separator: " ")
        var request = CorrectionRequest(transcript: heard, language: english ? .english : .french)
        request.pauses = SpokenPauses(heard: heard, marks: marks)
        return request
    }

    private func paragraphs(_ request: CorrectionRequest) -> [String] {
        TextCleaner.withoutCorrection(request.transcript, request: request).text.components(separatedBy: "\n\n")
    }

    private static let trip = """
        La salle des fêtes est réservée pour le deuxième week-end du mois de mars. Elle peut accueillir tout le monde et le prix reste correct. Il faut \
        encore choisir le traiteur avant vendredi. [1.7] Les transports sont presque réglés. La plupart des gens viendront en train, \
        euh, et la gare est à deux pas. J'attends la réponse pour le tarif de groupe, elle doit arriver lundi.
        """

    @Test func aRealPauseStartsAParagraph() {
        let parts = paragraphs(request(Self.trip))
        #expect(parts.count == 2)
        #expect(parts.first?.hasSuffix("avant vendredi.") == true)
        #expect(parts.last?.hasPrefix("Les transports") == true)
    }

    /// Des phrases dites d'une traite restent ensemble, comme une dictée courte.
    @Test func noPauseNoParagraph() {
        #expect(paragraphs(request(Self.trip.replacingOccurrences(of: "[1.7] ", with: ""))).count == 1)
        #expect(paragraphs(request("Je passe te prendre à la gare. [2.5] Prends un manteau.")).count == 1)
    }

    /// Quelqu'un qui parle lentement marque de longues pauses partout : aucune ne se distingue.
    @Test func aSlowSpeakerIsNotCutEverywhere() {
        var request = request(Self.trip.replacingOccurrences(of: "[1.7] ", with: ""))
        request.pauses = SpokenPauses(heard: request.transcript, marks: request.pauses!.marks.map { .init(words: $0.words, seconds: 1.3) })
        #expect(paragraphs(request).count == 1)
    }

    /// « C'est… » reprend la phrase d'avant : une longue réflexion n'y change rien.
    @Test func aSentenceThatContinuesKeepsItsPlace() {
        #expect(paragraphs(request(Self.trip.replacingOccurrences(of: "Les transports sont presque réglés.", with: "C'est lui qui prend le plus de temps à répondre."))).count == 1)
    }

    /// Sans aucune pause connue (voix en ligne, enregistrement repris), l'annonce d'un autre sujet suffit.
    @Test func anAnnouncedSubjectStartsAParagraph() {
        var request = request("""
            Le nouveau menu est prêt et les photos rendent bien. On a gardé six plats, dont deux sans viande, et le dessert du jour change \
            chaque matin. Les prix sont affichés à l'entrée. Dernière chose, le four du fond chauffe mal depuis mardi. J'ai appelé le \
            réparateur, il passe jeudi matin avant l'ouverture. Il faudra vider la réserve pour qu'il puisse travailler, et prévenir l'équipe du soir.
            """)
        request.pauses = nil
        #expect(paragraphs(request).last?.hasPrefix("Dernière chose") == true)
        #expect(paragraphs(request).count == 2)
    }

    /// Une longue réflexion ne sépare ni une question de sa réponse, ni une annonce de ce qu'elle annonce, ni une phrase de sa suite.
    @Test(arguments: [
        "Et là, devine qui ouvre la porte ? [2.1] Mon ancien voisin du troisième, avec une caisse de pommes sous le bras.",
        "La raison est la suivante. [1.9] Les volets se bloquent dès que le vent tourne au nord.",
        "Voici un exemple de ce que je cherche. [1.8] Une table ronde avec quatre chaises en bois clair.",
        "Personne n'avait les clés. [2.0] Pourtant, la lumière était restée allumée toute la nuit dans le salon.",
        "On a trouvé trois lampes dans le grenier. [1.9] Ce sont des modèles que plus personne ne fabrique aujourd'hui.",
        "Le facteur est passé trop tôt. [2.0] Voilà pourquoi le colis est reparti au dépôt sans signature.",
        "Il faut répondre avant ce soir. [1.7] Sinon, ils donnent la place à quelqu'un d'autre et on attendra un mois.",
        "Il me reste deux couleurs. [2.0] Laquelle tu préfères pour la chambre du fond ?",
    ])
    func aThoughtStaysWhole(passage: String) {
        let spoken = "La maison est restée fermée pendant tout le mois de février. Le jardin a souffert du gel et la haie est à refaire. " + passage
            + " Je repasse samedi avec une échelle et des gants. Le marchand de bois ouvre à neuf heures et il livre dans la journée."
        #expect(paragraphs(request(spoken)).count == 1)
    }

    /// Un autre sujet s'annonce de bien des façons, et « Bon. » ouvre ce qui le suit.
    @Test(arguments: [
        "Ah oui, autre chose, le plombier vient jeudi matin.", "Une dernière chose, la clé du garage est chez Farida.", "Passons maintenant au planning des vacances.",
        "Rien à voir, mais ta sœur a appelé ce midi.", "Sinon, comment s'est passé ton entretien hier ?", "Bon. [1.9] Pour le repas de samedi, il manque encore le pain.",
    ])
    func manyAnnouncementsStartAParagraph(opening: String) {
        let spoken = "Le nouveau portail est posé et il ferme bien. La peinture a tenu malgré la pluie de la semaine dernière et le voisin est content du résultat. "
            + "Il reste à régler le moteur et la petite lampe. " + opening + " Je m'en occupe dès demain matin avec les enfants. "
            + "On aura besoin de la remorque et de deux personnes en plus pour finir avant la nuit."
        let parts = paragraphs(request(spoken))
        #expect(parts.count == 2)
        #expect(parts.last?.hasPrefix(String(opening.prefix(3))) == true)
    }

    /// « La dernière chose que… » raconte, elle n'annonce rien ; « Pour le moment, » non plus.
    @Test(arguments: ["Dernière chose que l'on voit de lui, sa main sur la vitre.", "Enfin, c'est ce que raconte la voisine.", "Pour le moment, il ne sort que le matin."])
    func theseOnlyLookLikeAnnouncements(sentence: String) {
        let spoken = "Le vieux phare domine toute la baie et le gardien y vit encore seul. Il descend au village une fois par semaine pour le pain et le courrier. "
            + sentence + " La lampe tourne chaque nuit depuis soixante ans sans jamais tomber en panne, même pendant les grandes tempêtes de l'hiver."
        #expect(paragraphs(request(spoken)).count == 1)
    }

    @Test func aLetterEndsOnItsOwnLine() {
        let parts = paragraphs(request("""
            Je vous écris au sujet de la location du bateau pour le mois de juin. Nous serions cinq adultes et un enfant, du samedi au samedi. Nous \
            viendrons en train et nous aurons peu de bagages. Je peux verser l'acompte dès cette semaine par virement. Merci d'avance pour votre \
            réponse et pour vos conseils sur les ports de la côte. Cordialement, Lucie Morel.
            """))
        #expect(parts.last == "Cordialement, Lucie Morel.")
    }

    /// Un point tombé pendant que la personne cherchait ses mots ne coupe ni la phrase, ni le paragraphe.
    @Test func aDroppedPeriodIsRepaired() {
        let request = request("Je dois aller à Nantes pour. [2.2] Un salon qui dure trois jours. Je suis pour. On en reparle.")
        #expect(TextCleaner.withoutCorrection(request.transcript, request: request).text
            == "Je dois aller à Nantes pour un salon qui dure trois jours. Je suis pour. On en reparle.")
    }

    @Test func theSettingTurnsItOff() {
        var request = request(Self.trip)
        request.autoParagraphs = false
        #expect(paragraphs(request).count == 1)
    }

    /// Une ligne dictée et une liste gardent leur forme, et repasser sur le résultat ne change rien.
    @Test func dictatedLinesStay() {
        let request = request("Bonjour Madame, à la ligne, " + Self.trip)
        let text = TextCleaner.withoutCorrection(request.transcript, request: request).text
        #expect(text.hasPrefix("Bonjour Madame,\nLa salle"))
        #expect(text.contains("vendredi.\n\nLes transports"))
        #expect(SpokenParagraphs.apply(text, request: request) == text)
    }

    @Test func englishHasItsOwnOpeners() {
        let request = request("""
            The fence is done and the gate closes properly now. We still need to paint it before the rain comes back, probably next weekend. \
            [1.8] The nursery can deliver the trees on Tuesday morning. They have three apple trees and two cherry trees left, so I told them \
            we would take all five. Someone has to be home that day to open the gate and sign the papers.
            """, english: true)
        #expect(paragraphs(request).count == 2)
    }
}
