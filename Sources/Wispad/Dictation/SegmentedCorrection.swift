import Foundation
import WispadCore

/// Correction d'une dictée, en un appel ou par phrases : celles que la suite ne changera plus (`StableSegments`) partent pendant la
/// parole, et l'arrêt n'attend que les derniers mots. Une par écoute ; Échap arrête tout.
@MainActor
final class SegmentedCorrection {
    typealias Reason = PreparedCorrectionTrace.Reason
    typealias Request = @MainActor () async -> CorrectionRequest

    /// Attente, invisible, de la seconde écoute avant d'envoyer une phrase pendant la parole.
    static let hearingWait: TimeInterval = 1
    /// Au-delà, les passages à corriger coûtent plus qu'une seule correction.
    static let maximumPieces = 3
    static let maximumFailures = 2

    private struct Passage {
        let source: String
        let wording: TranscriptEquivalence.Wording
        let ledger: CorrectionLedger
    }

    private var stable: StableSegments
    private var passages: [Passage] = []
    private var assemblies: [CorrectionLedger] = []
    private var failures = 0
    private var settledRank = 0
    /// Arrêt demandé : plus aucune phrase ne se fige.
    private var closing = false
    private let hearing: @MainActor () -> String?
    private let clean: @MainActor (String, CorrectionRequest, SpeechRequest) async -> CleanupOutcome
    private let started: @MainActor (CorrectionLedger, Reason?) -> Void

    /// `hearing` : la seconde écoute, telle qu'elle est maintenant ; `started` : un appel est parti, à compter une fois.
    init(limits: StableSegments.Limits = StableSegments.Limits(), hearing: @escaping @MainActor () -> String?,
         clean: @escaping @MainActor (String, CorrectionRequest, SpeechRequest) async -> CleanupOutcome,
         started: @escaping @MainActor (CorrectionLedger, Reason?) -> Void) {
        stable = StableSegments(limits: limits)
        self.hearing = hearing
        self.clean = clean
        self.started = started
    }

    /// Autant d'appels en vol que permis : une pause ne prépare rien de plus.
    var isBusy: Bool { passages.filter { $0.ledger.isPending }.count >= stable.limits.inFlight }

    /// Texte que le moteur ne changera plus, numéroté à son arrivée : la phrase qu'il fige part tout de suite. `request` : la demande
    /// pour tout ce texte.
    func settled(_ text: String, rank: Int, speech: SpeechRequest, request: @escaping Request) {
        guard !closing, rank > settledRank else { return }
        settledRank = rank
        guard let segment = stable.settle(text) else { return }
        let before = stable.pieces(of: text).prefix { $0 != .frozen(segment) }.map(\.text).joined(separator: " ")
        let passage = usable(segment.source) ?? start(segment.source, isPassage: true, reason: .segment, speech: speech) { [self] in
            await waitForHearing(of: before + " " + segment.source)
            return await request().passage(segment.source, after: before)
        }
        Task {
            if await passage.ledger.task.value.outcome.draft != nil {
                stable.confirm(segment.id)
            } else {
                // Rendue : elle repartira avec la suite, ou avec les derniers mots.
                stable.release(segment.id)
                failures += 1
            }
        }
    }

    /// Correction de tout ce texte, dont `request` est la demande. Les phrases figées gardent la leur, le reste part maintenant. Sans
    /// phrase figée, un seul appel. `reason` : nil pour le texte retenu.
    func correct(_ text: String, reason: Reason?, speech: SpeechRequest, request: @escaping Request) -> CorrectionLedger {
        let pieces = stable.pieces(of: text)
        guard pieces.contains(where: \.isFrozen) else {
            let whole = start(text, isPassage: false, reason: reason, speech: speech, request: request).ledger
            if stable.count > 0 {
                whole.departure.segments = trace(pieces, whole: StableSegments.erases(text) ? .erased : failures > 0 ? .failures : nil)
            }
            return whole
        }
        let departure = CorrectionLedger.Departure()
        let ledger = CorrectionLedger(task: Task { [self] in
            await assemble(text, pieces, reason: reason, speech: speech, request: request, departure: departure)
        }, departure: departure)
        assemblies.append(ledger)
        return ledger
    }

    /// Un mot nouveau : cette correction ne vaut plus pour tout le texte. Une phrase figée, ou que la suite figera sans doute, garde
    /// la sienne.
    func outdate(_ ledger: CorrectionLedger) {
        ledger.departure.parts.forEach(outdate)
        guard ledger.isPending else { return }
        if let passage = passages.first(where: { $0.ledger === ledger }), isExpected(passage) { return }
        ledger.discardIfPending()
    }

    func close() { closing = true }

    func cancel() {
        closing = true
        (assemblies + passages.map(\.ledger)).forEach { $0.task.cancel() }
    }

    // MARK: Passages

    private func isExpected(_ passage: Passage) -> Bool {
        stable.segments.contains { $0.wording == passage.wording } || (!closing && stable.expects(passage.source))
    }

    /// Correction déjà faite, ou en route, qui vaut pour ce passage. `divergences` : ce que la seconde écoute y relève maintenant ;
    /// un passage parti sans le savoir ne vaut plus.
    private func usable(_ source: String, divergences: [LocalDivergence] = []) -> Passage? {
        let wording = TranscriptEquivalence.Wording(source)
        return passages.last { passage in
            guard !passage.ledger.discarded, passage.wording == wording else { return false }
            if let ready = passage.ledger.ready, ready.outcome.draft == nil { return false }
            guard let known = passage.ledger.departure.request?.localDivergences else { return true }
            return divergences.allSatisfy { divergence in known.contains { $0.matches(divergence) } }
        }
    }

