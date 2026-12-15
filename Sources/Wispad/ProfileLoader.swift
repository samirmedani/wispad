import Foundation
import Observation
import WispadCore

/// Ce dont dépend le calcul du Profil.
struct ProfileRequest: Equatable, Sendable {
    var period: StatsPeriod
    /// Début du jour : « Aujourd'hui », les séries et la grille des jours changent à minuit.
    var day: Date
    /// Révision de l'historique (`AppModel.historyRevision`).
    var history: Int
    var hidden: [String]
    var parts: ProfileBuilder.Parts
    var brain: Bool
    var typingWPM: Double

    init(
        period: StatsPeriod,
        day: Date,
        history: Int,
        hidden: [String],
        parts: ProfileBuilder.Parts,
        brain: Bool,
        typingWPM: Double
    ) {
        self.period = period
        self.day = day
        self.history = history
        self.hidden = hidden
        self.parts = parts
        self.brain = brain
        self.typingWPM = typingWPM
    }

    @MainActor
    init(model: AppModel, now: Date = Date()) {
        let settings = model.settings
        period = settings.profilePeriod
        day = Calendar.current.startOfDay(for: now)
        history = model.historyRevision
        hidden = settings.profileHiddenWords
        parts = settings.profileCards.parts
        brain = settings.profileCards.brain
        typingWPM = settings.typingWPM
    }

    /// Un calcul fait pour cette demande vaut pour `other` : mêmes entrées, et au moins ses cartes.
    func covers(_ other: ProfileRequest) -> Bool {
        period == other.period && day == other.day && history == other.history && hidden == other.hidden
            && typingWPM == other.typingWPM && parts.isSuperset(of: other.parts) && (brain || !other.brain)
    }
}

/// Le Profil calculé : chiffres et cartes, cerveau si sa carte est affichée.
struct ProfileSnapshot: Sendable {
    var request: ProfileRequest
    var profile: DictationProfile
    var savedSeconds: Double
    var graph: WordGraph?

    /// Calcul complet, hors du fil principal : seulement les cartes demandées, chaque dictée découpée une fois.
    static func compute(_ request: ProfileRequest, records: [DictationRecord], now: Date = Date()) -> ProfileSnapshot {
        let (profile, graph) = analyze(records: records, request: request, now: now)
        var clampedWords = 0
        for record in records {
            clampedWords += max(0, record.wordCount)
        }
        let typingSeconds = request.typingWPM > 0 ? Double(clampedWords) / request.typingWPM * 60 : 0
        let savedSeconds = max(0, typingSeconds - profile.audioSeconds)
        return ProfileSnapshot(request: request, profile: profile, savedSeconds: savedSeconds, graph: graph)
    }

    private static let ticWords: [[String]] = ProfileBuilder.ticPhrases.map { $0.split(separator: " ").map(String.init) }
    private static let ticStarts: [String: [Int]] = Dictionary(grouping: ticWords.indices, by: { ticWords[$0][0] })

