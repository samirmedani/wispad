import SwiftUI
import WispadCore

/// Le journal : tout ce que tu as dit, du plus récent au plus ancien, prêt à être recopié.
struct DictationsPage: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var feed: DictationsFeed
    @State private var open: String?
    @State private var selected: String?
    @FocusState private var focused: Bool

    var body: some View {
        let days = feed.days(model)
        ScrollViewReader { scroll in
            Page {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if feed.needle.isEmpty {
                        JournalHeader()
                            .padding(.bottom, 14)
                        JournalNotices()
                    }
                    if days.isEmpty {
                        if feed.needle.isEmpty { FirstDictation() } else { NothingFound(query: feed.needle) }
                    }
                    ForEach(days) { day in
                        Section {
                            ForEach(day.records) { record in
                                DictationRow(record: record, query: feed.found?.query ?? "", isOpen: open == record.id,
                                             isSelected: focused && selected == record.id,
                                             isBlurred: model.settings.blurRecentDictations) { toggle(record.id) }
                                    .id(record.id)
                                    .padding(.horizontal, -16)
                            }
                        } header: {
                            DayHeader(day: day)
                        }
                    }
                }
            }
            .focusable()
            .focusEffectDisabled()
            .focused($focused)
            .onKeyPress(keys: [.downArrow, .upArrow, .return, .space, .escape]) { press in
                handle(press.key, days: days, scroll: scroll)
            }
            .onCopyCommand { copyProvider(days) }
        }
        .confirmationDialog("Supprimer cette dictée ?", isPresented: Binding(get: { model.pendingDeletion != nil }, set: { if !$0 { model.pendingDeletion = nil } }),
                            presenting: model.pendingDeletion) { record in
            Button("Supprimer", role: .destructive) { withAnimation(Motion.settle) { model.deleteHistory(record) } }
        } message: { record in
            if let note = model.deletionNote(for: record) { Text(note) }
        }
        .task(id: SearchKey(query: feed.needle, revision: model.historyRevision)) { await feed.refresh(model) }
        .onChange(of: feed.needle) { open = nil }
    }

    private struct SearchKey: Equatable {
        var query: String
        var revision: Int
    }

    private func toggle(_ id: String) {
        selected = id
        withAnimation(reduceMotion ? Motion.fade : Motion.settle) { open = open == id ? nil : id }
        if open != id, model.historyPlayer.recordID == id { model.historyPlayer.close() }
    }

    private func handle(_ key: KeyEquivalent, days: [DayGroup], scroll: ScrollViewProxy) -> KeyPress.Result {
        switch key {
        case .downArrow, .upArrow:
            let ids = days.flatMap { $0.records.map(\.id) }
            guard !ids.isEmpty else { return .ignored }
            let step = key == .downArrow ? 1 : -1
            let next = selected.flatMap { ids.firstIndex(of: $0) }.map { min(ids.count - 1, max(0, $0 + step)) } ?? 0
            selected = ids[next]
            withAnimation(Motion.quick) { scroll.scrollTo(ids[next], anchor: nil) }
            return .handled
        case .return:
            guard let selected else { return .ignored }
            toggle(selected)
            return .handled
        case .space:
            guard let record = record(selected, in: days), record.audioPath != nil else { return .ignored }
            model.play(record)
            return .handled
        case .escape:
            guard open != nil else { return .ignored }
            withAnimation(reduceMotion ? Motion.fade : Motion.settle) { open = nil }
            return .handled
        default: return .ignored
        }
    }

    private func record(_ id: String?, in days: [DayGroup]) -> DictationRecord? {
        guard let id else { return nil }
        for day in days { if let found = day.records.first(where: { $0.id == id }) { return found } }
        return nil
    }

    private func copyProvider(_ days: [DayGroup]) -> [NSItemProvider] {
        guard let record = record(selected, in: days), !record.finalText.isEmpty else { return [] }
        return [NSItemProvider(object: record.finalText as NSString)]
    }
}

/// Le jour, et ce qu'il a compté.
private struct DayHeader: View {
    var day: DayGroup

    var body: some View {
        SectionTitle(title: day.title, detail: detail)
            .padding(.top, 26)
            .padding(.bottom, 6)
    }

    private var detail: String {
        let words = day.records.reduce(0) { $0 + max(0, $1.wordCount) }
        let count = words.formatted(.number.locale(appLocale))
        return words == 1 ? String(localized: "1 mot") : String(localized: "\(count) mots")
    }
}

/// Haut du journal : la date, la journée en une phrase et les deux dernières semaines en un trait.
struct JournalHeader: View {
    @Environment(AppModel.self) private var model
    @Environment(\.isCompactPage) private var isCompact
    @State private var hovered: Int?