    private func start(_ source: String, isPassage: Bool, reason: Reason?, speech: SpeechRequest, request: @escaping Request) -> Passage {
        var speech = speech
        speech.isPassage = isPassage
        // Personne n'attend encore une correction préparée pendant la parole.
        speech.overlapsSlowCleanup = reason != .pause && reason != .segment
        let departure = CorrectionLedger.Departure()
        let ledger = CorrectionLedger(task: Task { [clean, speech] in
            let request = await request()
            guard !Task.isCancelled else { return PreparedCorrection(outcome: CleanupOutcome(text: source), milliseconds: 0) }
            departure.request = request
            departure.at = KeyboardTap.now()
            let began = Date()
            return PreparedCorrection(outcome: await clean(source, request, speech), milliseconds: DictationCoordinator.milliseconds(since: began))
        }, departure: departure)
        let passage = Passage(source: source, wording: TranscriptEquivalence.Wording(source), ledger: ledger)
        passages.append(passage)
        started(ledger, reason)
        return passage
    }

    private func waitForHearing(of text: String) async {
        let words = WordCount.count(text) * 9 / 10, deadline = Date().addingTimeInterval(Self.hearingWait)
        while !closing, !Task.isCancelled, Date() < deadline, let heard = hearing(), WordCount.count(heard) < words {
            try? await Task.sleep(for: .milliseconds(50))
        }
    }

    // MARK: Assemblage

    private func assemble(_ text: String, _ pieces: [StableSegments.Piece], reason: Reason?, speech: SpeechRequest, request: Request,
                          departure: CorrectionLedger.Departure) async -> PreparedCorrection {
        let whole = await request()
        guard !Task.isCancelled else { return PreparedCorrection(outcome: CleanupOutcome(text: text), milliseconds: 0) }
        departure.at = KeyboardTap.now()
        let began = Date()
        func entire(_ why: SegmentTrace.Whole) async -> PreparedCorrection {
            let ledger = start(text, isPassage: false, reason: reason, speech: speech) { whole }.ledger
            departure.parts = [ledger]
            departure.segments = trace(pieces, whole: why)
            var prepared = await ledger.task.value
            prepared.milliseconds = DictationCoordinator.milliseconds(since: began)
            return prepared
        }
        if let why = objection(to: whole, pieces, reason: reason) { return await entire(why) }

        let facing = whole.alternativeTranscript.map { stable.facing(pieces, in: $0) }
        var before = ""
        let parts = pieces.enumerated().map { index, piece -> Passage in
            let source = piece.text, demand = whole.passage(source, after: before, alternative: facing?[index])
            before += (before.isEmpty ? "" : " ") + source
            return usable(source, divergences: demand.localDivergences)
                ?? start(source, isPassage: true, reason: reason, speech: speech) { demand }
        }
        departure.parts = parts.map(\.ledger)
        departure.segments = trace(pieces)
        var outcomes: [CleanupOutcome] = []
        for part in parts { outcomes.append(await part.ledger.task.value.outcome) }
        guard !Task.isCancelled, var outcome = outcomes.last else {
            return PreparedCorrection(outcome: CleanupOutcome(text: text), milliseconds: 0)
        }
        guard let joined = await TextCleaner.join(zip(parts, outcomes).map { ($0.source, $1.draft) }, request: whole) else {
            return await entire(.refused)
        }
        // L'appel du dernier passage est le plus récent : il dit quel service répond.
        outcome.text = joined
        outcome.draft = nil
        outcome.uncorrected = outcomes.contains(where: \.uncorrected)
        return PreparedCorrection(outcome: outcome, milliseconds: DictationCoordinator.milliseconds(since: began))
    }

    /// Ce qui rend plus sûre une correction de la dictée entière.
    private func objection(to request: CorrectionRequest, _ pieces: [StableSegments.Piece], reason: Reason?) -> SegmentTrace.Whole? {
        if failures >= Self.maximumFailures { return .failures }
        if pieces.filter({ !$0.isFrozen }).count > Self.maximumPieces { return .pieces }
        let language = CorrectionPrompt.language(for: request)
        let sent = pieces.filter(\.isFrozen).compactMap { usable($0.text)?.ledger.departure.request }
        if sent.contains(where: { CorrectionPrompt.language(for: $0) != language }) { return .language }
        // À une pause, la seconde écoute est encore en retard : elle ne dit rien.
        if reason != .pause, let heard = hearing(), !TranscriptEquivalence.normalize(heard).isEmpty,
           !TranscriptConsensus.assess(stream: request.transcript, localHearing: heard).agreed { return .hearings }
        return nil
    }

    private func trace(_ pieces: [StableSegments.Piece], whole: SegmentTrace.Whole? = nil) -> SegmentTrace {
        let kept = whole == nil ? pieces.filter(\.isFrozen).count : 0
        let words = pieces.filter { whole != nil || !$0.isFrozen }.reduce(0) { $0 + WordCount.count($1.text) }
        return SegmentTrace(kept: kept, returned: stable.count - kept, remainingWords: words, whole: whole)
    }
}