    private static func analyze(
        records: [DictationRecord],
        request: ProfileRequest,
        now: Date
    ) -> (profile: DictationProfile, graph: WordGraph?) {
        let hidden = Set(request.hidden)
        let processors = ProcessInfo.processInfo.activeProcessorCount
        guard records.count >= 64, processors > 1 else {
            return ProfileBuilder.analyze(records: records, hidden: hidden, parts: request.parts,
                                          graph: request.brain, now: now)
        }

        let needsRhythm = request.parts.contains(.rhythm)
        let needsDays = request.parts.contains(.days)
        let needsWords = request.parts.contains(.words)
        let needsTics = request.parts.contains(.tics)
        let needsFixes = request.parts.contains(.fixes)
        let needsLanguages = request.parts.contains(.languages)
        let needsApps = request.parts.contains(.apps)
        let fixRecords = needsFixes ? records.prefix(1_500).filter { $0.rawText != $0.finalText } : []
        let hasFixesJob = !fixRecords.isEmpty

        let total = records.count
        let shardCount = min(processors, max(1, total / 128))

        enum Job {
            case fixes
            case graph
            case shard(Range<Int>)
        }
        var jobs: [Job] = []
        if hasFixesJob { jobs.append(.fixes) }
        if request.brain { jobs.append(.graph) }
        let chunk = (total + shardCount - 1) / shardCount
        for shardIndex in 0..<shardCount {
            let start = shardIndex * chunk
            if start < total {
                jobs.append(.shard(start..<min(total, start + chunk)))
            }
        }

        struct BestRecord {
            var words: Int
            var position: Int
        }
        struct JobOutput {
            var fixes: [DictationProfile.Fix]?
            var graph: WordGraph?
            var words = 0
            var audioSeconds = 0.0
            var best: BestRecord?
            var byHour: [Int]?
            var byWeekday: [Int]?
            var days: [Date: Int] = [:]
            var wordCounts: [String: Int]?
            var ticCounts: [String: Int]?
            var appCounts: [String: Int]?
            var english = 0
            var french = 0
        }
        final class OutputBuffer: @unchecked Sendable {
            private let lock = NSLock()
            private var storage: [JobOutput]
            init(count: Int) { storage = Array(repeating: JobOutput(), count: count) }
            func store(_ value: JobOutput, at index: Int) {
                lock.withLock { storage[index] = value }
            }
            var items: [JobOutput] { lock.withLock { storage } }
        }

        let plannedJobs = jobs
        let outputs = OutputBuffer(count: plannedJobs.count)
        let graphLimit = 3_000
        let graphRecords = request.brain
            ? (records.count > graphLimit ? Array(records.prefix(graphLimit)) : records)
            : []

        DispatchQueue.concurrentPerform(iterations: plannedJobs.count) { index in
            var output = JobOutput()
            switch plannedJobs[index] {
            case .fixes:
                let calendar = Calendar.current
                output.fixes = ProfileBuilder.analyze(
                    records: fixRecords, hidden: hidden, parts: [.fixes], graph: false, now: now, calendar: calendar
                ).profile.fixes
            case .graph:
                output.graph = WordGraph.build(records: graphRecords, hidden: hidden)
            case .shard(let range):
                let calendar = Calendar.current
                let timeZone = calendar.timeZone
                var dayCache = ShardDayCache()
                var totalWords = 0
                var totalAudio = 0.0
                var best: BestRecord?
                var byHour = needsRhythm ? Array(repeating: 0, count: 24) : []
                var byWeekday = needsRhythm ? Array(repeating: 0, count: 7) : []
                var localDays: [Date: Int] = [:]
                var localWords: [String: Int] = [:]
                var localTics: [String: Int] = [:]
                var localApps: [String: Int] = [:]
                var eng = 0
                var fr = 0

                for position in range {
                    let record = records[position]
                    totalWords += record.wordCount
                    totalAudio += max(0, record.durationSeconds)
                    if let currentBest = best {
                        if currentBest.words < record.wordCount {
                            best = BestRecord(words: record.wordCount, position: position)
                        }
                    } else {
                        best = BestRecord(words: record.wordCount, position: position)
                    }

                    let dayInfo = dayCache.resolve(record.createdAt, calendar: calendar, timeZone: timeZone)
                    localDays[dayInfo.dayStart, default: 0] += record.wordCount
                    if needsRhythm {
                        byHour[dayInfo.hour] += 1
                        byWeekday[dayInfo.weekday] += 1
                    }
                    if needsApps, let app = record.targetApp, !app.isEmpty {
                        localApps[app, default: 0] += 1
                    }
                    if needsLanguages {
                        if TranscriptLanguage.guess(record.finalText) == .english { eng += 1 } else { fr += 1 }
                    }
                    if needsWords, needsTics, record.rawText == record.finalText {
                        let words = ProfileBuilder.tokens(record.finalText)
                        for word in words where !ProfileBuilder.stopWords.contains(word)
                            && ProfileBuilder.isShowable(word) && !hidden.contains(word) {
                            localWords[word, default: 0] += 1
                        }
                        accumulateTics(in: words, into: &localTics)
                    } else {
                        if needsWords {
                            for word in ProfileBuilder.meaningful(record.finalText, hidden: hidden) {
                                localWords[word, default: 0] += 1
                            }
                        }
                        if needsTics {
                            accumulateTics(in: ProfileBuilder.tokens(record.rawText), into: &localTics)
                        }
                    }
                }

                output.words = totalWords
                output.audioSeconds = totalAudio
                output.best = best
                output.days = localDays
                if needsRhythm {
                    output.byHour = byHour
                    output.byWeekday = byWeekday
                }
                if needsApps { output.appCounts = localApps }
                if needsLanguages {
                    output.english = eng
                    output.french = fr
                }
                if needsWords { output.wordCounts = localWords }
                if needsTics { output.ticCounts = localTics }
            }
            outputs.store(output, at: index)
        }

        var totalWords = 0
        var totalAudio = 0.0
        var best: BestRecord?
        var byHour = Array(repeating: 0, count: 24)
        var byWeekday = Array(repeating: 0, count: 7)
        var mergedDays: [Date: Int] = [:]
        var mergedWords: [String: Int] = [:]
        var mergedTics: [String: Int] = [:]
        var mergedApps: [String: Int] = [:]
        var fixes: [DictationProfile.Fix] = []
        var graph: WordGraph?
        var english = 0
        var french = 0

        for output in outputs.items {
            if let f = output.fixes { fixes = f }
            if let g = output.graph { graph = g }
            totalWords += output.words
            totalAudio += output.audioSeconds
            if let b = output.best {
                if let currentBest = best {
                    if currentBest.words < b.words || (currentBest.words == b.words && b.position < currentBest.position) {
                        best = b
                    }
                } else {
                    best = b
                }
            }
            for (day, count) in output.days { mergedDays[day, default: 0] += count }
            if let hours = output.byHour {
                for h in 0..<24 { byHour[h] += hours[h] }
            }
            if let weekdays = output.byWeekday {
                for w in 0..<7 { byWeekday[w] += weekdays[w] }
            }
            if let apps = output.appCounts {
                for (k, v) in apps { mergedApps[k, default: 0] += v }
            }
            english += output.english
            french += output.french
            if let words = output.wordCounts {
                for (k, v) in words { mergedWords[k, default: 0] += v }
            }
            if let tics = output.ticCounts {
                for (k, v) in tics { mergedTics[k, default: 0] += v }
            }
        }

        let calendar = Calendar.current
        let today = calendar.startOfDay(for: now)
        let daily: [Int] = !needsDays ? [] : (0..<DictationProfile.heatmapDays).reversed().map { offset in
            guard let day = calendar.date(byAdding: .day, value: -offset, to: today) else { return 0 }
            return mergedDays[day] ?? 0
        }
        let streak = computeStreaks(Set(mergedDays.keys), today: today, calendar: calendar)
        let seedRecords = best.map { [records[$0.position]] } ?? []
        var profile = ProfileBuilder.build(records: seedRecords, hidden: [], parts: [], now: now, calendar: calendar)
        profile.words = totalWords
        profile.dictations = total
        profile.audioSeconds = totalAudio
        profile.wordsPerMinute = totalAudio >= 10 ? Double(totalWords) / (totalAudio / 60) : nil
        profile.currentStreak = streak.current
        profile.bestStreak = streak.best
        profile.activeDays = mergedDays.count
        profile.byHour = byHour
        profile.byWeekday = byWeekday
        profile.daily = daily
        profile.topWords = needsWords ? topCounts(mergedWords, limit: 40) : []
        profile.tics = needsTics ? topCounts(mergedTics, limit: 8) : []
        profile.fixes = fixes
        profile.apps = needsApps ? topCounts(mergedApps, limit: 6) : []
        profile.englishDictations = needsLanguages ? english : 0
        profile.frenchDictations = needsLanguages ? french : 0
        return (profile, graph)
    }

