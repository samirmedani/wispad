import SwiftUI
import WispadCore

/// Comment Wispad écrit ce qu'il entend. Les choix se lisent tels qu'ils seront écrits.
struct WritingPane: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        SettingsPage(pane: .writing) {
            WritingSample()
            if hasGrammar, model.settings.language != .english { agreement }
            SettingGroup(String(localized: "Mise en page")) {
                if hasGrammar {
                    SettingToggle(String(localized: "Listes"),
                                  String(localized: "Une énumération devient une liste. Tu peux aussi dire « première puce » ou « nouveau paragraphe »."),
                                  isOn: model.setting(\.structureDictation))
                } else if model.proofreads {
                    SettingToggle(String(localized: "Listes"), String(localized: "Une énumération devient une liste."),
                                  isOn: model.setting(\.structureDictation))
                }
                SettingToggle(String(localized: "Paragraphes"),
                              model.proofreads ? String(localized: "Une longue dictée passe à la ligne à chaque changement d'idée.")
                                  : String(localized: "Une longue dictée passe à la ligne quand tu marques une vraie pause ou que tu changes de sujet."),
                              isOn: model.setting(\.autoParagraphs))
            }
            if hasGrammar {
                DatesGroup()
                NumbersGroup()
            }
            ToneGroup()
            if hasGrammar { rewriting }
        }
    }

    /// Dates, nombres, accords et consignes n'existent qu'en français et en anglais, que l'automatique peut entendre.
    static func hasGrammar(_ language: DictationLanguage) -> Bool { language.hasGrammar || language == .auto }
    private var hasGrammar: Bool { Self.hasGrammar(model.settings.language) }

    /// En tête : rien dans la voix ne le dit, la personne doit le voir.
    private var agreement: some View {
        SettingGroup(String(localized: "Quand tu parles de toi")) {
            SettingRow(String(localized: "Tu es"), model.settings.speakerAgreement.example) {
                Segments(selection: model.setting(\.speakerAgreement), options: [.masculine, .feminine, .asHeard], title: \.title)
            }
        }
    }

    /// Ce que seul un modèle de langue sait faire.
    private var rewriting: some View {
        SettingGroup(String(localized: "Réécrire à la voix")) {
            if model.proofreads {
                SettingToggle(String(localized: "Transformer le texte sélectionné"),
                              String(localized: "Sélectionne, puis dicte la consigne : « reformule plus poliment », « traduis en anglais », « plus court »."),
                              isOn: model.setting(\.selectionCommands))
            } else {
                SettingRow(String(localized: "Avec une relecture"),
                           String(localized: "Traduire ou reformuler une sélection à la voix.")) {
                    Button("Choisir un modèle") { model.setDisplayChoice(\.settingsPane, .engines) }.buttonStyle(.quiet)
                }
            }
        }
    }
}

extension SpeakerAgreement {
    var title: String {
        switch self {
        case .asHeard: return String(localized: "Selon la phrase")
        case .feminine: return String(localized: "Femme")
        case .masculine: return String(localized: "Homme")
        }
    }

    /// Ce que le choix écrira.
    var example: String {
        switch self {
        case .asHeard: return String(localized: "« Allé » et « allée » sonnent pareil : Wispad ne peut pas le deviner, à toi de choisir.")
        case .feminine: return String(localized: "Wispad écrit « je suis allée », « je suis contente », « ça m'a énervée ».")
        case .masculine: return String(localized: "Wispad écrit « je suis allé », « je suis content », « ça m'a énervé ».")
        }
    }
}

// MARK: - Dates et heures

private struct DatesGroup: View {
    @Environment(AppModel.self) private var model
    @State private var tuning = false

