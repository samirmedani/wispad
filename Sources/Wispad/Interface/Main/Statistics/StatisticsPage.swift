import SwiftUI
import WispadCore

extension VoiceStatistics.Span {
    var label: String {
        switch self {
        case .week: return String(localized: "7 jours")
        case .month: return String(localized: "30 jours")
        case .year: return String(localized: "Un an")
        case .all: return String(localized: "Tout")
        }
    }
}

/// Ce que ta voix a écrit : un grand nombre, sa courbe, et quatre mesures qui veulent dire quelque chose.
struct StatisticsPage: View {
    @Environment(AppModel.self) private var model
    @Environment(\.isCompactPage) private var isCompact
    @State private var stats: VoiceStatistics?
    @State private var wait: Double?
    @State private var hovered: Int?

    private var span: VoiceStatistics.Span { model.settings.statisticsSpan }

    var body: some View {
        Page(width: 760) {
            if let stats {
                VStack(alignment: .leading, spacing: 0) {
                    StatisticsHeadline(stats: stats, hovered: hovered, span: Binding(get: { span }, set: { model.setDisplayChoice(\.statisticsSpan, $0) }))
                    ThreadChart(points: StatisticsChart.points(stats), weight: 1.35, hovered: $hovered)
                        .frame(height: 176)
                        .padding(.top, 26)
                        .animation(Motion.settle, value: stats)
                    if stats.words > 0 {
                        StatisticsFigures(stats: stats, wait: wait, typingWPM: model.settings.typingWPM)
                            .padding(.top, 40)
                        StatisticsHabits(stats: stats)
                            .padding(.top, 48)
                        StatisticsCost(span: span)
                            .padding(.top, 44)
                    } else {
                        Text("Les chiffres arrivent avec ta première dictée.")
                            .font(.system(size: 13.5))
                            .foregroundStyle(.secondary)
                            .padding(.top, 30)
                    }
                }
                .transition(.opacity)
            }
        }
        .task(id: Key(span: span, revision: model.historyRevision)) {
            let (history, span) = (model.history, span)
            let made = await Task.detached(priority: .userInitiated) { VoiceStatistics.make(records: history, span: span) }.value
            guard !Task.isCancelled else { return }
            stats = made
            wait = await DictationWait.median(in: model.store)
        }
    }

    private struct Key: Equatable {
        var span: VoiceStatistics.Span
        var revision: Int
    }
}

/// Le grand nombre, sa phrase, et la période.
private struct StatisticsHeadline: View {
    @Environment(AppModel.self) private var model
    @Environment(\.isCompactPage) private var isCompact
    var stats: VoiceStatistics
    var hovered: Int?
    @Binding var span: VoiceStatistics.Span

    var body: some View {
        let shown = hovered.flatMap { stats.buckets.indices.contains($0) ? stats.buckets[$0] : nil }
        let words = shown?.words ?? stats.words
        let layout = isCompact ? AnyLayout(VStackLayout(alignment: .leading, spacing: 16)) : AnyLayout(HStackLayout(alignment: .top, spacing: 20))
        layout {
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(words.formatted(.number.locale(appLocale)))
                        .font(.display(isCompact ? 40 : 52, .heavy))
                        .tracking(-1.2)
                        .contentTransition(.numericText(value: Double(words)))
                    Text(words == 1 ? String(localized: "mot") : String(localized: "mots"))
                        .font(.display(isCompact ? 18 : 22, .semibold))
                }
                .animation(Motion.quick, value: words)
                Text(shown.map { StatisticsChart.name($0, unit: stats.unit) } ?? sentence)
                    .font(.system(size: 13.5))
                    .foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
            if !isCompact { Spacer(minLength: 0) }
            HStack(spacing: 8) {
                Segments(selection: $span, options: VoiceStatistics.Span.allCases, title: \.label)
                if stats.words > 0 { ShareStatistics(stats: stats, typingWPM: model.settings.typingWPM) }
            }
            .padding(.top, isCompact ? 0 : 12)
        }
    }

    private var sentence: String {
        let saved = stats.savedSeconds(typingWordsPerMinute: model.settings.typingWPM)
        guard stats.words > 0 else { return String(localized: "Rien de dicté sur cette période.") }
        guard saved >= 60 else { return String(localized: "écrits à la voix") }
        return String(localized: "écrits à la voix, \(SavedTime.text(saved)) de moins qu'au clavier")
    }
}