    private struct ShardDayCache {
        private var cachedStart: Date = .distantPast
        private var cachedEnd: Date = .distantPast
        private var weekday = 0
        private var hasNoDSTInsideDay = false

        mutating func resolve(_ date: Date, calendar: Calendar, timeZone: TimeZone) -> (dayStart: Date, hour: Int, weekday: Int) {
            if date >= cachedStart, date < cachedEnd {
                let hour: Int
                if hasNoDSTInsideDay {
                    hour = min(23, max(0, Int(date.timeIntervalSince(cachedStart) / 3_600)))
                } else {
                    hour = calendar.component(.hour, from: date)
                }
                return (cachedStart, hour, weekday)
            }
            let dayStart = calendar.startOfDay(for: date)
            if let nextDay = calendar.date(byAdding: .day, value: 1, to: dayStart) {
                cachedStart = dayStart
                cachedEnd = nextDay
                weekday = (calendar.component(.weekday, from: date) + 5) % 7
                let nextDST = timeZone.nextDaylightSavingTimeTransition(after: dayStart)
                hasNoDSTInsideDay = (nextDST == nil || nextDST! >= nextDay)
                && abs(nextDay.timeIntervalSince(dayStart) - 86_400) < 1
                let hour = hasNoDSTInsideDay
                    ? min(23, max(0, Int(date.timeIntervalSince(dayStart) / 3_600)))
                    : calendar.component(.hour, from: date)
                return (dayStart, hour, weekday)
            }
            return (
                dayStart,
                calendar.component(.hour, from: date),
                (calendar.component(.weekday, from: date) + 5) % 7
            )
        }
    }