    var body: some View {
        let format = model.settings.dateFormat
        let english = model.settings.language == .english
        SettingGroup(String(localized: "Dates et heures")) {
            SettingRow(String(localized: "Dates")) {
                Picker("Dates", selection: writing) {
                    ForEach(DateWriting.choices(english: english), id: \.self) { Text(verbatim: $0.sample(format, english: english)).tag($0) }
                }
            }
            if format.order != .iso, !format.monthInWords {
                if tuning || isTuned {
                    SettingRow(String(localized: "Séparateur")) {
                        Segments(selection: model.setting(\.dateFormat.separator), options: DictationDateFormat.Separator.allCases) {
                            $0 == .space ? String(localized: "espace") : $0.character
                        }
                    }
                    SettingRow(String(localized: "Année")) {
                        Segments(selection: model.setting(\.dateFormat.fourDigitYear), options: [true, false]) { $0 ? "2026" : "26" }
                    }
                    SettingRow(String(localized: "Premiers jours du mois")) {
                        Segments(selection: model.setting(\.dateFormat.leadingZero), options: [true, false]) { $0 ? "03" : "3" }
                    }
                } else {
                    SettingMore(String(localized: "Régler le séparateur, l'année et les zéros")) { tuning = true }
                }
            }
            if !english {
                SettingRow(String(localized: "Heures")) {
                    Segments(selection: clock, options: ClockWriting.allCases) { $0.sample }
                }
            }
            if model.settings.language != .french, format.clock != .twelveHour || english {
                SettingRow(english ? String(localized: "Heures") : String(localized: "Heures en anglais")) {
                    Segments(selection: englishClock, options: [false, true]) { $0 ? "14:30" : "2:30 PM" }
                }
            }
        }
    }

    private var isTuned: Bool {
        let format = model.settings.dateFormat, plain = DictationDateFormat()
        return format.separator != plain.separator || format.fourDigitYear != plain.fourDigitYear || format.leadingZero != plain.leadingZero
    }

    private var writing: Binding<DateWriting> {
        Binding(get: { DateWriting(model.settings.dateFormat, english: model.settings.language == .english) }, set: { choice in
            model.settings.dateFormat.order = choice.order
            model.settings.dateFormat.monthInWords = choice.inWords
            model.saveSettings()
        })
    }

    private var clock: Binding<ClockWriting> {
        Binding(get: { ClockWriting(model.settings.dateFormat) }, set: { choice in
            choice.apply(to: &model.settings.dateFormat)
            model.saveSettings()
        })
    }

    private var englishClock: Binding<Bool> {
        Binding(get: { model.settings.dateFormat.clock == .twentyFourHour }, set: { onTwentyFour in
            model.settings.dateFormat.clock = onTwentyFour ? .twentyFourHour : .byLanguage
            model.saveSettings()
        })
    }
}

/// Une façon d'écrire une date : l'ordre, et le mois en lettres ou en chiffres.
struct DateWriting: Hashable {
    var order: DictationDateFormat.Order
    var inWords: Bool

    init(order: DictationDateFormat.Order, inWords: Bool) {
        self.order = order
        self.inWords = inWords
    }

    /// Le mois en lettres n'a qu'un ordre en français : « 24 octobre 2026 ».
    init(_ format: DictationDateFormat, english: Bool) {
        self.init(order: format.monthInWords && (!english || format.order == .iso) ? .dayMonthYear : format.order, inWords: format.monthInWords)
    }

    static func choices(english: Bool) -> [DateWriting] {
        let digits = [DateWriting(order: .dayMonthYear, inWords: false), DateWriting(order: .monthDayYear, inWords: false), DateWriting(order: .iso, inWords: false)]
        let words = english ? [DateWriting(order: .monthDayYear, inWords: true), DateWriting(order: .dayMonthYear, inWords: true)]
            : [DateWriting(order: .dayMonthYear, inWords: true)]
        return digits + words
    }

    func sample(_ format: DictationDateFormat, english: Bool) -> String {
        var format = format
        (format.order, format.monthInWords) = (order, inWords)
        return format.date(day: 24, month: 10, year: 2026, english: english)
    }
}

/// Une façon d'écrire l'heure en français.
enum ClockWriting: CaseIterable, Hashable {
    case compact, spaced, colon, twelveHour

    init(_ format: DictationDateFormat) {
        guard format.clock != .twelveHour else {
            self = .twelveHour
            return
        }
        switch format.timeStyle {
        case .compact: self = .compact
        case .spaced: self = .spaced
        case .colon: self = .colon
        }
    }

