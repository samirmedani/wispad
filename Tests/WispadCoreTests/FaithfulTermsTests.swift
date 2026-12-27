import Foundation
import Testing
@testable import WispadCore

/// Un mot du dictionnaire n'en remplace un autre que s'il lui ressemble : écouter le dictionnaire n'est pas y piocher.
@Suite struct FaithfulTermsTests {
    private func checked(_ said: String, _ written: String, _ dictionary: [String], context: String? = nil) -> String {
        FidelityGuard.check(transcript: said, corrected: written, context: context, dictionary: dictionary)
    }

    @Test func aDictionaryTermDoesNotReplaceAWordThatSoundsDifferent() {
        #expect(checked("Le rendu de la page passe par FreeJS depuis hier soir.", "Le rendu de la page passe par Firecrawl depuis hier soir.", ["Firecrawl"])
            == "Le rendu de la page passe par FreeJS depuis hier soir.")
        #expect(checked("On anime le logo avec FreeJS. Ensuite, Firecrawl lit les pages du site.",
                        "On anime le logo avec Firecrawl. Ensuite, Firecrawl lit les pages du site.", ["Firecrawl"])
            == "On anime le logo avec FreeJS. Ensuite, Firecrawl lit les pages du site.")
        #expect(checked("Je prépare une update de la boutique pour ce soir.", "Je prépare une MAJ de la boutique pour ce soir.", ["MAJ"])
            == "Je prépare une update de la boutique pour ce soir.")
    }

    @Test func aSynonymOrAnAcronymNeverReplacesASaidWord() {
        for written in ["MAJ", "mise à jour"] {
            #expect(checked("Je prépare une update de la boutique pour ce soir.", "Je prépare une \(written) de la boutique pour ce soir.", [])
                == "Je prépare une update de la boutique pour ce soir.")
        }
    }

    /// « Open » en commun ne suffit pas : la relecture écrivait « OpenCodex » pour « Open Code » et pour « OpenBot ».
    @Test(arguments: [("open code", "OpenCodex"), ("Open Code", "OpenCodex"), ("OpenCode", "OpenCodex"), ("OpenBot", "OpenCodex"), ("open bot", "OpenCodex"),
                      ("Open Codex", "OpenCode"), ("DeepBuild", "DeepBot"), ("git", "GitHub")])
    func aDictionaryTermDoesNotReplaceANameThatSharesAWord(heard: String, term: String) {
        let said = "Pour ce projet, on branche \(heard) sur la page du menu."
        #expect(checked(said, said.replacingOccurrences(of: heard, with: term), [term]) == said)
        let twice = "Pourquoi tu as mis \(heard) ? Tu es obligé de mettre \(heard) pour ça ?"
        #expect(checked(twice, twice.replacingOccurrences(of: heard, with: term), [term]) == twice)
        #expect(checked("Ouvre \(heard).", "Ouvre \(term).", [term]) == "Ouvre \(heard).")
    }

    @Test func aDictionaryTermStillFixesAWordThatSoundsLikeIt() {
        for (heard, term) in [("Faire Crawl", "Firecrawl"), ("Fire Crowl", "Firecrawl"), ("versel", "Vercel"), ("Free JS", "Three.js"), ("super bass", "Supabase"),
                              ("ci air aime", "CRM"), ("cloude", "Claude"), ("sidence", "Seedance"), ("kouenne", "Qwen"),
                              ("Open Codex", "OpenCodex"), ("open kodex", "OpenCodex"), ("cloud code", "Claude Code"), ("Grogbot", "GrokBot"), ("open eye", "OpenAI"),
                              ("revenue cap", "RevenueCat"), ("git up", "GitHub"), ("super base", "Supabase"), ("Godbase", "NodeBase")] {
            let said = "Pour ce projet, on branche \(heard) sur la page du menu.", written = said.replacingOccurrences(of: heard, with: term)
            let kept = checked(said, written, [term])
            #expect(kept == written, "\(heard) → \(term)")
        }
    }
}
