import Foundation

/// Texte du flux, segment après segment. xAI envoie des morceaux finaux (`is_final`), puis l'énoncé entier recousu
/// (`speech_final`), où une virgule, une majuscule ou un mot changent parfois : le second remplace les premiers. Leurs
/// horaires le disent ; sans horaires, leurs mots.
public struct TranscriptAssembler: Equatable, Sendable {
    /// Segment final, tel que reçu.
    private struct Segment: Equatable, Sendable {
        var text: String
        var span: SpeechSpan?
        /// Espaces (UTF-16) où le serveur avait coupé cet énoncé recousu.
        var joins: [Int] = []
    }

    public private(set) var displayText = ""
    private var segments: [Segment] = []
    /// Premier segment de l'énoncé en cours.
    private var utteranceStart = 0
    private var live = ""
    private var doneText: String?
    /// Le dernier segment qui a contribué est final, et aucun intermédiaire ne le suit.
    private var tailIsFinal = false
    /// Plus grande fin (start + duration) parmi les segments finaux.
    public private(set) var finalizedCoverageEnd: Double?

    private let language: DictationLanguage

    /// `language` : la langue réglée. Les morceaux coupés par une pause ne se recollent qu'en français et en anglais.
    public init(language: DictationLanguage = .french) { self.language = language }

