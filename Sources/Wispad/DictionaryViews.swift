import SwiftUI
import AppKit
import WispadCore

// MARK: - Dictionnaire

struct DictionaryView: View {
    @Environment(AppModel.self) private var model
    @State private var term = ""
    @State private var search = ""
    @FocusState private var focused: Bool
    /// Entrées ajoutées (ou retrouvées) depuis l'ouverture de l'écran : en tête de liste, la plus récente d'abord.
    @State private var justAdded: [String] = []
    /// Entrée surlignée un instant après l'ajout, pour que l'œil la trouve.
    @State private var highlighted: String?
    /// Ce qui s'est passé au dernier ajout, sous le champ.
    @State private var addNotice: AddNotice?

    private struct AddNotice: Equatable {
        var text: String
        var symbol: String
        var tint: Color
    }

    private var origin: DictionaryFilter { model.settings.dictionaryOriginFilter }
    private var period: DictionaryPeriod { model.settings.dictionaryPeriod }
    private var sort: DictionarySort { model.settings.dictionarySort }
    /// Mots, noms et expressions dans une seule liste : une expression se lit sur toute la largeur de sa colonne.
    private var sectionEntries: [DictionaryEntry] { model.dictionary }

    var body: some View {
        ScreenScroll {
            ScreenHeader(title: String(localized: "Dictionnaire"), subtitle: String(localized: "Les noms, marques et expressions que Wispad doit reconnaître. Il en apprend aussi tout seul."))
            VStack(alignment: .leading, spacing: 16) {
                if !model.dictionaryInsights.suggestions.isEmpty {
                    DictionarySuggestionsCard(suggestions: model.dictionaryInsights.suggestions)
                        .transition(.opacity)
                }
                VStack(alignment: .leading, spacing: 6) {
                    addField
                    if let addNotice {
                        Label(addNotice.text, systemImage: addNotice.symbol)
                            .font(.system(size: 12))
                            .foregroundStyle(addNotice.tint)
                            .padding(.leading, 14)
                            .transition(.opacity)
                            .accessibilityAddTraits(.updatesFrequently)
                    }
                }
                .animation(Theme.spring, value: addNotice)
                dictionaryTable
            }
            .frame(maxWidth: 660, alignment: .leading)
            .animation(Theme.spring, value: model.dictionaryInsights.suggestions.map(\.id))
            Label("Ces termes aident ton fournisseur à mieux te comprendre.", systemImage: "info.circle")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .help("Ces termes sont envoyés comme indices au fournisseur choisi, puis relus par la correction.")
        }
        // Suggestions et usage suivent l'historique, le dictionnaire et les refus, calculés hors du fil principal.
        .task(id: model.insightsInputsRevision) { model.refreshDictionaryInsights() }
    }

