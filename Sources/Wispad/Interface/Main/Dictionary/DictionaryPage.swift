import SwiftUI
import UniformTypeIdentifiers
import WispadCore

/// Le dictionnaire : les noms et les mots que Wispad doit écrire comme toi, rangés par lettre comme dans un vrai.
struct DictionaryPage: View {
    @Environment(AppModel.self) private var model
    var query = ""
    @State private var importing = false
    @State private var exporting = false
    @State private var fresh: String?

    var body: some View {
        Page {
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .top, spacing: 12) {
                    PageTitle(title: String(localized: "Dictionnaire"),
                              subtitle: String(localized: "Les noms, les marques et les mots de ton métier, écrits comme tu les écris."))
                    Menu {
                        Button("Importer une liste…", systemImage: "square.and.arrow.down") { importing = true }
                        Button("Exporter la liste…", systemImage: "square.and.arrow.up") { exporting = true }.disabled(model.dictionary.isEmpty)
                        Divider()
                        Toggle("Apprendre de mes corrections", isOn: Binding(get: { model.settings.learnCorrections }, set: {
                            model.settings.learnCorrections = $0
                            model.saveSettings()
                        }))
                    } label: {
                        Image(systemName: "ellipsis").font(.system(size: 14, weight: .semibold)).frame(width: 30, height: 30).contentShape(Rectangle())
                    }
                    .menuStyle(.button)
                    .buttonStyle(.plain)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .help("Importer, exporter, apprentissage")
                }
                AddWordField { fresh = $0 }
                    .padding(.top, 24)
                if !model.dictionaryInsights.suggestions.isEmpty, query.isEmpty {
                    SuggestedWords()
                        .padding(.top, 34)
                }
                words
                    .padding(.top, 34)
            }
        }
        // Suggestions et usage suivent l'historique, le dictionnaire et les refus, calculés hors du fil principal.
        .task(id: model.insightsInputsRevision) { model.refreshDictionaryInsights() }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.plainText, .commaSeparatedText, .tabSeparatedText]) { result in
            guard case .success(let url) = result else { return }
            importList(url)
        }
        .fileExporter(isPresented: $exporting, document: WordListDocument(terms: sorted.map(\.term)), contentType: .plainText,
                      defaultFilename: String(localized: "Dictionnaire Wispad")) { _ in }
    }

    private var sorted: [DictionaryEntry] {
        model.dictionary.sorted { $0.term.localizedStandardCompare($1.term) == .orderedAscending }
    }

    @ViewBuilder private var words: some View {
        let entries = query.isEmpty ? sorted : sorted.filter {
            $0.term.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil
        }
        if model.dictionary.isEmpty {
            EmptyDictionary()
        } else if entries.isEmpty {
            Text("Aucun mot ne contient « \(query) ».").font(.system(size: 14)).foregroundStyle(.secondary)
        } else {
            LazyVStack(alignment: .leading, spacing: 12) {
                ForEach(LetterGroup.make(entries)) { group in
                    LetterRow(group: group, usage: model.dictionaryInsights.usage, fresh: fresh)
                }
            }
            HStack(spacing: 6) {
                Circle().fill(Palette.voice).frame(width: 5, height: 5)
                Text("appris en t'écoutant")
                Text("·")
                Text(model.dictionary.count == 1 ? String(localized: "1 mot en tout") : String(localized: "\(model.dictionary.count) mots en tout"))
            }
            .font(.system(size: 12))
            .foregroundStyle(Palette.faint)
            .padding(.top, 34)
        }
    }

    private func importList(_ url: URL) {
        let opened = url.startAccessingSecurityScopedResource()
        defer { if opened { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url), data.count < 5_000_000,
              let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else {
            model.statusBanner = String(localized: "Ce fichier n'a pas pu être lu.")
            return
        }
        let added = model.addTerms(DictionaryList.parse(text))
        model.statusBanner = added == 0 ? String(localized: "Aucun mot nouveau dans ce fichier.")
            : added == 1 ? String(localized: "1 mot ajouté.") : String(localized: "\(added) mots ajoutés.")
    }
}

/// Mots d'une même lettre. Les chiffres et les signes vont ensemble, à la fin.
struct LetterGroup: Identifiable {
    var letter: String
    var entries: [DictionaryEntry]
    var id: String { letter }