    func apply(to format: inout DictationDateFormat) {
        switch self {
        case .compact: format.timeStyle = .compact
        case .spaced: format.timeStyle = .spaced
        case .colon: format.timeStyle = .colon
        case .twelveHour: format.clock = .twelveHour
        }
        if self != .twelveHour, format.clock == .twelveHour { format.clock = .byLanguage }
    }

    var sample: String {
        var format = DictationDateFormat(clock: .twentyFourHour)
        apply(to: &format)
        return format.time(hour: 14, minute: 30, english: false)
    }
}

// MARK: - Nombres

private struct NumbersGroup: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let english = model.settings.language == .english
        SettingGroup(String(localized: "Nombres")) {
            SettingRow(String(localized: "Petits nombres")) {
                Segments(selection: model.setting(\.numberFormat.smallNumbersInWords), options: [true, false]) {
                    english ? ($0 ? "three times" : "3 times") : ($0 ? "trois fois" : "3 fois")
                }
            }
            SettingRow(String(localized: "Montants et unités")) {
                Segments(selection: model.setting(\.numberFormat.symbols), options: [true, false]) {
                    DictationNumberFormat(symbols: $0).samples(english: english)[3]
                }
            }
            SettingRow(String(localized: "Milliers")) {
                Segments(selection: thousands, options: english ? DictationNumberFormat.Thousands.allCases : [.byLanguage, .none]) {
                    var amount = DictationNumberFormat(thousands: $0, symbols: true).samples(english: english)[0]
                    amount.removeAll { $0 == "€" }
                    return amount.trimmingCharacters(in: .whitespaces)
                }
            }
        }
    }

    /// En français, « selon la langue » et « espace » s'écrivent pareil.
    private var thousands: Binding<DictationNumberFormat.Thousands> {
        let stored = model.setting(\.numberFormat.thousands)
        guard model.settings.language != .english else { return stored }
        return Binding(get: { stored.wrappedValue == .none ? .none : .byLanguage }, set: { stored.wrappedValue = $0 })
    }
}

// MARK: - Ton

private struct ToneGroup: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        SettingGroup(String(localized: "Ton"),
                     note: String(localized: "Détendu garde tes tournures : « je pense pas ». Naturel rétablit la grammaire. Soigné écrit « tu as » plutôt que « t'as ». Tes mots et ton sens ne changent jamais.")) {
            ForEach(Self.kinds, id: \.self) { kind in
                SettingRow(kind.title, kind.examples) {
                    Segments(selection: tone(kind), options: [.casual, .natural, .polished], title: \.title)
                }
            }
        }
    }

    private static let kinds: [UsageKind] = [.messaging, .email, .social, .writing, .notes, .development, .browser, .other]

    private func tone(_ kind: UsageKind) -> Binding<DictationTone> {
        Binding(get: { model.tone(kind: kind) }, set: { tone in
            model.settings.tones[kind.rawValue] = tone == DictationTone.defaultTone(for: kind) ? nil : tone
            model.saveSettings()
        })
    }
}

extension DictationTone {
    var title: String {
        switch self {
        case .natural: return String(localized: "Naturel")
        case .polished: return String(localized: "Soigné")
        case .casual: return String(localized: "Détendu")
        }
    }
}

extension UsageKind {
    var title: String {
        switch self {
        case .email: return String(localized: "E-mails")
        case .messaging: return String(localized: "Messages")
        case .social: return String(localized: "Réseaux sociaux")
        case .writing: return String(localized: "Documents")
        case .notes: return String(localized: "Notes")
        case .development: return String(localized: "Code et terminal")
        case .browser: return String(localized: "Autres sites")
        case .other: return String(localized: "Autres apps")
        }
    }

    /// Apps et sites reconnus, pour savoir de quoi il s'agit.
    var examples: String? {
        switch self {
        case .email: return "Mail, Outlook, Gmail"
        case .messaging: return "Messages, WhatsApp, Slack"
        case .social: return "X, LinkedIn, Reddit"
        case .writing: return "Pages, Word, Google Docs"
        case .notes: return "Notes, Notion, Obsidian"
        case .development: return "Xcode, VS Code, Terminal"
        case .browser, .other: return nil
        }
    }
}
