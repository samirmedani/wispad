import Foundation

/// Phrases terminées pendant la parole : corrigées une fois, puis figées. Reçoit le texte que le moteur de transcription ne
/// changera plus, rend la phrase à corriger maintenant, puis découpe le texte retenu entre ce qui est déjà corrigé et ce qui
/// reste. Type pur : ni réseau, ni horloge.
public struct StableSegments: Equatable, Sendable {
    public struct Limits: Equatable, Sendable {
        /// En dessous, la dictée part en un seul appel : la couper ne ferait rien gagner.
        public var minimumText = 25
        /// Une phrase courte attend la suivante : un appel par petite phrase coûterait plus qu'il ne rapporte.
        public var minimumWords = 10
        /// Une phrase n'est figée qu'une fois la suivante entendue sur ce nombre de mots, ou celle d'après si elle est plus brève :
        /// une reprise (« non, mercredi ») ou une liste (« Du pain. Du lait. ») s'y voit.
        public var lookahead = 6
        public var maximumSegments = 8
        /// Corrections en vol en même temps.
        public var inFlight = 2

        public init() {}
    }

    public struct Segment: Equatable, Sendable {
        public let id: Int
        /// La phrase telle qu'entendue, telle qu'envoyée à la correction.
        public let source: String
        public let wording: TranscriptEquivalence.Wording
        /// Sa correction est revenue.
        public fileprivate(set) var isCorrected = false

        init(id: Int, source: String) {
            self.id = id
            self.source = source
            wording = TranscriptEquivalence.Wording(source)
        }
    }

    /// Un morceau du texte retenu.
    public enum Piece: Equatable, Sendable {
        case frozen(Segment)
        case fresh(String)

        public var text: String {
            switch self {
            case .frozen(let segment): return segment.source
            case .fresh(let text): return text
            }
        }

        public var isFrozen: Bool { if case .frozen = self { true } else { false } }
    }

    /// Pourquoi plus rien n'est figé jusqu'à la fin de la dictée.
    public enum Hold: String, Sendable {
        /// Liste ou mise en page dictée : le bloc reste entier, avec la phrase qui l'annonce.
        case structure
        /// La personne efface ou recommence : la dictée entière est relue par le modèle.
        case erased
    }

    public private(set) var segments: [Segment] = []
    public private(set) var hold: Hold?
    /// Phrases figées depuis le début, celles qui ont été rendues comprises.
    public private(set) var count = 0
    public let limits: Limits

    public init(limits: Limits = Limits()) { self.limits = limits }

    /// `text` : tout ce que le moteur a figé depuis le début, jamais un texte provisoire. Rend la phrase à corriger maintenant.
    public mutating func settle(_ text: String) -> Segment? {
        guard hold == nil, Self.words(text).count >= limits.minimumText else { return nil }
        let standing = placements(in: text)
        // Une phrase que le moteur a changée depuis, ou que la suite reprend, redevient libre.
        segments = standing.map(\.segment)
        let rest = standing.last.map { String(text[$0.range.upperBound...]) } ?? text
        if Self.erases(rest) {
            hold = .erased
            segments = []
            return nil
        }
        if Self.structures(rest) {
            hold = .structure
            return nil
        }
        guard segments.count < limits.maximumSegments,
              segments.filter({ !$0.isCorrected }).count < limits.inFlight else { return nil }
        for cut in Self.sentenceEnds(in: rest).reversed() {
            let head = Self.trimmed(rest[..<cut])
            guard Self.words(head).count >= limits.minimumWords else { break }
            guard isSettled(head, by: String(rest[cut...])) else { continue }
            let segment = Segment(id: count, source: head)
            count += 1
            segments.append(segment)
            return segment
        }
        return nil
    }

    /// Ce qui suit est assez long pour montrer qu'il ne change plus rien à la phrase d'avant.
    private func isSettled(_ head: String, by next: String) -> Bool {
        let following = Self.sentences(next).prefix(2)
        guard let opening = following.first else { return false }
        func isBrief(_ sentence: String) -> Bool { Self.words(sentence).count < limits.lookahead }
        // Une phrase brève compte avec celle d'après ; deux brèves de suite sont peut-être une liste.
        if isBrief(opening), following.count < 2 || isBrief(following[1]) || Self.sentences(head).last.map(isBrief) == true { return false }
        // Le point d'une pause peut couper une phrase en deux : « … jeudi matin. Parce que la vitre est fendue. »
        return !Self.repairs(next) && !PauseJoin.opensWithLink(opening)
    }

    /// Phrase terminée que la suite figera sans doute telle quelle : sa correction, déjà partie, servira.
    public func expects(_ sentence: String) -> Bool {
        let count = Self.words(sentence).count
        return hold == nil && segments.count < limits.maximumSegments && Self.mark(sentence.suffix(2)) != nil && count >= limits.minimumWords
            && (!segments.isEmpty || count + limits.lookahead >= limits.minimumText)
    }