    var body: some View {
        let digest = model.dayDigest()
        let points = Self.points(digest)
        let layout = isCompact ? AnyLayout(VStackLayout(alignment: .leading, spacing: 18)) : AnyLayout(HStackLayout(alignment: .bottom, spacing: 32))
        layout {
            PageTitle(title: Date().formatted(.dateTime.weekday(.wide).day().month(.wide).locale(appLocale)).capitalizedFirst,
                      subtitle: hovered.flatMap { points.indices.contains($0) ? points[$0].detail : nil } ?? Self.summary(digest, typingWPM: model.settings.typingWPM))
            if digest.wordsByDay.contains(where: { $0 > 0 }) {
                ThreadChart(points: points, hovered: $hovered)
                    .frame(maxWidth: isCompact ? .infinity : 300)
                    .frame(height: 62)
            }
        }
    }

    static func summary(_ digest: DayDigest, typingWPM: Double) -> String {
        guard digest.wordsToday > 0 else {
            return digest.streak >= 2 ? String(localized: "\(digest.streak) jours de suite. On continue ?") : String(localized: "Rien de dicté pour l'instant.")
        }
        var parts = [digest.wordsToday == 1 ? String(localized: "1 mot") : String(localized: "\(digest.wordsToday.formatted(.number.locale(appLocale))) mots")]
        let saved = digest.savedSecondsToday(typingWordsPerMinute: typingWPM)
        if saved >= 60 { parts.append(String(localized: "\(SavedTime.text(saved)) de moins qu'au clavier")) }
        if digest.streak >= 2 { parts.append(String(localized: "\(digest.streak) jours de suite")) }
        return parts.joined(separator: " · ")
    }

    static func points(_ digest: DayDigest, now: Date = Date(), calendar: Calendar = .current) -> [ThreadChart.Point] {
        let today = calendar.startOfDay(for: now)
        let count = digest.wordsByDay.count
        return digest.wordsByDay.enumerated().map { index, words in
            let day = calendar.date(byAdding: .day, value: index - (count - 1), to: today) ?? today
            let name = day.formatted(.dateTime.weekday(.wide).day().month(.wide).locale(appLocale)).capitalizedFirst
            let tick = day.formatted(.dateTime.weekday(.narrow).locale(appLocale))
            let detail = words == 1 ? String(localized: "\(name) : 1 mot") : String(localized: "\(name) : \(words.formatted(.number.locale(appLocale))) mots")
            return ThreadChart.Point(id: index, value: Double(words), tick: tick, detail: detail)
        }
    }
}

/// « 12 min », « 1 h 05 » : un temps gagné, dit comme on le dirait.
enum SavedTime {
    static func text(_ seconds: Double) -> String {
        let minutes = Int((max(0, seconds) / 60).rounded(.down))
        guard minutes >= 60 else { return String(localized: "\(minutes) min") }
        let rest = String(format: "%02d", minutes % 60)
        return minutes % 60 == 0 ? String(localized: "\(minutes / 60) h") : String(localized: "\(minutes / 60) h \(rest)")
    }
}

/// Ce qui empêche Wispad de travailler, au-dessus du journal.
private struct JournalNotices: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 10) {
            if model.microphoneStatus == .denied || model.microphoneStatus == .restricted {
                NoticeRow(symbol: "mic.slash.fill", title: String(localized: "Wispad n'entend rien"),
                          message: String(localized: "L'accès au micro est coupé dans Réglages Système."),
                          action: String(localized: "Ouvrir les réglages")) { PermissionCenter.openSettings(for: .microphone) }
            }
            if model.permissionsKnown, model.controlAccess != .everywhere, !model.settings.limitedMode {
                NoticeRow(symbol: "keyboard", title: String(localized: "Wispad ne peut pas écrire dans tes apps"),
                          message: String(localized: "Il lui manque un accord de macOS. Sans lui, ton texte est seulement copié."),
                          action: String(localized: "Autoriser")) { model.openSettings(.permissions) }
            }
            VoiceOffer()
        }
        .padding(.top, 8)
    }
}

/// Premier jour : rien à relire, seulement le geste à faire.
private struct FirstDictation: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            WispSymbol()
                .fill(Palette.voice)
                .frame(width: 74, height: 60)
            Text("Tiens la touche, parle, relâche.")
                .font(.display(22))
                .foregroundStyle(Palette.title)
            Text("Ton texte s'écrit là où se trouve ton curseur : un message, un mail, du code. Il est aussi gardé ici.")
                .font(.system(size: 14))
                .foregroundStyle(.secondary)
                .frame(maxWidth: 440, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
            ShortcutHint()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, 54)
    }
}

private struct NothingFound: View {
    var query: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Rien pour « \(query) »")
                .font(.display(22))
                .foregroundStyle(Palette.title)
            Text("La recherche regarde le texte écrit, les mots dits et le nom des apps.")
                .font(.system(size: 14))
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, 40)
    }
}
