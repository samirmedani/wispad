import Testing
@testable import WispadCore

/// Tri des mots corrigés sans service de relecture. Phrases et noms inventés.
struct LocalTermJudgeTests {
    struct Fix: CustomTestStringConvertible, Sendable {
        let heard: String, corrected: String, sentence: String
        var testDescription: String { "\(heard) → \(corrected)" }

        /// « … » dans la phrase : là où le mot a été entendu.
        init(_ heard: String, _ corrected: String, in sentence: String = "On regarde … avec eux.") {
            self.heard = heard
            self.corrected = corrected
            self.sentence = sentence.replacingOccurrences(of: "…", with: heard)
        }

        var isKept: Bool {
            LocalTermJudge.kept([CorrectionLearner.Candidate(heard: heard, corrected: corrected)], dictated: sentence) == [corrected]
        }
    }

    @Test(arguments: [
        // Marques, produits et noms rares mal entendus.
        Fix("Sidance", "Seedance"), Fix("open router", "OpenRouter"), Fix("claudeflare", "Cloudflare"), Fix("grafanna", "Grafana"),
        Fix("kubermetes", "Kubernetes"), Fix("terraforme", "Terraform"), Fix("supabaze", "Supabase"), Fix("postgress", "PostgreSQL"),
        Fix("revencat", "RevenueCat"), Fix("hugingface", "Hugging Face"), Fix("swift ui", "SwiftUI"), Fix("figema", "Figma"),
        Fix("prisme", "Prisma"), Fix("finale cut", "Final Cut"), Fix("clod code", "Claude Code"),
        // Une marque qui est aussi un mot courant : la majuscule au milieu de la phrase suffit.
        Fix("notion", "Notion"), Fix("curseur", "Cursor"), Fix("linéaire", "Linear"), Fix("slaque", "Slack"),
        // Un prénom ou un nom dont la voix choisit toujours l'autre forme.
        Fix("Mathieu", "Matthieu"), Fix("Sara", "Sarah"), Fix("jean dupond", "Jean Dupont"),
        // Sigles et références.
        Fix("rgpd", "RGPD"), Fix("g p t 5", "GPT-5"), Fix("k 3 s", "K3s"), Fix("c'est E S", "CES"),
        // Jargon en minuscules, inconnu des deux langues.
        Fix("cube control", "kubectl"), Fix("habilitée raide", "abliterated"),
        // En début de phrase, un mot mal entendu reste un mot mal entendu.
        Fix("Sidance", "Seedance", in: "… est prêt."),
    ])
    func aRareNameIsKept(_ fix: Fix) {
        #expect(fix.isKept)
    }

    @Test(arguments: [
        // Accords, conjugaison et mots courants.
        Fix("maison", "maisons"), Fix("bonjour", "Bonjour"), Fix("commande", "Commande"), Fix("réunion", "Réunion"),
        Fix("pomme", "poire"), Fix("nous parlons", "nous parlerons"), Fix("la réunion", "la Réunion"), Fix("chef projet", "Chef Projet"),
        Fix("house", "houses"), Fix("meeting", "Meeting"), Fix("ses", "ces"),
        // Un mot courant crié, ou mis en majuscules pour insister.
        Fix("important", "IMPORTANT"), Fix("non", "NON"),
        // Fautes de frappe en corrigeant.
        Fix("bonjour", "bonjuor"), Fix("université", "univeristé"), Fix("Réunion", "Réuinon", in: "… demain à dix heures."),
        // Façons d'écrire et abréviations de message.
        Fix("10 minutes", "10min"), Fix("1 er", "1er"), Fix("15 heures", "15h"), Fix("patin", "PTN"), Fix("mdr", "MDR"), Fix("frero", "Frérot"),
        // Verbes du moment, mots courants, touche de trop.
        Fix("reclique", "recliquer"), Fix("re clique", "recliquer"), Fix("débugué", "débugger"), Fix("relou", "reloud"), Fix("comite", "commit"),
        Fix("bouton", "Boutton"), Fix("navigateur", "navigateuR"), Fix("widescreen", "White Screen"), Fix("widescreen", "white screen"),
        // Un nom connu, que la voix écrit déjà : sa majuscule n'apprend rien.
        Fix("paris", "Paris"), Fix("nice", "Nice"),
        // La majuscule d'un début de phrase ne dit rien.
        Fix("notion", "Notion", in: "… de base."),
    ])
    func anOrdinaryWordIsRefused(_ fix: Fix) {
        #expect(!fix.isKept)
    }

    /// Écrire à la suite de sa dictée n'est pas la corriger.
    @Test func wordsAddedAfterAWordAreNotACorrection() {
        func learned(_ before: String, _ after: String) -> [String] {
            CorrectionLearner.candidates(inserted: before, before: before, after: after, known: []).map(\.corrected)
        }
        #expect(learned("On passe avant.", "On passe avant mdrrrr").isEmpty)
        #expect(learned("C'est un problème.", "C'est un problème xDDDD").isEmpty)
        #expect(learned("Je teste Linux.", "Je teste Linux P").isEmpty)
        #expect(learned("Je teste le jardin.", "Je teste le jardin hahaha").isEmpty)
        #expect(learned("Je teste openai.", "Je teste OpenAI mdr") == ["OpenAI"])
        #expect(learned("Je teste sidance.", "Je teste Seedance ptdr") == ["Seedance"])
        #expect(learned("On passe par open router demain.", "On passe par OpenRouter demain.") == ["OpenRouter"])
    }

    @Test func onlyAdditionsAreRecognizedAsMistakes() {
        for (heard, term) in [("problème", "problème xDDDD"), ("avant", "avant mdrrrr"), ("avoir", "avoir mdr"), ("Linux", "Linux P")] {
            #expect(CorrectionLearner.isAddition(term, to: heard), "\(term)")
        }
        for (heard, term) in [("Sidance", "Seedance"), ("clod code", "Claude Code"), ("test flight", "TestFlight"), ("hugingface", "Hugging Face"), ("XLR", "GoXLR")] {
            #expect(!CorrectionLearner.isAddition(term, to: heard), "\(term)")
        }
    }

    @Test func eachWordOfADictationIsJudgedOnItsOwn() {
        let candidates = [("commande", "Commande"), ("Sidance", "Seedance"), ("demain", "Demain")]
            .map { CorrectionLearner.Candidate(heard: $0.0, corrected: $0.1) }
        #expect(LocalTermJudge.kept(candidates, dictated: "Passe la commande Sidance demain.") == ["Seedance"])
    }
}
