import WispadCore

/// WispadCore dit pourquoi une combinaison est refusée, l'app l'écrit.
enum ShortcutText {
    static func message(for problem: PasteShortcutProblem, shortcut: String) -> String {
        switch problem {
        case .modifierOnly:
            return String(localized: "Ajoute une touche aux modificateurs, par exemple ⌃⌥V.")
        case .functionKey:
            return String(localized: "fn est réservée à la dictée : choisis une combinaison sans fn.")
        case .escape:
            return String(localized: "Échap sert à annuler : choisis une autre touche.")
        case .needsModifier:
            return String(localized: "Ajoute ⌃, ⌥ ou ⌘ : seule, cette touche écrirait un caractère.")
        case .commandOnly:
            return String(localized: "⌘ avec une seule touche sert aux menus des apps : ajoute ⌃ ou ⌥.")
        case .sameAsDictation:
            return String(localized: "\(shortcut) est déjà le raccourci de dictée.")
        case .sameAsPaste:
            return String(localized: "\(shortcut) est déjà le raccourci de « Coller la dernière dictée ».")
        case .system:
            return String(localized: "\(shortcut) est déjà pris par macOS (Réglages Système › Clavier › Raccourcis).")
        case .reserved(let use):
            return String(localized: "\(shortcut) est déjà pris : \(useName(use)).")
        }
    }

    static func useName(_ use: PasteShortcutRules.Use) -> String {
        switch use {
        case .paste: return String(localized: "coller")
        case .pastePlain: return String(localized: "coller sans mise en forme")
        case .finderMove: return String(localized: "déplacer dans le Finder")
        case .copy: return String(localized: "copier")
        case .cut: return String(localized: "couper")
        case .undo: return String(localized: "annuler")
        case .selectAll: return String(localized: "tout sélectionner")
        case .quit: return String(localized: "quitter l'app")
        case .closeWindow: return String(localized: "fermer la fenêtre")
        case .hide: return String(localized: "masquer l'app")
        case .minimize: return String(localized: "réduire la fenêtre")
        case .appSwitcher: return String(localized: "changer d'app")
        case .spotlight: return "Spotlight"
        case .inputSource: return String(localized: "changer de source de saisie")
        case .emoji: return String(localized: "emojis et symboles")
        case .screenshot: return String(localized: "capture d'écran")
        case .lockScreen: return String(localized: "verrouiller l'écran")
        case .fullScreen: return String(localized: "plein écran")
        case .forceQuit: return String(localized: "forcer à quitter")
        case .dock: return String(localized: "afficher ou masquer le Dock")
        }
    }
}
