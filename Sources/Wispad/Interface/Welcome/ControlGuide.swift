import Foundation
import SwiftUI
import WispadCore

/// Le chemin de l'accès aux autres apps, qui change avec macOS.
enum ControlGuide {
    /// Une demande du système, puis un interrupteur dans Accessibilité.
    case toggle
    /// macOS 27.0 à 27.2 : même interrupteur, volet renommé.
    case renamedToggle
    /// Depuis macOS 27.3 : une app s'ajoute à la main, en passant deux avertissements.
    case overrides

    static let current: ControlGuide = {
        if #available(macOS 27.3, *) { return .overrides }
        if #available(macOS 27, *) { return .renamedToggle }
        return .toggle
    }()

    func steps(_ labels: SystemLabels) -> [LocalizedStringKey] {
        switch self {
        case .toggle:
            return ["Clique sur **Ouvrir Réglages Système** dans la fenêtre de macOS.", "Active **Wispad** dans la liste."]
        case .renamedToggle:
            return ["Active **Wispad** dans la liste qui s'ouvre.", "Confirme avec ton mot de passe."]
        case .overrides:
            return ["Clique sur **+**, puis sur **Wispad** sous « \(labels.recentlyRequested) ».",
                    "Choisis **\(labels.override)**, à gauche. Pas le bouton bleu.",
                    "Fais défiler et clique sur chaque **OK**, puis sur « \(labels.confirm) »."]
        }
    }
}

extension ControlGuide {
    /// Accès limité à quelques apps : macOS ne propose pas de l'élargir, il faut l'enlever puis le redonner.
    static func widening(_ labels: SystemLabels) -> [LocalizedStringKey] {
        ["Sélectionne **Wispad** dans la liste, puis clique sur **−**.",
         "Clique sur **+** et ajoute-le de nouveau.",
         "Cette fois, choisis **\(labels.override)**."]
    }

    /// Lecture du clavier refusée à une ancienne version : macOS s'en souvient.
    static func listening(_ labels: SystemLabels) -> [LocalizedStringKey] {
        ["Dans « \(labels.inputMonitoring) », active **Wispad**.", "Reviens ici et relance Wispad."]
    }
}

/// Les mots exacts de Réglages Système, dans la langue du Mac : les siens s'ils se lisent, sinon ceux de macOS 27.3.
struct SystemLabels: Equatable, Sendable {
    var recentlyRequested: String
    var override: String
    var chooseApps: String
    var confirm: String
    var inputMonitoring: String

    static let french = SystemLabels(recentlyRequested: "Demande récente", override: "Ignorer les protections système",
                                     chooseApps: "Choisir des apps", confirm: "Permettre d’ignorer les protections du système et des apps",
                                     inputMonitoring: "Surveillance de l’entrée")
    static let english = SystemLabels(recentlyRequested: "Recently Requested", override: "Override System Protections",
                                      chooseApps: "Choose Apps", confirm: "Allow System & App Protection Override",
                                      inputMonitoring: "Input Monitoring")

    static let current: SystemLabels = {
        let languages = CFPreferencesCopyAppValue("AppleLanguages" as CFString, kCFPreferencesAnyApplication) as? [String]
            ?? Locale.preferredLanguages
        let table = URL(fileURLWithPath: "/System/Library/ExtensionKit/Extensions/SecurityPrivacyExtension.appex/Contents/Resources/Localizable.loctable")
        return read(try? NSDictionary(contentsOf: table, error: ()) as? [String: Any], languages: languages)
    }()

    /// `table` : textes par langue, puis par clé, comme Apple les range.
    static func read(_ table: [String: Any]?, languages: [String]) -> SystemLabels {
        let known = languages.first?.hasPrefix("fr") == true ? french : english
        guard let table, let language = Bundle.preferredLocalizations(from: Array(table.keys), forPreferences: languages).first,
              let words = table[language] as? [String: Any] else { return known }
        func word(_ key: String, _ fallback: String) -> String { (words[key] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? fallback }
        return SystemLabels(recentlyRequested: word("ACCESSIBILITY_ADD_MENU_RECENTLY_REQUESTED", known.recentlyRequested),
                            override: word("ACCESSIBILITY_ADD_BYPASS", known.override),
                            chooseApps: word("ACCESSIBILITY_ADD_CHOOSE_APPS", known.chooseApps),
                            confirm: word("ACCESSIBILITY_BYPASS_ALLOW", known.confirm),
                            inputMonitoring: word("LISTEN_EVENT", known.inputMonitoring))
    }
}

/// Les gestes à faire dans Réglages Système, numérotés.
struct GuideSteps: View {
    var steps: [LocalizedStringKey]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(steps.indices, id: \.self) { index in
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text(verbatim: "\(index + 1)")
                        .font(.display(13))
                        .monospacedDigit()
                        .foregroundStyle(Palette.voice)
                        .frame(width: 14, alignment: .leading)
                    Text(steps[index])
                        .font(.system(size: 13.5))
                        .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
            }
        }
    }
}

/// La fenêtre de macOS 27.3 où l'on se trompe de bouton : le bleu, proposé d'office, laisse Wispad sourd.
struct OverrideChoice: View {
    var labels: SystemLabels
    var width: CGFloat = 324

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(spacing: 8) {
                Image(nsImage: NSApp?.applicationIconImage ?? NSImage()).resizable().frame(width: 34, height: 34)
                line(150)
                line(210)
                line(184)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 18)
            Hairline()
            HStack(spacing: 4) {
                button(labels.override, filled: false)
                    .overlay {
                        RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Palette.voice, lineWidth: 2.5).padding(-4)
                    }
                Spacer(minLength: 4)
                button(labels.chooseApps, filled: true).opacity(0.45)
            }
            .padding(13)
        }
        .frame(width: width)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Palette.sheet))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Palette.hairline))
        .shadow(color: .black.opacity(0.1), radius: 18, y: 8)
        .accessibilityHidden(true)
    }

    private func line(_ width: CGFloat) -> some View {
        Capsule().fill(.primary.opacity(0.09)).frame(width: width, height: 6)
    }

    private func button(_ title: String, filled: Bool) -> some View {
        Text(title)
            .font(.system(size: 11 * min(1, width / 324), weight: .medium))
            .foregroundStyle(filled ? .white : .primary)
            .lineLimit(1)
            .minimumScaleFactor(0.6)
            .padding(.horizontal, 9 * min(1, width / 324))
            .frame(height: 22)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(filled ? Color(nsColor: .systemBlue) : .primary.opacity(0.09)))
    }
}