    public mutating func confirm(_ id: Int) {
        guard let index = segments.firstIndex(where: { $0.id == id }) else { return }
        segments[index].isCorrected = true
    }

    /// Correction échouée ou refusée : la phrase redevient libre et repart avec la suite.
    public mutating func release(_ id: Int) { segments.removeAll { $0.id == id } }

    /// Le texte retenu, flux ou enregistrement. Une phrase figée n'est reprise que si ses mots s'y trouvent d'un seul tenant,
    /// dans l'ordre, avec la même fin de phrase ; tout le reste est à corriger. Bout à bout, les morceaux redonnent le texte.
    public func pieces(of text: String) -> [Piece] {
        let bare = Self.trimmed(text)
        guard !bare.isEmpty else { return [] }
        guard hold != .erased else { return [.fresh(bare)] }
        var result: [Piece] = []
        var position = text.startIndex
        for placement in placements(in: text) {
            let before = Self.trimmed(text[position..<placement.range.lowerBound])
            if !before.isEmpty { result.append(.fresh(before)) }
            result.append(.frozen(placement.segment))
            position = placement.range.upperBound
        }
        let rest = Self.trimmed(text[position...])
        if !rest.isEmpty { result.append(.fresh(rest)) }
        return result
    }

    /// Ce que `other`, une autre écoute de la même dictée, dit à la place de chaque morceau à corriger ; nil sans équivalent.
    public func facing(_ pieces: [Piece], in other: String) -> [String?] {
        let kept = pieces.compactMap { if case .frozen(let segment) = $0 { segment.id } else { nil } }
        let places = located(in: other).filter { kept.contains($0.segment.id) }
        guard places.count == kept.count else { return pieces.map { _ in nil } }
        var passed = 0
        return pieces.map { piece in
            guard case .fresh = piece else {
                passed += 1
                return nil
            }
            let start = passed == 0 ? other.startIndex : places[passed - 1].range.upperBound
            let end = passed == places.count ? other.endIndex : places[passed].range.lowerBound
            let text = Self.trimmed(other[start..<end])
            return text.isEmpty ? nil : text
        }
    }

    // MARK: Place des phrases figées

    private struct Placement {
        var segment: Segment
        var range: Range<String.Index>
    }

    private func located(in text: String) -> [Placement] {
        let words = Self.words(text)
        var found: [Placement] = []
        var position = 0
        for segment in segments {
            let keys = Self.words(segment.source).map(\.key)
            guard !keys.isEmpty, words.count - position >= keys.count,
                  let start = (position...(words.count - keys.count)).first(where: { index in
                      zip(words[index..<index + keys.count], keys).allSatisfy { $0.key == $1 }
                  }) else { continue }
            let last = words[start + keys.count - 1].range.upperBound, end = Self.closed(last, in: text)
            guard Self.mark(text[last..<end]) == Self.mark(segment.source[...]) else { continue }
            let opening = start == 0 ? text.startIndex : Self.closed(words[start - 1].range.upperBound, in: text)
            found.append(Placement(segment: segment, range: opening..<end))
            position = start + keys.count
        }
        return found
    }

    /// Phrases figées qui valent encore : pas celle que la suite reprend (« Non, mercredi. ») ou transforme en liste, et aucune
    /// si la personne efface ce qu'elle a dit.
    private func placements(in text: String) -> [Placement] {
        let all = located(in: text)
        var standing: [Placement] = []
        for (index, placement) in all.enumerated() {
            let next = String(text[placement.range.upperBound..<(index + 1 < all.count ? all[index + 1].range.lowerBound : text.endIndex)])
            if Self.erases(next) { return [] }
            if !Self.repairs(next), !Self.structures(next) { standing.append(placement) }
        }
        let opening = all.first.map { String(text[..<$0.range.lowerBound]) } ?? ""
        return Self.erases(opening) ? [] : standing
    }

    // MARK: Lecture du texte

    struct Word {
        let range: Range<String.Index>
        let key: String
    }

    /// Mots entre espaces, élisions comprises (« d'accord »), sans ponctuation aux bords ni majuscules.
    static func words(_ text: String) -> [Word] {
        text.split(whereSeparator: \.isWhitespace).compactMap { part in
            guard let first = part.firstIndex(where: { $0.isLetter || $0.isNumber }),
                  let last = part.lastIndex(where: { $0.isLetter || $0.isNumber }) else { return nil }
            let range = first..<text.index(after: last)
            return Word(range: range, key: text[range].lowercased().replacingOccurrences(of: "’", with: "'"))
        }
    }

    private static func trimmed(_ text: Substring) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
    private static func trimmed(_ text: String) -> String { trimmed(text[...]) }