    static func make(_ sorted: [DictionaryEntry]) -> [LetterGroup] {
        var groups: [LetterGroup] = []
        var others: [DictionaryEntry] = []
        for entry in sorted {
            let first = entry.term.first { $0.isLetter || $0.isNumber }
            guard let first, first.isLetter else {
                others.append(entry)
                continue
            }
            let letter = String(first).folding(options: .diacriticInsensitive, locale: nil).uppercased()
            if let index = groups.firstIndex(where: { $0.letter == letter }) {
                groups[index].entries.append(entry)
            } else {
                groups.append(LetterGroup(letter: letter, entries: [entry]))
            }
        }
        groups.sort { $0.letter.localizedStandardCompare($1.letter) == .orderedAscending }
        if !others.isEmpty { groups.append(LetterGroup(letter: "#", entries: others)) }
        return groups
    }
}

private struct LetterRow: View {
    var group: LetterGroup
    var usage: [String: Int]
    var fresh: String?

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            Text(group.letter)
                .font(.display(20))
                .frame(width: DictationRow.gutter, alignment: .leading)
                .padding(.top, 2)
                .accessibilityAddTraits(.isHeader)
            FlowLayout(spacing: 4) {
                ForEach(group.entries) { entry in
                    WordChip(entry: entry, usage: usage[entry.id] ?? 0, isFresh: entry.term == fresh)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// Un mot du dictionnaire. Un clic l'ouvre : son origine, son écriture, son retrait.
private struct WordChip: View {
    @Environment(AppModel.self) private var model
    var entry: DictionaryEntry
    var usage: Int
    var isFresh: Bool
    @State private var hovering = false
    @State private var editing = false

    var body: some View {
        Button { editing = true } label: {
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Text(entry.term).font(.system(size: 14.5))
                if entry.origin.isLearned {
                    Circle().fill(Palette.voice).frame(width: 5, height: 5).offset(y: -2)
                }
            }
            .lineLimit(1)
            .padding(.horizontal, 10)
            .frame(height: 30)
            .background(Capsule().fill(isFresh ? AnyShapeStyle(Palette.voiceWash) : AnyShapeStyle(.primary.opacity(hovering || editing ? 0.08 : 0))))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(Motion.fade, value: hovering)
        .popover(isPresented: $editing, arrowEdge: .bottom) { WordCard(entry: entry, usage: usage) { editing = false } }
        .contextMenu {
            Button("Copier") { model.copy(entry.term) }
            Button("Retirer du dictionnaire", role: .destructive) { withAnimation(Motion.settle) { model.deleteTerm(entry) } }
        }
        .accessibilityLabel(entry.term)
        .accessibilityHint("Ouvre la fiche du mot")
    }
}

private struct WordCard: View {
    @Environment(AppModel.self) private var model
    var entry: DictionaryEntry
    var usage: Int
    var close: () -> Void
    @State private var term = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            TextField("Écriture", text: $term)
                .textFieldStyle(.plain)
                .font(.display(17, .semibold))
                .onSubmit(save)
            VStack(alignment: .leading, spacing: 4) {
                if let heard = entry.heard, !heard.isEmpty {
                    Text("Entendu « \(heard) »")
                }
                Text(origin)
                Text(usage == 0 ? String(localized: "Pas encore dicté") : usage == 1 ? String(localized: "Dicté une fois") : String(localized: "Dicté \(usage) fois"))
            }
            .font(.system(size: 12))
            .foregroundStyle(.secondary)
            HStack {
                Button("Retirer") {
                    close()
                    withAnimation(Motion.settle) { model.deleteTerm(entry) }
                }
                .buttonStyle(.quiet)
                Spacer()
                Button("Enregistrer", action: save)
                    .buttonStyle(InkButtonStyle(tone: .ink, compact: true))
                    .disabled(term.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || term == entry.term)
            }
        }
        .padding(18)
        .frame(width: 290)
        .onAppear { term = entry.term }
    }

    private var origin: String {
        let day = entry.createdAt.formatted(.dateTime.day().month(.wide).year().locale(appLocale))
        return entry.origin.isLearned ? String(localized: "Appris le \(day)") : String(localized: "Ajouté le \(day)")
    }

    private func save() {
        guard model.renameTerm(entry, to: term) else {
            model.statusBanner = String(localized: "Ce mot est déjà dans le dictionnaire.")
            return
        }
        close()
    }
}

/// Le champ d'ajout : une ligne, comme sur un carnet. Une liste collée s'ajoute d'un coup.
private struct AddWordField: View {
    @Environment(AppModel.self) private var model
    var added: (String) -> Void
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        let words = DictionaryList.parse(text)
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                TextField("Ajouter un nom ou un mot", text: $text, prompt: Text("Ajouter un nom ou un mot").foregroundStyle(Palette.faint))
                    .textFieldStyle(.plain)
                    .font(.system(size: 19))
                    .focused($focused)
                    .onSubmit { add(words) }
                if !words.isEmpty {
                    Button(words.count == 1 ? String(localized: "Ajouter") : String(localized: "Ajouter \(words.count) mots")) { add(words) }
                        .buttonStyle(InkButtonStyle(tone: .ink, compact: true))
                        .transition(.opacity)
                }
            }
            .frame(height: 44)
            Rectangle()
                .fill(focused ? AnyShapeStyle(Palette.voice) : AnyShapeStyle(.primary.opacity(0.2)))
                .frame(height: focused ? 2 : 1)
                .frame(height: 2, alignment: .bottom)
        }
        .animation(Motion.fade, value: focused)
        .animation(Motion.fade, value: words.isEmpty)
        .tint(Palette.voice)
    }

    private func add(_ words: [String]) {
        guard let first = words.first else { return }
        if words.count == 1 {
            switch model.addTerm(first) {
            case .added, nil: break
            case .respelled(_, let old): model.statusBanner = String(localized: "« \(old) » s'écrit maintenant « \(first) ».")
            case .alreadyPresent: model.statusBanner = String(localized: "« \(first) » y est déjà.")
            }
        } else {
            let count = model.addTerms(words)
            model.statusBanner = count == 1 ? String(localized: "1 mot ajouté.") : String(localized: "\(count) mots ajoutés.")
        }
        added(first)
        text = ""
        focused = true
    }
}