    private var addField: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: "plus")
                .foregroundStyle(.secondary)
            // Un mot ou une expression : le champ grandit avec le texte (Option-Retour pour une nouvelle ligne).
            TextField("Ajouter un mot, un nom ou une expression…", text: $term, axis: .vertical)
                .textFieldStyle(.plain)
                .lineLimit(1...5)
                .focused($focused)
                .onSubmit(add)
            Button("Ajouter", action: add)
                .buttonStyle(.borderedProminent)
                .controlSize(.regular)
                .disabled(term.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .font(.system(size: 13))
        .padding(.leading, 14)
        .padding(.trailing, 8)
        .padding(.vertical, 8)
        .frame(minHeight: 46)
        .card(radius: 12)
        .overlay(RoundedRectangle(cornerRadius: 12)
            .strokeBorder(Theme.accent.opacity(focused ? 0.55 : 0), lineWidth: 1.5))
    }

    private var dictionaryTable: some View {
        let usage = model.dictionaryInsights.usage
        let entries = DictionaryEntry.pinned(
            origin.matchingEntries(in: sectionEntries, period: period, search: search, sort: sort, usage: usage),
            first: justAdded
        )
        return VStack(spacing: 0) {
            originFilters
                .padding(12)
            Divider()
            searchAndPeriod
                .padding(14)
            tableHeader
            if sectionEntries.isEmpty {
                EmptyState(symbol: "character.book.closed", title: String(localized: "Ton dictionnaire est vide"),
                           message: String(localized: "Ajoute les noms ou expressions à mieux reconnaître. Wispad en apprendra aussi en t'écoutant."))
            } else if entries.isEmpty {
                VStack(spacing: 10) {
                    Text("Aucune entrée ne correspond à ces filtres.")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                    Button("Réinitialiser les filtres", action: resetFilters)
                        .buttonStyle(.borderless)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 34)
            } else {
                LazyVStack(spacing: 0) {
                    ForEach(entries) { entry in
                        DictionaryRow(entry: entry, usage: usage[entry.id] ?? 0) { model.deleteTerm(entry) }
                            .background(highlighted == entry.id ? Theme.accent.opacity(0.14) : .clear)
                            .animation(.easeOut(duration: 0.6), value: highlighted)
                        Divider().padding(.horizontal, 16)
                    }
                }
            }
            HStack {
                Text("\(entries.count) sur \(sectionEntries.count) entrées")
                    .foregroundStyle(.secondary)
                Spacer()
                if origin != .all || period != .all || !search.isEmpty {
                    Button("Réinitialiser les filtres", action: resetFilters)
                        .buttonStyle(.borderless)
                }
            }
            .font(.system(size: 11))
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        .frame(maxWidth: .infinity)
        .card()
    }

    private var originFilters: some View {
        HStack(spacing: 6) {
            ForEach(DictionaryFilter.allCases, id: \.self) { filter in
                let selected = origin == filter
                let count = sectionEntries.filter(filter.includes).count
                Button { model.setDisplayChoice(\.dictionaryOriginFilter, filter) } label: {
                    VStack(alignment: .leading, spacing: 5) {
                        HStack(spacing: 5) {
                            Image(systemName: filter.symbol)
                                .font(.system(size: 11))
                                .foregroundStyle(filter.tint)
                            Text(count, format: .number)
                                .font(.system(size: 18, weight: .semibold))
                                .monospacedDigit()
                        }
                        Text(filter.label)
                            .font(.system(size: 11, weight: selected ? .semibold : .medium))
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                    }
                    .foregroundStyle(selected ? filter.tint : .secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 10)
                    .background(RoundedRectangle(cornerRadius: 9)
                        .fill(selected ? filter.tint.opacity(0.12) : .clear))
                    .overlay(RoundedRectangle(cornerRadius: 9)
                        .strokeBorder(selected ? filter.tint.opacity(0.35) : .clear))
                    .contentShape(Rectangle())
                }
                .buttonStyle(HoverButtonStyle(treatment: .row))
                .accessibilityLabel("\(filter.label), \(count) entrées")
                .accessibilityAddTraits(selected ? .isSelected : [])
                .help(filter == .unknown ? String(localized: "L'origine de ces anciens mots n'a pas été enregistrée.") : filter.label)
            }
        }
    }

    private var searchAndPeriod: some View {
        HStack(spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField(String(localized: "Rechercher…"), text: $search)
                    .textFieldStyle(.plain)
                if !search.isEmpty {
                    Button { search = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                        .help("Effacer la recherche")
                        .accessibilityLabel("Effacer la recherche")
                }
            }
            .padding(.horizontal, 10)
            .frame(height: 32)
            .background(RoundedRectangle(cornerRadius: 7).fill(Theme.subtleFill))
            Picker("Date d'ajout", selection: Binding(
                get: { period }, set: { model.setDisplayChoice(\.dictionaryPeriod, $0) }
            )) {
                ForEach(DictionaryPeriod.allCases, id: \.self) { value in
                    Text(value.label).tag(value)
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .frame(width: 150)
            .help("Filtrer par date d'ajout")
        }
        .font(.system(size: 12))
    }

    private var tableHeader: some View {
        HStack(spacing: 12) {
            sortHeader(String(localized: "Terme"), column: .term)
                .frame(maxWidth: .infinity, alignment: .leading)
            sortHeader(String(localized: "Origine"), column: .origin)
                .frame(width: DictionaryColumns.origin, alignment: .leading)
            sortHeader(String(localized: "Ajouté le"), column: .date)
                .frame(width: DictionaryColumns.date, alignment: .leading)
            sortHeader(String(localized: "Dictées"), column: .usage)
                .frame(width: DictionaryColumns.usage, alignment: .trailing)
                .help("Nombre de dictées où le terme apparaît")
            Color.clear.frame(width: DictionaryColumns.actions, height: 1)
        }
        .font(.system(size: 11, weight: .semibold))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
        .background(Theme.subtleFill.opacity(0.7))
    }

    private func sortHeader(_ title: String, column: DictionarySort.Column) -> some View {
        let selected = sort.column == column
        return Button { model.setDisplayChoice(\.dictionarySort, sort.selecting(column)) } label: {
            HStack(spacing: 4) {
                Text(title)
                Image(systemName: selected ? (sort.ascending ? "arrow.up" : "arrow.down") : "arrow.up.arrow.down")
                    .font(.system(size: 9, weight: .semibold))
                    .opacity(selected ? 1 : 0.4)
            }
            .foregroundStyle(selected ? Color.primary : .secondary)
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(HoverButtonStyle(treatment: .quiet, tint: .primary))
        .accessibilityLabel(title)
        .accessibilityValue(selected ? (sort.ascending ? String(localized: "Tri croissant") : String(localized: "Tri décroissant")) : String(localized: "Non trié"))
        .help("Cliquer pour trier, puis inverser l’ordre")
    }

    private func resetFilters() {
        search = ""
        model.setDisplayChoice(\.dictionaryOriginFilter, .all)
        model.setDisplayChoice(\.dictionaryPeriod, .all)
    }

    private func add() {
        let value = term.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, let result = model.addTerm(value) else { return }
        term = ""
        // L'ajout doit rester visible, même si l'on consultait les mots appris ou une recherche : il passe en tête.
        resetFilters()
        justAdded.removeAll { $0 == result.id }
        justAdded.insert(result.id, at: 0)
        highlighted = result.id
        switch result {
        case .added:
            addNotice = AddNotice(text: String(localized: "« \(value) » ajouté en tête de la liste."), symbol: "checkmark.circle.fill", tint: .green)
        case .respelled(_, let from):
            addNotice = AddNotice(text: String(localized: "« \(from) » était déjà dans le dictionnaire : il s'écrit maintenant « \(value) »."),
                                  symbol: "pencil.circle.fill", tint: .orange)
        case .alreadyPresent:
            addNotice = AddNotice(text: String(localized: "« \(value) » est déjà dans le dictionnaire."), symbol: "exclamationmark.circle.fill", tint: .orange)
        }
        let shown = result.id
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(4))
            if highlighted == shown { highlighted = nil }
        }
    }
}

private enum DictionaryColumns {
    static let origin: CGFloat = 130
    static let date: CGFloat = 80
    static let usage: CGFloat = 72
    static let action: CGFloat = 26
    /// Modifier et supprimer.
    static let actions: CGFloat = 56
}

private extension DictionaryFilter {
    var tint: Color {
        switch self {
        case .all: return .primary
        case .addedByUser: return .blue
        case .learned: return .purple
        case .unknown: return .secondary
        }
    }

    var symbol: String {
        switch self {
        case .all: return "text.book.closed"
        case .addedByUser: return "person.fill"
        case .learned: return "sparkles"
        case .unknown: return "clock.arrow.circlepath"
        }
    }
}

private struct DictionaryRow: View {
    var entry: DictionaryEntry
    var usage: Int
    var onDelete: () -> Void
    @State private var hovering = false
    @State private var editing = false

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(entry.term)
                    .font(.system(size: 13, weight: .medium))
                    // Une longue expression reste lisible sans occuper l'écran : le crayon la montre en entier.
                    .lineLimit(4)
                    .truncationMode(.tail)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                if let heard = entry.heard {
                    Text("entendu « \(heard) »")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .help(DictionaryOriginText.detail(entry))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            VStack(alignment: .leading, spacing: 4) {
                OriginBadge(origin: entry.origin)
                if let judge = entry.origin.judge {
                    Text(DictionaryOriginText.judgeName(judge))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .frame(width: DictionaryColumns.origin, alignment: .leading)
            .help(DictionaryOriginText.detail(entry))
            Text(entry.createdAt.formatted(.dateTime.day().month(.abbreviated).year().locale(appLocale)))
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .frame(width: DictionaryColumns.date, alignment: .leading)
                .help(DictionaryOriginText.date(entry.createdAt))
            UsageCount(count: usage)
                .frame(width: DictionaryColumns.usage, alignment: .trailing)
            HStack(spacing: 4) {
                Button { editing = true } label: {
                    Image(systemName: "pencil")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .frame(width: DictionaryColumns.action, height: 30)
                        .contentShape(Rectangle())
                }
                .buttonStyle(HoverButtonStyle(treatment: .icon))
                .help("Modifier l'écriture de « \(entry.term) »")
                .accessibilityLabel("Modifier l'écriture de « \(entry.term) »")
                .popover(isPresented: $editing, arrowEdge: .bottom) {
                    RenameTermPopover(entry: entry, isPresented: $editing)
                }
                Button(action: onDelete) {
                    Image(systemName: "trash")
                        .font(.system(size: 12))
                        .foregroundStyle(hovering ? Theme.accent : .secondary)
                        .frame(width: DictionaryColumns.action, height: 30)
                        .contentShape(Rectangle())
                }
                .buttonStyle(HoverButtonStyle(treatment: .icon))
                .help("Supprimer « \(entry.term) »")
                .accessibilityLabel("Supprimer « \(entry.term) »")
            }
            .frame(width: DictionaryColumns.actions, alignment: .trailing)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(minHeight: 58)
        .background(hovering ? Theme.subtleFill : .clear)
        .onHover { hovering = $0 }
        .accessibilityElement(children: .contain)
    }
}

/// Nombre de dictées où apparaît un terme ; « Jamais » quand aucune ne le contient.
private struct UsageCount: View {
    var count: Int
    /// « 12 dictées » plutôt que « 12 », hors de la colonne du tableau.
    var spelledOut = false

    var body: some View {
        Group {
            if count == 0 {
                Text(spelledOut ? String(localized: "Jamais dicté") : String(localized: "Jamais"))
                    .foregroundStyle(.tertiary)
            } else if spelledOut {
                Text(count == 1 ? String(localized: "1 dictée") : String(localized: "\(count) dictées"))
                    .foregroundStyle(.secondary)
            } else {
                Text(count, format: .number)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
        }
        .font(.system(size: 11))
        .lineLimit(1)
        .help(count == 0 ? String(localized: "Aucune dictée ne contient ce terme") : count == 1 ? String(localized: "Dans 1 dictée") : String(localized: "Dans \(count) dictées"))
    }
}

/// Nouvelle écriture d'une entrée : origine et date sont gardées.
private struct RenameTermPopover: View {
    @Environment(AppModel.self) private var model
    var entry: DictionaryEntry
    @Binding var isPresented: Bool
    @State private var draft: String
    @State private var problem: String?
    @FocusState private var focused: Bool

    init(entry: DictionaryEntry, isPresented: Binding<Bool>) {
        self.entry = entry
        _isPresented = isPresented
        _draft = State(initialValue: entry.term)
    }

    private var cleaned: String { draft.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Modifier l'écriture")
                .font(.system(size: 13, weight: .semibold))
            TextField("Écriture", text: $draft, axis: .vertical)
                .textFieldStyle(.roundedBorder)
                .lineLimit(1...6)
                .focused($focused)
                .onSubmit(save)
                .frame(width: 280)
                .onChange(of: draft) { problem = nil }
            if let problem {
                Text(problem)
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.accent)
            }
            HStack {
                Spacer()
                Button("Annuler") { isPresented = false }
                    .keyboardShortcut(.cancelAction)
                Button("Enregistrer", action: save)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(cleaned.isEmpty)
            }
        }
        .padding(14)
        .onAppear { focused = true }
    }

    private func save() {
        guard !cleaned.isEmpty else { return }
        if model.renameTerm(entry, to: cleaned) {
            isPresented = false
        } else {
            problem = String(localized: "« \(cleaned) » est déjà dans le dictionnaire.")
        }
    }
}

private struct OriginBadge: View {
    var origin: DictionaryOrigin

    private var filter: DictionaryFilter {
        switch origin {
        case .user: return .addedByUser
        case .learned: return .learned
        case .unknown: return .unknown
        }
    }

    var body: some View {
        Label(filter.label, systemImage: filter.symbol)
            .font(.system(size: 10, weight: .medium))
            .foregroundStyle(filter.tint)
            .padding(.horizontal, 7)
            .padding(.vertical, 4)
            .background(Capsule().fill(filter.tint.opacity(0.10)))
            .accessibilityLabel(DictionaryOriginText.summary(origin))
    }
}

/// Origine d'un mot en clair : nom court du juge, info-bulle (juge, fournisseur, modèle, dates) et VoiceOver.
enum DictionaryOriginText {
    /// Nom court du juge dans le badge : « Jev », ou le fournisseur du modèle de correction (« DeepSeek »).
    static func judgeName(_ judge: DictionaryJudge) -> String {
        judge.kind == .jev ? "Jev" : judge.provider
    }

    /// Une ligne, pour VoiceOver.
    static func summary(_ origin: DictionaryOrigin) -> String {
        switch origin {
        case .user: return String(localized: "Ajouté par toi")
        case .learned(let judge): return String(localized: "Appris automatiquement, juge : \(judgeName(judge))")
        case .unknown: return String(localized: "Avant le suivi")
        }
    }

    /// Qui a ajouté le mot et quand ; pour un mot appris, le juge avec le fournisseur et le modèle de l'appel qui a
    /// tranché, puis « Gardé par toi » s'il a été confirmé par « Oui ».
    static func detail(_ entry: DictionaryEntry, locale: Locale = appLocale) -> String {
        let added = date(entry.createdAt, locale: locale)
        var lines: [String]
        switch entry.origin {
        case .user:
            lines = [String(localized: "Ajouté par toi le \(added)")]
        case .learned:
            lines = [String(localized: "Appris automatiquement le \(added)")]
        case .unknown:
            lines = [String(localized: "Avant le suivi : origine inconnue"), String(localized: "Ajouté le \(added)")]
        }
        if let source = entry.source { lines.append(sourceText(source)) }
        if let heard = entry.heard { lines.append(String(localized: "Entendu « \(heard) »")) }
        if case .learned(let judge) = entry.origin {
            switch judge.kind {
            case .jev:
                lines.append(String(localized: "Juge : Jev (fournisseur \(judge.provider), modèle \(judge.model))"))
            case .correctionModel:
                lines.append(String(localized: "Juge : modèle de correction (fournisseur \(judge.provider), modèle \(judge.model))"))
            }
            if let confirmed = entry.confirmedAt {
                lines.append(String(localized: "Gardé par toi le \(date(confirmed, locale: locale))"))
            }
        }
        return lines.joined(separator: "\n")
    }

    /// D'où vient le terme, en une ligne.
    static func sourceText(_ source: DictionarySource) -> String {
        switch source {
        case .fieldCorrection: return String(localized: "Corrigé par toi juste après une dictée")
        case .repeatedFix: return String(localized: "Réparé par la correction dans plusieurs dictées")
        case .suggestion: return String(localized: "Ajouté depuis les suggestions")
        case .spelling: return String(localized: "Écrit de plusieurs façons dans tes dictées")
        }
    }

    /// Filtre sans aucun mot, alors que le dictionnaire en a.
    static func emptyMessage(_ filter: DictionaryFilter) -> String {
        switch filter {
        case .all: return String(localized: "Dictionnaire vide")
        case .addedByUser: return String(localized: "Aucun mot ajouté par toi pour l'instant.")
        case .learned: return String(localized: "Aucun mot appris de tes corrections pour l'instant.")
        case .unknown: return String(localized: "Aucun mot sans origine enregistrée.")
        }
    }

    static func date(_ date: Date, locale: Locale = appLocale) -> String {
        date.formatted(.dateTime.day().month(.abbreviated).year().hour().minute().locale(locale))
    }
}
