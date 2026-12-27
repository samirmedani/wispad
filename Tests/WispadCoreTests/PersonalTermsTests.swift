import Testing
@testable import WispadCore

/// Dictionnaire personnel sans modèle : un terme mal entendu qui sonne pareil reprend son écriture, un mot courant jamais.
struct PersonalTermsTests {
    private func apply(_ text: String, _ dictionary: [String], english: Bool = false) -> String {
        PersonalTerms.apply(text, dictionary: dictionary, english: english)
    }

    @Test(arguments: [
        ("On déploie sur versel puis sur git hub.", ["Vercel"], "On déploie sur Vercel puis sur GitHub."),
        ("J'ai mis la base sur superbase ce matin.", ["Supabase"], "J'ai mis la base sur Supabase ce matin."),
        ("J'ai mis la base sur Super Base ce matin.", ["Supabase"], "J'ai mis la base sur Supabase ce matin."),
        ("On utilise revenue cat pour les abonnements.", ["RevenueCat"], "On utilise RevenueCat pour les abonnements."),
        ("La vidéo sort de sedance.", ["Seedance"], "La vidéo sort de Seedance."),
        ("J'ai demandé à claude de relire le ticket linear.", ["Claude", "Linear"], "J'ai demandé à Claude de relire le ticket Linear."),
        ("Marina arrive demain avec Sara.", ["Marine", "Sarah"], "Marina arrive demain avec Sarah."),
        ("Il y a une réunion avec jean pierre martin.", ["Jean-Pierre Martin"], "Il y a une réunion avec Jean-Pierre Martin."),
        ("Le GPT 5 est sorti.", ["GPT-5"], "Le GPT-5 est sorti."),
        // Produits connus sans dictionnaire.
        ("Le reste est en postgresql et en next js.", [], "Le reste est en PostgreSQL et en Next.js."),
        ("Lance Open Code sur le projet.", [], "Lance OpenCode sur le projet."),
    ])
    func aMisheardTermTakesItsSpelling(said: String, dictionary: [String], written: String) {
        #expect(apply(said, dictionary) == written)
    }

    @Test(arguments: [
        ("C'est une super base de travail.", ["Supabase"]), ("On a mis la notion de temps dans notion.", ["Notion"]),
        ("Le mistral souffle fort aujourd'hui.", ["Mistral"]), ("La vidéo sort de ses danses.", ["Seedance"]),
        ("C'est une vraie marine de guerre, la marine.", ["Marine"]), ("Tuile par tuile, on avance.", ["tuile"]),
        // Deux noms différents, un chiffre différent, une adresse.
        ("Marina et Mateo sont là.", ["Marine", "Matthieu"]), ("Le GPT 4 est sorti.", ["GPT-5"]),
        ("Voir github.com/acme/projet et claude@exemple.fr.", ["Claude", "GitHub"]),
    ])
    func everydayWordsAndOtherNamesStay(text: String, dictionary: [String]) {
        #expect(apply(text, dictionary) == text)
    }

    /// Deux noms peuvent partager un mot : seul le reste dit si c'est le même.
    @Test(arguments: [
        ("Open Code.", "OpenCodex", "OpenCode."), ("Lance OpenCode sur le projet.", "OpenCodex", "Lance OpenCode sur le projet."),
        ("Lance OpenBot sur le projet.", "OpenCodex", "Lance OpenBot sur le projet."), ("Lance Open Codex ce soir.", "OpenCode", "Lance Open Codex ce soir."),
        ("Le logo est sur Cloudflare Images.", "Cloudflare Pages", "Le logo est sur Cloudflare Images."),
        // Le bon nom, dit ou mal entendu.
        ("Lance Open Codex sur le projet.", "OpenCodex", "Lance OpenCodex sur le projet."), ("Lance opencodexe sur le projet.", "OpenCodex", "Lance OpenCodex sur le projet."),
        ("Le site est sur Cloudfare Pages.", "Cloudflare Pages", "Le site est sur Cloudflare Pages."),
    ])
    func aNameThatSharesAWordIsAnotherName(said: String, term: String, written: String) {
        #expect(apply(said, [term]) == written)
    }

    @Test func inEnglish() {
        #expect(apply("We host it on versel.", ["Vercel"], english: true) == "We host it on Vercel.")
        #expect(apply("We moved the linear model to linear.", ["Linear"], english: true) == "We moved the linear model to linear.")
    }
}