/// Mots que Wispad propose d'après les dictées. Rien n'entre sans un oui.
private struct SuggestedWords: View {
    @Environment(AppModel.self) private var model
    @State private var showsAll = false

    var body: some View {
        let all = model.dictionaryInsights.suggestions
        let shown = showsAll || all.count <= 4 ? all : Array(all.prefix(3))
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("À retenir ?").font(.display(15, .semibold)).accessibilityAddTraits(.isHeader)
                Spacer()
                if all.count > 1 {
                    Button("Tout ajouter") { withAnimation(Motion.settle) { model.acceptAllSuggestions() } }
                        .buttonStyle(TextLinkStyle())
                        .font(.system(size: 12.5, weight: .medium))
                }
            }
            VStack(spacing: 0) {
                ForEach(shown) { suggestion in
                    SuggestionLine(suggestion: suggestion)
                    if suggestion.id != shown.last?.id { Hairline() }
                }
            }
            if shown.count < all.count {
                Button("Voir les \(all.count - shown.count) autres") { withAnimation(Motion.settle) { showsAll = true } }
                    .buttonStyle(TextLinkStyle(color: .secondary))
                    .font(.system(size: 12.5))
            }
        }
    }
}

private struct SuggestionLine: View {
    @Environment(AppModel.self) private var model
    var suggestion: DictionaryInsights.Suggestion

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(suggestion.term).font(.system(size: 14.5, weight: .semibold))
                Text(reason).font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            Button("Non") { withAnimation(Motion.settle) { model.ignoreSuggestion(suggestion) } }.buttonStyle(.quiet)
            Button("Ajouter") { withAnimation(Motion.settle) { model.acceptSuggestion(suggestion) } }
                .buttonStyle(InkButtonStyle(tone: .ink, compact: true))
        }
        .padding(.vertical, 11)
    }

    private var reason: String {
        switch suggestion.reason {
        case .repeatedFix(let heard, let dictations):
            guard let first = heard.first else { return String(localized: "Corrigé dans \(dictations) dictées") }
            return String(localized: "Entendu « \(first) », corrigé dans \(dictations) dictées")
        case .respell(_, let current, let dictations, let total):
            return String(localized: "Écrit « \(current) » ici, mais comme ceci dans \(dictations) dictées sur \(total)")
        case .spellings(let spellings):
            let others = spellings.map(\.text).filter { $0 != suggestion.term }.prefix(2).map { "« \($0) »" }.joined(separator: ", ")
            return String(localized: "Aussi écrit \(others)")
        }
    }
}

private struct EmptyDictionary: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Aucun mot pour l'instant").font(.display(17, .semibold))
            Text("Ajoute ton nom, celui de tes proches, de tes clients, de tes outils. Quand tu corriges un nom après une dictée, Wispad le retient aussi tout seul.")
                .font(.system(size: 13.5))
                .foregroundStyle(.secondary)
                .frame(maxWidth: 460, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Liste exportée : un mot par ligne, lisible partout.
struct WordListDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.plainText] }
    var terms: [String]

    init(terms: [String]) { self.terms = terms }

    init(configuration: ReadConfiguration) throws {
        terms = DictionaryList.parse(configuration.file.regularFileContents.flatMap { String(data: $0, encoding: .utf8) } ?? "")
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: Data(DictionaryList.text(terms).utf8))
    }
}
