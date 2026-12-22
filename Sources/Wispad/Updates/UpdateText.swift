import Foundation
import WispadCore

/// Texte des notes de version : gras, italique, liens et `code` dans la ligne ; le texte brut si le markdown est illisible.
enum ReleaseText {
    static func inline(_ text: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
    }
}

extension ReleaseDigest.Kind {
    /// Nom de la rubrique ; nil pour les points d'avant toute rubrique.
    var title: String? {
        switch self {
        case .new: return String(localized: "Nouveau")
        case .fixed: return String(localized: "Corrigé")
        case .improved: return String(localized: "Amélioré")
        case .other(let title): return title.isEmpty ? nil : title
        }
    }
}

extension UpdateInstaller.Phase {
    /// Avancement, dans la fenêtre de mise à jour.
    var detailText: String {
        switch self {
        case .idle: return ""
        case .downloading(let fraction):
            guard let fraction else { return String(localized: "Téléchargement…") }
            return String(localized: "Téléchargement… \(fraction.formatted(.percent.precision(.fractionLength(0))))")
        case .verifying: return String(localized: "Vérification de la signature…")
        case .waitingForDictation: return String(localized: "Installation dès que la dictée est finie.")
        case .installing: return String(localized: "Installation…")
        case .relaunching: return String(localized: "Relance de Wispad…")
        case .failed(let failure): return failure.message
        }
    }

    /// Part de l'installation déjà faite : le téléchargement en prend l'essentiel.
    var share: Double {
        switch self {
        case .idle, .failed: return 0
        case .downloading(let fraction): return 0.84 * (fraction ?? 0)
        case .verifying: return 0.88
        case .waitingForDictation, .installing: return 0.94
        case .relaunching: return 1
        }
    }
}

extension UpdateFailure {
    /// Message clair de l'échec ; la fenêtre propose aussi la page de la release.
    var message: String {
        switch self {
        case .busy:
            return String(localized: "Un autre Wispad ouvert installe déjà une mise à jour : réessaie quand il aura fini.")
        case .download:
            return String(localized: "Le téléchargement a échoué. Vérifie ta connexion, puis réessaie.")
        case .corrupted:
            return String(localized: "Le fichier téléchargé est incomplet ou modifié : rien n'a été installé.")
        case .diskImage:
            return String(localized: "Le disque de la mise à jour n'a pas pu être ouvert : rien n'a été installé.")
        case .missingApp:
            return String(localized: "Wispad est introuvable dans le disque de la mise à jour : rien n'a été installé.")
        case .notNewer:
            return String(localized: "Cette version n'est pas plus récente que la tienne : rien n'a été installé.")
        case .notRequested:
            return String(localized: "Le disque ne contient pas la version demandée : rien n'a été installé.")
        case .unsupported(.system(let needed)):
            return String(localized: "Cette version demande macOS \(needed.description) ou plus récent : ta version actuelle reste en place.")
        case .unsupported(.processor):
            return String(localized: "Cette version ne marche pas sur le processeur de ce Mac : ta version actuelle reste en place.")
        case .signature:
            return String(localized: "La signature de cette version n'est pas celle de Wispad : rien n'a été installé.")
        case .copy:
            return String(localized: "La copie de la nouvelle version a échoué : rien n'a été remplacé.")
        case .replace:
            return String(localized: "Le remplacement de l'app a échoué : ta version actuelle reste en place.")
        case .relaunch:
            return String(localized: "Wispad est à jour mais n'a pas pu se relancer : quitte-le, puis rouvre-le.")
        }
    }

    /// Faux quand recommencer donnerait la même réponse : ce Mac ne sait pas ouvrir cette version.
    var canRetry: Bool {
        if case .unsupported = self { return false }
        return true
    }
}

extension UpdateInstallObstacle {
    /// Pourquoi Wispad ne se remplace pas ici, et comment en sortir : `movable`, il sait se ranger dans Applications.
    func note(movable: Bool) -> String {
        let way = movable ? String(localized: "Un clic le range dans Applications et le relance ; la mise à jour se fera ensuite en un clic.")
            : String(localized: "La nouvelle version se télécharge depuis la page de la release.")
        switch self {
        case .location(.translocated):
            return String(localized: "Wispad n'a jamais été rangé dans Applications : macOS l'ouvre depuis une copie protégée, impossible à mettre à jour.") + " " + way
        case .location(.diskImage):
            return String(localized: "Wispad est ouvert depuis son disque d'installation, impossible à mettre à jour.") + " " + way
        case .location(.applications):
            return String(localized: "Ton compte ne peut pas modifier le dossier Applications de ce Mac.") + " "
                + (movable ? String(localized: "Un clic range Wispad dans celui de ton compte et le relance ; la mise à jour se fera ensuite en un clic.") : way)
        case .location(.userApplications), .location(.elsewhere):
            return String(localized: "Ton compte ne peut pas modifier le dossier où se trouve Wispad.") + " " + way
        case .developmentBuild, .noDiskImage, .unsigned:
            return String(localized: "Cette version s'installe depuis la page de la release.")
        }
    }
}