    private static func computeStreaks(_ days: Set<Date>, today: Date, calendar: Calendar) -> (current: Int, best: Int) {
        var best = 0
        var run = 0
        var previous: Date?
        for day in days.sorted() {
            if let previous, calendar.date(byAdding: .day, value: 1, to: previous) == day { run += 1 } else { run = 1 }
            best = max(best, run)
            previous = day
        }
        guard let yesterday = calendar.date(byAdding: .day, value: -1, to: today) else { return (0, best) }
        var current = 0
        var cursor: Date? = days.contains(today) ? today : days.contains(yesterday) ? yesterday : nil
        while let day = cursor, days.contains(day) {
            current += 1
            cursor = calendar.date(byAdding: .day, value: -1, to: day)
        }
        return (current, best)
    }

    private static func accumulateTics(in words: [String], into counts: inout [String: Int]) {
        guard !words.isEmpty else { return }
        var next = Array(repeating: 0, count: ticWords.count)
        for index in words.indices {
            guard let candidates = ticStarts[words[index]] else { continue }
            for tic in candidates where index >= next[tic] {
                let phrase = ticWords[tic]
                guard index + phrase.count <= words.count,
                      phrase.indices.allSatisfy({ words[index + $0] == phrase[$0] }) else { continue }
                counts[ProfileBuilder.ticPhrases[tic], default: 0] += 1
                next[tic] = index + phrase.count + 1
            }
        }
    }

    private static func topCounts(_ counts: [String: Int], limit: Int) -> [DictationProfile.Count] {
        counts.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
            .prefix(limit)
            .map { DictationProfile.Count(label: $0.key, count: $0.value) }
    }

    /// La carte a été calculée : la montrer ne ferait pas voir un chiffre vide.
    func has(_ card: ProfileCard) -> Bool {
        card.part.map { request.parts.contains($0) } ?? (graph != nil)
    }
}

/// Ce dont dépendent les sujets affichés : l'historique, l'analyse gardée, le modèle de correction et le portrait.
struct TopicsRequest: Equatable, Sendable {
    var history: Int
    var analysis: TopicAnalysis?
    var model: String?
    var portrait: Bool
}

