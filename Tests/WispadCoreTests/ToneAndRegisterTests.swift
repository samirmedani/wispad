import Foundation
import Testing
@testable import WispadCore

/// Ton selon le site et registre de la personne (exemples fictifs).
struct ToneAndRegisterTests {
    private func kind(_ title: String?, app: String = "Google Chrome", bundle: String = "com.google.Chrome") -> UsageKind {
        UsageClassifier.classify(bundleIdentifier: bundle, appName: app, windowTitle: title)
    }

    @Test func theBrowserTitleGivesTheSite() {
        #expect(kind("Accueil / X") == .social)
        #expect(kind("Paul sur X : « On teste la bêta ce soir » / X") == .social)
        #expect(kind("(3) Notifications / X - Google Chrome - Perso") == .social)
        #expect(kind("Fil d'actualité | LinkedIn") == .social)
        #expect(kind("#général | Serveur fictif - Discord") == .messaging)
        #expect(kind("WhatsApp") == .messaging)
        #expect(kind("Boîte de réception (3) - Gmail") == .email)
        #expect(kind("Recette de la pâte à pizza") == .browser)
        #expect(kind("Signal processing basics") == .browser)
        #expect(kind(nil) == .browser)
        // Hors navigateur, le titre ne change rien : l'app décide.
        #expect(kind("Accueil / X", app: "Notes", bundle: "com.apple.Notes") == .notes)
    }

    @Test(arguments: [
        ("Compte rendu - Google Docs", UsageKind.writing), ("Budget 2026 - Google Sheets - Google Chrome - Perso", .writing),
        ("Thèse - Overleaf, éditeur LaTeX en ligne", .writing), ("(12) WhatsApp", .messaging), ("Discord | #général | Atelier", .messaging),
        ("Claire | Microsoft Teams", .messaging), ("Boîte de réception (2) - paul@exemple.fr - Exemple Mail", .email),
        ("Boîte de réception | paul@exemple.fr | Proton Mail", .email), ("Claire (@claire) • Instagram photos and videos", .social),
        ("Accueil • Threads", .social), ("Quel clavier choisir ? : r/macapps", .social), ("Corrige la marge by paul · Pull Request #12 · exemple/app · GitHub", .development),
        // Un article qui parle d'un site n'est pas ce site.
        ("Slack ou Discord pour une petite équipe ? | Le blog", .browser), ("How Gmail filters spam - Example News", .browser),
        ("Les meilleurs threads de la semaine", .browser), ("Reddit entre en bourse - Le Quotidien", .browser),
    ])
    func aSiteIsRecognizedByItsWholeName(title: String, expected: UsageKind) {
        #expect(kind(title) == expected)
    }

    @Test(arguments: [
        ("Microsoft Word", "com.microsoft.Word", UsageKind.writing), ("Slack Beta", "", .messaging), ("iTerm2", "com.googlecode.iterm2", .development),
        ("Code - Insiders", "com.microsoft.VSCodeInsiders", .development), ("Google Chrome Canary", "com.google.Chrome.canary", .browser),
        ("Arc", "company.thebrowser.Browser", .browser), ("PyCharm CE", "com.jetbrains.pycharm.ce", .development), ("メモ", "com.apple.Notes", .notes),
        // Site installé comme une app : son nom compte plus que son navigateur.
        ("Gmail", "com.google.Chrome.app.abcdef", .email),
        // Un bout de mot ne suffit pas.
        ("1Password", "com.1password.1password", .other), ("Minecraft", "com.mojang.minecraftlauncher", .other), ("Search Studio", "com.example.search", .other),
        ("Mailbox Cleaner Pro", "com.example.cleaner", .other), ("Knowledge", "com.example.knowledge", .other), ("Media Player", "com.example.media", .other),
        ("Dictionary", "com.apple.Dictionary", .other), ("", "", .other),
    ])
    func anAppIsRecognizedByItsWholeName(name: String, bundle: String, expected: UsageKind) {
        #expect(UsageClassifier.classify(bundleIdentifier: bundle, appName: name) == expected)
    }

    @Test func eachCategoryHasItsDefaultTone() {
        #expect(DictationTone.defaultTone(for: .social) == .casual)
        #expect(DictationTone.defaultTone(for: .messaging) == .casual)
        #expect(DictationTone.defaultTone(for: .email) == .polished)
        #expect(DictationTone.defaultTone(for: .browser) == .natural)
        #expect(DictationTone.defaultTone(for: .development) == .natural)
    }

    @Test func aCasualWordReplacedByAFormalOneComesBack() {
        #expect(FidelityGuard.check(transcript: "c'est grave dommage pour lui", corrected: "C'est vraiment dommage pour lui.")
                == "C'est grave dommage pour lui.")
        #expect(FidelityGuard.check(transcript: "Ouais mais je pense pas que ça marche", corrected: "Oui, mais je pense pas que ça marche.")
                == "Ouais, mais je pense pas que ça marche.")
        // Ton soigné : la correction peut rendre le mot plus soutenu.
        #expect(FidelityGuard.check(transcript: "c'est grave dommage pour lui", corrected: "C'est vraiment dommage pour lui.",
                                    keepRegister: false) == "C'est vraiment dommage pour lui.")
        // Un « oui » dit reste « oui », un autre mot n'est jamais touché.
        #expect(FidelityGuard.check(transcript: "oui je viens demain", corrected: "Oui, je viens demain.") == "Oui, je viens demain.")
    }

    @Test func theCorrectionKeepsTheRegisterAndPunctuatesSparingly() {
        let french = CorrectionPrompt.system(for: CorrectionRequest(transcript: "x"))
        #expect(french.contains("garde les mots, le sens, l'ordre et le registre de la personne"))
        #expect(french.contains("Jamais de point-virgule"))
        #expect(french.contains("pas de virgule après « Du coup », « Franchement », « Bon », « En vrai » dits d'un trait"))
        #expect(french.contains("« Merci, Paul », « pour rien, quoi »"))
        let english = CorrectionPrompt.system(for: CorrectionRequest(transcript: "x", language: .english))
        #expect(english.contains("keep the speaker's words, meaning, order and register"))
        #expect(french.contains("- ton=détendu : garde « faut », « y a », « t'as »"))
        // 3 novembre 2026 : « en disant » devenu « en lisant », « pourquoi on n'arrive pas » mis à l'inversion.
        #expect(french.contains("même si un mot proche à l'oreille irait aussi"))
        #expect(english.contains("even when a word that sounds close would fit too"))
        #expect(french.contains("Garde « t'as », « on », « c'est les » et la forme des questions."))
    }
}