/// Points de la courbe et leurs étiquettes.
enum StatisticsChart {
    static func points(_ stats: VoiceStatistics, calendar: Calendar = .current) -> [ThreadChart.Point] {
        let count = stats.buckets.count
        // Une dizaine d'étiquettes au plus, toujours celle d'aujourd'hui.
        let step = max(1, Int((Double(count) / (count > 14 ? 7 : 14)).rounded(.up)))
        return stats.buckets.enumerated().map { index, bucket in
            let fromEnd = count - 1 - index
            let tick = fromEnd % step == 0 ? tick(bucket, unit: stats.unit, count: count) : ""
            let words = bucket.words.formatted(.number.locale(appLocale))
            return ThreadChart.Point(id: index, value: Double(bucket.words), tick: tick, detail: "\(name(bucket, unit: stats.unit)) : \(words)")
        }
    }

    private static func tick(_ bucket: VoiceStatistics.Bucket, unit: VoiceStatistics.BucketUnit, count: Int) -> String {
        let style: Date.FormatStyle = switch unit {
        case .day: count <= 8 ? .dateTime.weekday(.abbreviated) : .dateTime.day().month(.abbreviated)
        case .week: .dateTime.day().month(.abbreviated)
        case .month: .dateTime.month(.abbreviated)
        }
        return bucket.start.formatted(style.locale(appLocale))
    }

    static func name(_ bucket: VoiceStatistics.Bucket, unit: VoiceStatistics.BucketUnit) -> String {
        switch unit {
        case .day: return bucket.start.formatted(.dateTime.weekday(.wide).day().month(.wide).locale(appLocale)).capitalizedFirst
        case .week: return String(localized: "Semaine du \(bucket.start.formatted(.dateTime.day().month(.wide).locale(appLocale)))")
        case .month: return bucket.start.formatted(.dateTime.month(.wide).year().locale(appLocale)).capitalizedFirst
        }
    }
}

/// Quatre mesures, chacune avec ce qu'elle veut dire.
private struct StatisticsFigures: View {
    @Environment(\.isCompactPage) private var isCompact
    var stats: VoiceStatistics
    var wait: Double?
    var typingWPM: Double

    var body: some View {
        let columns = Array(repeating: GridItem(.flexible(), spacing: 24, alignment: .topLeading), count: isCompact ? 2 : 4)
        LazyVGrid(columns: columns, alignment: .leading, spacing: 28) {
            if let pace = stats.wordsPerMinute {
                figure(pace.formatted(.number.precision(.fractionLength(0)).locale(appLocale)), String(localized: "mots/min"),
                       String(localized: "à la voix, contre \(Int(typingWPM.rounded())) au clavier"))
            }
            if let wait {
                figure(wait.formatted(.number.precision(.fractionLength(1)).locale(appLocale)), "s",
                       String(localized: "entre ton dernier mot et le texte écrit"))
            }
            if let kept = stats.kept {
                figure((kept * 100).formatted(.number.precision(.fractionLength(0)).locale(appLocale)), "%",
                       String(localized: "de tes mots écrits tels que tu les as dits"))
            }
            figure(stats.bestStreak.formatted(.number.locale(appLocale)), stats.bestStreak == 1 ? String(localized: "jour") : String(localized: "jours"),
                   String(localized: "d'affilée, ta plus longue série"))
        }
    }

    private func figure(_ value: String, _ unit: String, _ meaning: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Text(value).font(.display(26))
                Text(unit).font(.display(13, .semibold)).foregroundStyle(.secondary)
            }
            Text(meaning)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// Où et quand on dicte.
private struct StatisticsHabits: View {
    @Environment(\.isCompactPage) private var isCompact
    @Environment(\.colorScheme) private var scheme
    var stats: VoiceStatistics
    @State private var hour: Int?

    private static let shown = 6