    /// Fin d'un mot, avec la ponctuation qui le ferme : « ? », « ! », « : » et « » » s'écrivent après une espace en français.
    private static func closed(_ index: String.Index, in text: String) -> String.Index {
        var end = index
        while true {
            end = text[end...].firstIndex(where: \.isWhitespace) ?? text.endIndex
            guard let next = text[end...].firstIndex(where: { !$0.isWhitespace || $0.isNewline }), "?!:;»".contains(text[next]) else { return end }
            end = next
        }
    }

    /// Signe qui ferme une phrase.
    private static func mark(_ ending: Substring) -> Character? { ending.last { ".?!…".contains($0) } }

    /// Fins de phrase sûres : « . », « ? » ou « ! », puis une espace et une majuscule, hors abréviation, initiale, guillemets ou
    /// parenthèse encore ouverts.
    static func sentenceEnds(in text: String) -> [String.Index] {
        var result: [String.Index] = []
        var quotes = 0, parentheses = 0
        for index in text.indices {
            let character = text[index]
            switch character {
            case "«", "“": quotes += 1
            case "»", "”": quotes = max(0, quotes - 1)
            case "(": parentheses += 1
            case ")": parentheses = max(0, parentheses - 1)
            case ".", "?", "!":
                let next = text.index(after: index)
                guard quotes == 0, parentheses == 0, next < text.endIndex, text[next].isWhitespace,
                      let start = text[next...].first(where: { !$0.isWhitespace }), start.isUppercase || start == "«" else { break }
                if character == ".", PauseJoin.closesAbbreviation(String(text[...index])) { break }
                result.append(next)
            default: break
            }
        }
        return result
    }

    private static func sentences(_ text: String) -> [String] {
        var start = text.startIndex
        var result: [String] = []
        for end in sentenceEnds(in: text) + [text.endIndex] {
            let sentence = trimmed(text[start..<end])
            if !sentence.isEmpty { result.append(sentence) }
            start = end
        }
        return result
    }

    /// Ce qui suit reprend peut-être la phrase d'avant : une reprise ouvre sa première phrase, ou la deuxième après une exclamation
    /// brève (« Ah là. Non, mercredi. »).
    private static func repairs(_ next: String) -> Bool {
        let first = sentences(next).prefix(2)
        guard let opening = first.first else { return false }
        return opensWithRepair(opening) || (first.count == 2 && words(opening).count <= 2 && opensWithRepair(first[1]))
    }

    static func opensWithRepair(_ text: String) -> Bool {
        let opening = words(String(text.prefix(80))).map(\.key).drop { interjections.contains($0) }.prefix(4).joined(separator: " ") + " "
        return repairWords.contains { opening.hasPrefix($0 + " ") }
    }

    private static let interjections: Set<String> = [
        "euh", "heu", "ah", "oh", "eh", "bah", "ben", "bon", "et", "mais", "uh", "um", "er", "and", "but",
    ]

    private static let repairWords = [
        "non", "nan", "pas", "pardon", "plutôt", "ou plutôt", "enfin", "attends", "attendez", "oups", "mince", "désolé", "correction",
        "en fait", "finalement", "je veux dire", "je voulais dire", "je corrige", "je rectifie", "je reprends", "au lieu de", "à la place",
        "no", "nope", "not", "wait", "sorry", "actually", "rather", "or rather", "oops", "instead", "i mean", "i meant", "scratch that",
    ]

    /// La personne efface ou recommence ce qu'elle a dit.
    public static func erases(_ text: String) -> Bool { contains(text, erasures) }

    private static let erasures = [
        "oublie tout", "oublie ce que", "efface tout", "efface ça", "efface la", "supprime la dernière", "recommence", "laisse tomber",
        "annule tout", "je me suis trompé", "je me suis trompée", "je me trompe", "scratch all", "forget everything", "forget that",
        "start over", "delete that",
    ]

    /// Liste ou mise en page dictée : un mot l'annonce, ou trois phrases très courtes se suivent (« Des tomates. Du pain. Du lait. »).
    static func structures(_ text: String) -> Bool {
        if text.trimmingCharacters(in: .whitespacesAndNewlines).contains(where: \.isNewline) || contains(text, layouts) { return true }
        var short = 0
        for sentence in sentences(text) {
            short = words(sentence).count <= 5 ? short + 1 : 0
            if short == 3 { return true }
        }
        return false
    }

    private static let layouts = [
        "puce", "tiret", "à la ligne", "nouvelle ligne", "nouveau paragraphe", "premièrement", "deuxièmement", "premier point",
        "deuxième point", "point numéro", "numéro un", "en liste", "une liste", "bullet", "new line", "new paragraph", "firstly",
        "first point", "number one", "voici", "étapes", "here is", "here are", "steps",
    ]

    private static func contains(_ text: String, _ phrases: [String]) -> Bool {
        let all = " " + words(text).map(\.key).joined(separator: " ") + " "
        return phrases.contains { all.contains(" " + $0 + " ") }
    }
}