/// Sujets prêts à afficher : leur cerveau et les coûts estimés des analyses possibles.
struct TopicsSnapshot: Sendable {
    var request: TopicsRequest
    /// Cerveau par sujets, sans les dictées supprimées depuis l'analyse ; vide sans analyse.
    var graph: WordGraph
    var dictations: Int
    /// Analyse de tout l'historique (première analyse ou « Tout relire »), portrait compris s'il est demandé.
    var launch: TopicEstimate
    /// Une semaine type : les dictées des 4 dernières semaines divisées par 4.
    var weekly: TopicEstimate
    /// Dictées arrivées depuis l'analyse, et le coût de leur lecture.
    var fresh: Int
    var update: TopicEstimate

    static func compute(_ request: TopicsRequest, sources: [TopicSource]) -> TopicsSnapshot {
        let existing = Set(sources.map(\.id))
        let fresh = request.analysis?.newSources(in: sources) ?? []
        return TopicsSnapshot(
            request: request,
            graph: request.analysis.map { WordGraph.topics($0.pruned(keeping: existing)) } ?? .empty,
            dictations: sources.count,
            launch: TopicAnalyzer.estimate(sources, model: request.model, portrait: request.portrait),
            weekly: TopicAnalyzer.weeklyEstimate(sources, model: request.model, portrait: request.portrait),
            fresh: fresh.count,
            update: TopicAnalyzer.estimate(fresh, model: request.model, portrait: request.portrait)
        )
    }
}

/// Calculs du Profil, hors du fil principal et gardés en mémoire. Rouvrir le Profil montre aussitôt le dernier
/// calcul ; une nouvelle dictée, une autre période ou une carte rallumée le refont en arrière-plan, et l'écran garde
/// l'ancien jusque-là. Une carte masquée n'est pas calculée. Les sujets (leur cerveau et les coûts estimés) suivent le
/// même chemin. Rien n'est écrit sur le disque.
@MainActor
@Observable
final class ProfileLoader {
    static let shared = ProfileLoader()

    private(set) var snapshot: ProfileSnapshot?
    private(set) var topics: TopicsSnapshot?
    @ObservationIgnored private var pending: ProfileRequest?
    @ObservationIgnored private var pendingTopics: TopicsRequest?
    /// Calculs en cours (exposés pour les tests).
    @ObservationIgnored private(set) var task: Task<Void, Never>?
    @ObservationIgnored private(set) var topicsTask: Task<Void, Never>?

    /// Demande le Profil pour ces entrées : déjà calculé, rien à faire ; sinon un calcul en arrière-plan.
    func load(_ request: ProfileRequest, model: AppModel) {
        if let snapshot, snapshot.request.covers(request) {
            // Un calcul lancé pour une autre demande (période changée puis remise) ne doit pas remplacer celui-ci.
            task?.cancel()
            task = nil
            pending = nil
            return
        }
        guard pending != request else { return }
        task?.cancel()
        pending = request
        let records = model.records(in: request.period)
        task = Task { [weak self] in
            let computed = await Task.detached(priority: .userInitiated) {
                ProfileSnapshot.compute(request, records: records)
            }.value
            guard let self, !Task.isCancelled, self.pending == request else { return }
            self.snapshot = computed
            self.pending = nil
            self.task = nil
        }
    }

    /// Profil préparé à l'ouverture de la fenêtre : le premier passage dans Profil le trouve déjà calculé.
    func prepare(_ model: AppModel) {
        load(ProfileRequest(model: model), model: model)
    }

    /// Demande les sujets (cerveau et coûts) pour ces entrées ; calculés en arrière-plan s'ils ont changé.
    func loadTopics(_ request: TopicsRequest, model: AppModel) {
        if topics?.request == request {
            topicsTask?.cancel()
            topicsTask = nil
            pendingTopics = nil
            return
        }
        guard pendingTopics != request else { return }
        topicsTask?.cancel()
        pendingTopics = request
        let records = model.history
        topicsTask = Task { [weak self] in
            let computed = await Task.detached(priority: .userInitiated) {
                let sources = records.map(TopicSource.init)
                return TopicsSnapshot.compute(request, sources: sources)
            }.value
            guard let self, !Task.isCancelled, self.pendingTopics == request else { return }
            self.topics = computed
            self.pendingTopics = nil
            self.topicsTask = nil
        }
    }
}