    /// Vrai seulement si la dernière portion est verrouillée par un segment final.
    /// `transcript.done` seul ne suffit pas : son texte peut recopier l'intermédiaire.
    public var endingFinalized: Bool {
        tailIsFinal && live.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    public var bestText: String {
        let shown = displayText.trimmingCharacters(in: .whitespacesAndNewlines)
        let closed = softenedDone()
        if !tailIsFinal {
            return closed.isEmpty ? shown : closed
        }
        // Un `done` plus court que le dernier final est un intermédiaire périmé.
        if closed.isEmpty || shown.count > closed.count { return shown }
        return closed
    }

    /// De l'audio est parti après le dernier segment final : la fin n'est plus verrouillée.
    public mutating func noteAudioAfterFinal() {
        tailIsFinal = false
    }

    public mutating func apply(_ event: XAIEvent) {
        switch event {
        case .created, .other:
            break
        case .error:
            break
        case .partial(let text, let isFinal, let speechFinal, let span):
            if speechFinal || isFinal {
                absorb(text, span: span, closesUtterance: speechFinal)
                live = ""
                tailIsFinal = true
                if let span, span.end > 0 {
                    finalizedCoverageEnd = max(finalizedCoverageEnd ?? 0, span.end)
                }
            } else {
                live = text
                if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    tailIsFinal = false
                }
            }
            refresh()
        case .done(let text):
            doneText = text
            if !tailIsFinal, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                displayText = softenedDone()
            }
        }
    }

    public mutating func apply(_ event: OpenAITranscriptEvent) {
        switch event {
        case .delta(let delta):
            live += delta
            refresh()
        case .completed(let transcript):
            let trimmed = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                doneText = transcript
                displayText = transcript
                segments = [Segment(text: trimmed)]
                utteranceStart = 0
                live = ""
            }
        case .error, .other:
            break
        }
    }

    /// Segments finaux mis bout à bout.
    private var committed: String { segments.map(\.text).joined(separator: " ") }

    /// Positions (UTF-16) des espaces posées entre deux segments de `committed`, examinées par `PauseJoin`.
    private var joins: [Int] {
        var position = 0, result: [Int] = []
        for (index, segment) in segments.enumerated() {
            if index > 0 {
                result.append(position)
                position += 1
            }
            result += segment.joins.map { position + $0 }
            position += segment.text.utf16.count
        }
        return result
    }

    private mutating func absorb(_ text: String, span: SpeechSpan?, closesUtterance: Bool) {
        let segment = Segment(text: text.trimmingCharacters(in: .whitespacesAndNewlines), span: span)
        defer { if closesUtterance { utteranceStart = segments.count } }
        guard !segment.text.isEmpty else { return }
        if span?.start != nil, segments.allSatisfy({ $0.span?.start != nil }) {
            placeByTime(segment)
        } else {
            placeByWords(segment, closesUtterance: closesUtterance)
        }
    }

    /// Écart admis entre les bords de deux segments qui portent le même audio, en secondes.
    private static let tolerance = 0.05

    /// Un segment remplace les morceaux qui tombent dans son intervalle, et s'ajoute sinon, même s'il redit le mot
    /// précédent (« 4 12 », puis « 12 »).
    private mutating func placeByTime(_ segment: Segment) {
        func isInside(_ inner: Segment, _ outer: Segment) -> Bool {
            guard let inner = inner.span, let outer = outer.span, let start = inner.start, let floor = outer.start else { return false }
            return start >= floor - Self.tolerance && inner.end <= outer.end + Self.tolerance
        }
        let covered = segments.indices.filter { isInside(segments[$0], segment) }
        if let first = covered.first, let last = covered.last, isRewording(segment.text, of: segments[first...last]) {
            replace(first...last, with: segment)
        } else if !segments.contains(where: { isInside(segment, $0) && contains($0.text, segment.text) }) {
            segments.append(segment)
        }
    }

    /// Des horaires faux (tous à zéro) feraient d'un nouvel énoncé le remplaçant du précédent : trois mots et plus dont aucun ne
    /// revient sont une autre parole.
    private func isRewording(_ text: String, of pieces: ArraySlice<Segment>) -> Bool {
        let old = pieces.flatMap { CorrectionPatch.words(in: $0.text).map(\.key) }
        return old.count < 3 || !Set(old).isDisjoint(with: CorrectionPatch.words(in: text).map(\.key))
    }

    private func contains(_ text: String, _ part: String) -> Bool {
        " \(TranscriptEquivalence.normalize(text, language: language)) ".contains(" \(TranscriptEquivalence.normalize(part, language: language)) ")
    }

    private mutating func placeByWords(_ segment: Segment, closesUtterance: Bool) {
        let committed = committed, text = segment.text
        if closesUtterance, restitches(text) {
            replace(utteranceStart...(segments.count - 1), with: segment)
        } else if committed.isEmpty {
            segments = [segment]
        } else if committed.hasSuffix(text) {
            return
        } else if text.hasPrefix(committed) {
            // Segment cumulatif : il reprend le texte déjà validé, puis le prolonge.
            let rest = String(text.dropFirst(committed.count))
            if rest.first?.isWhitespace == true {
                segments.append(Segment(text: rest.trimmingCharacters(in: .whitespacesAndNewlines), span: segment.span))
            } else {
                segments[segments.count - 1].text += rest
            }
        } else {
            segments.append(segment)
        }
    }

    /// L'énoncé recousu prend la place de ses morceaux. S'il a les mêmes mots, leurs jonctions le suivent : le point qu'une pause
    /// avait posé s'y adoucit encore.
    private mutating func replace(_ range: ClosedRange<Int>, with segment: Segment) {
        var segment = segment
        let pieces = segments[range].map { CorrectionPatch.words(in: $0.text).map(\.key) }
        let words = CorrectionPatch.words(in: segment.text)
        if pieces.count > 1, pieces.flatMap({ $0 }) == words.map(\.key) {
            var count = 0
            for piece in pieces.dropLast() {
                count += piece.count
                guard count > 0, count < words.count else { continue }
                // L'espace qui précède le premier mot du morceau suivant.
                segment.joins.append(segment.text.utf16.distance(from: segment.text.startIndex, to: words[count].range.lowerBound) - 1)
            }
        }
        segments.replaceSubrange(range, with: [segment])
        utteranceStart = min(utteranceStart, range.lowerBound)
    }

    /// Ce texte reprend l'énoncé en cours depuis son début : au moins la moitié des mots de tous ses morceaux, et de ceux
    /// qui précèdent le dernier. Un `speech_final` qui ne porterait que le dernier morceau s'ajoute, il ne remplace rien.
    private func restitches(_ text: String) -> Bool {
        let pieces = segments[min(utteranceStart, segments.count)...].map(\.text)
        guard let last = pieces.last, !text.hasPrefix(committed),
              TranscriptEquivalence.overlaps(pieces.joined(separator: " "), text, language: language) else { return false }
        guard pieces.count > 1 else { return true }
        let head = pieces.dropLast().joined(separator: " ")
        if TranscriptEquivalence.overlaps(head, text, language: language) { return true }
        // Début d'un ou deux mots, relu autrement : l'énoncé entier compte plus de mots que son dernier morceau.
        return WordCount.count(head) <= 2 && WordCount.count(text) > WordCount.count(last)
    }

    /// L'intermédiaire en cours n'est jamais adouci : sa longueur change encore, et le texte entendu ne doit pas hésiter
    /// entre un point et une virgule. Sa jonction est tranchée quand il devient final.
    private mutating func refresh() {
        let committed = committed, settled = soften(committed, joins: joins)
        if committed.isEmpty {
            displayText = live
        } else if live.isEmpty {
            displayText = settled
        } else if live.hasPrefix(committed) {
            displayText = settled + String(live.dropFirst(committed.count))
        } else {
            displayText = settled + " " + live
        }
    }

    /// « So », « for », « et » sont des mots de liaison en français ou en anglais, pas ailleurs.
    private func soften(_ text: String, joins: [Int]) -> String {
        joins.isEmpty || !language.spoken(in: text).hasGrammar ? text : PauseJoin.soften(text, joins: joins)
    }

    /// `transcript.done` répète souvent les segments finaux : il reçoit alors les mêmes jonctions adoucies.
    private func softenedDone() -> String {
        let closed = (doneText ?? "").trimmingCharacters(in: .whitespacesAndNewlines), committed = committed
        guard !committed.isEmpty, closed.hasPrefix(committed) else { return closed }
        return soften(closed, joins: joins + Self.boundary(after: committed, in: closed))
    }

    /// Jonction entre un texte validé et la suite qui le reprend, si une espace les sépare.
    private static func boundary(after prefix: String, in text: String) -> [Int] {
        let position = prefix.utf16.count
        guard text.utf16.count > position + 1, (text as NSString).character(at: position) == 0x20 else { return [] }
        return [position]
    }
}