    var body: some View {
        let layout = isCompact ? AnyLayout(VStackLayout(alignment: .leading, spacing: 36)) : AnyLayout(HStackLayout(alignment: .top, spacing: 48))
        layout {
            VStack(alignment: .leading, spacing: 14) {
                SectionTitle(title: String(localized: "Où tu dictes"))
                ForEach(stats.apps.prefix(Self.shown)) { app in row(app) }
            }
            .frame(maxWidth: .infinity, alignment: .topLeading)
            VStack(alignment: .leading, spacing: 14) {
                SectionTitle(title: String(localized: "À quelle heure"), detail: hour.map { hours[$0].detail })
                ThreadChart(points: hours, endsNow: false, hovered: $hour)
                    .frame(height: 118)
            }
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
    }

    private func row(_ app: VoiceStatistics.App) -> some View {
        let share = Double(app.words) / Double(max(1, stats.words))
        let top = Double(stats.apps.first?.words ?? 1)
        return HStack(spacing: 10) {
            AppBadge(name: app.name, bundleID: app.bundleID, size: 20)
            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .firstTextBaseline) {
                    Text(app.name ?? String(localized: "Autre")).font(.system(size: 13)).lineLimit(1)
                    Spacer(minLength: 6)
                    Text(share.formatted(.percent.precision(.fractionLength(0)).locale(appLocale)))
                        .font(.system(size: 12)).monospacedDigit().foregroundStyle(.secondary)
                }
                GeometryReader { proxy in
                    Capsule().fill(.primary.opacity(0.72)).frame(width: max(3, proxy.size.width * Double(app.words) / max(1, top)))
                }
                .frame(height: 2.5)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var hours: [ThreadChart.Point] {
        stats.byHour.enumerated().map { hour, words in
            let count = words.formatted(.number.locale(appLocale))
            return ThreadChart.Point(id: hour, value: Double(words), tick: hour % 6 == 0 || hour == 23 ? Self.clock(hour) : "",
                                     detail: String(localized: "\(Self.clock(hour)) : \(count) mots"))
        }
    }

    /// « 18 h » ou « 6 PM », selon le réglage du Mac.
    private static func clock(_ hour: Int) -> String {
        let day = Calendar.current.startOfDay(for: .now)
        let date = Calendar.current.date(bySettingHour: hour, minute: 0, second: 0, of: day) ?? day
        return date.formatted(.dateTime.hour(.defaultDigits(amPM: .abbreviated)).locale(appLocale))
    }
}

/// Ce que les services en ligne ont coûté, s'il y en a. Rien à montrer quand tout reste sur ce Mac.
private struct StatisticsCost: View {
    @Environment(AppModel.self) private var model
    var span: VoiceStatistics.Span

    var body: some View {
        let summary = model.onlineCost(span: span)
        if summary.totalUSD > 0 {
            VStack(alignment: .leading, spacing: 14) {
                SectionTitle(title: String(localized: "Services en ligne"), detail: MoneyFormat.usd(summary.totalUSD))
                VStack(spacing: 10) {
                    ForEach(summary.rows.filter { $0.costUSD > 0 }) { row in
                        HStack(alignment: .firstTextBaseline) {
                            Text(row.api.label).font(.system(size: 13))
                            Spacer(minLength: 8)
                            Text(MoneyFormat.usd(row.costUSD)).font(.system(size: 12.5)).monospacedDigit().foregroundStyle(.secondary)
                        }
                    }
                }
                Text("Estimé d'après les tarifs publics, payé directement à chaque fournisseur avec ta clé. Wispad ne prend rien.")
                    .font(.system(size: 12))
                    .foregroundStyle(Palette.faint)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// Attente entre la fin de la parole et le texte écrit : médiane des dernières dictées mesurées.
enum DictationWait {
    static func median(in store: HistoryStore) async -> Double? {
        let traces = (try? await DictationTraces.reads.run { try store.recentTraces(limit: 200) }) ?? []
        let waits = traces.filter { $0.origin != .retry }.compactMap { $0.timings.pasteSentAfterReleaseMs }.filter { $0 > 0 }.sorted()
        guard waits.count >= 5 else { return nil }
        return Double(waits[waits.count / 2]) / 1_000
    }
}
