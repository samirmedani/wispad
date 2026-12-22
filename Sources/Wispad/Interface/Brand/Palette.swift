import AppKit
import SwiftUI

/// Couleurs de Wispad. Une règle : la couleur, c'est la voix ; le texte reste en noir et blanc.
enum Palette {
    /// Vermillon : ce qui est dit (le trait, l'écoute, l'action principale).
    static let voice = dynamic(light: (0.885, 0.262, 0.145), dark: (0.98, 0.38, 0.24))
    /// Le même vermillon sur l'encre de la bulle, quelle que soit l'apparence du Mac.
    static let voiceOnInk = fixed(0.98, 0.36, 0.22)
    /// Fond vermillon des grands écrans de la marque, avec du blanc dessus.
    static let voiceField = fixed(0.87, 0.25, 0.135)
    /// Fond pâle derrière un mot changé ou une sélection.
    static let voiceWash = dynamic(light: (1.0, 0.915, 0.89), dark: (0.29, 0.125, 0.085))

    /// À surveiller : micro coupé, relais, texte non collé.
    static let caution = dynamic(light: (0.76, 0.46, 0.0), dark: (1.0, 0.74, 0.27))
    static let cautionOnInk = fixed(1.0, 0.74, 0.27)

    /// Papier : fond des écrans où l'on lit.
    static let paper = dynamic(light: (0.985, 0.987, 0.98), dark: (0.085, 0.078, 0.075))
    /// Feuille posée sur le papier.
    static let sheet = dynamic(light: (1, 1, 1), dark: (0.125, 0.117, 0.113))
    /// Encre : la bulle, les boutons.
    static let ink = fixed(0.075, 0.069, 0.066)
    /// Grands titres sur le papier : encre pleine, ou blanc franc en sombre.
    static let title = dynamic(light: (0.075, 0.069, 0.066), dark: (0.975, 0.97, 0.965))
    static let hairline = Color.primary.opacity(0.09)
    /// Texte discret qui reste lisible : heures, noms d'apps, légendes. Plus soutenu si macOS augmente le contraste.
    static let faint = Color(nsColor: NSColor(name: nil) { appearance in
        let dark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let strong = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        return (dark ? NSColor.white : .black).withAlphaComponent(strong ? 0.78 : 0.5)
    })

    private static func fixed(_ red: Double, _ green: Double, _ blue: Double) -> Color {
        Color(.displayP3, red: red, green: green, blue: blue)
    }

    private static func dynamic(light: (Double, Double, Double), dark: (Double, Double, Double)) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let tone = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
            return NSColor(displayP3Red: tone.0, green: tone.1, blue: tone.2, alpha: 1)
        })
    }
}

extension Font {
    /// Voix de la marque dans l'app : San Francisco large et gras, comme l'Archivo du logotype. Titres et grands nombres.
    static func display(_ size: CGFloat, _ weight: Font.Weight = .bold) -> Font {
        .system(size: size, weight: weight).width(.expanded)
    }
    /// Texte dicté : fait pour être relu.
    static let reading = Font.system(size: 14.5)
}

/// Mouvements : vifs quand on agit, souples quand la voix devient du texte. Jamais une attente.
enum Motion {
    static let quick = Animation.snappy(duration: 0.2)
    static let settle = Animation.spring(response: 0.4, dampingFraction: 0.84)
    static let fade = Animation.easeInOut(duration: 0.18)
}
