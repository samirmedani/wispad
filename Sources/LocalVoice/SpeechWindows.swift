import Foundation
import WispadCore

/// Découpe une dictée en fenêtres à transcrire pendant que la personne parle, pour qu'il ne reste presque rien à faire
/// quand elle relâche.
///
/// Une fenêtre commence après la dernière phrase figée et grandit. À chaque pause, on la transcrit en entier : le modèle
/// garde le contexte de la phrase en cours. Dès qu'elle contient une phrase finie, suivie d'une autre, la première est
/// figée et la fenêtre repart de la seconde. Une phrase n'est jamais figée sur le seul point que le modèle pose au bout
/// d'un extrait : il en met un même au milieu d'une phrase interrompue.
///
/// Le niveau du son décide quand écouter, jamais ce qui mérite d'être gardé : la fin d'une phrase, dite plus bas, fait
/// toujours partie de la fenêtre.
///
/// Pur : ni horloge, ni son gardé, ni calcul.
public struct SpeechWindows: Equatable, Sendable {
    public struct Limits: Equatable, Sendable {
        /// Silence qui ferme un groupe de mots.
        public var pause = 0.22
        /// Voix nouvelle à partir de laquelle une pause vaut une transcription.
        public var worthListening = 0.3
        /// Son nouveau, même faible, à partir duquel la fin de la dictée peut porter un mot.
        public var shortestWord = 0.06
        /// Silence assez long pour connaître le bruit de la pièce. Plus court, il peut être un dernier mot dit tout bas.
        public var hush = 0.5
        /// Longueur à partir de laquelle une phrase finie est figée. Plus court, le modèle manque de contexte.
        public var freeze = 6.0
        /// Au-delà, on fige au plus grand silence entre deux mots : le modèle coupe lui-même les extraits de plus de 30 s.
        public var longest = 26.0
        /// Mots à entendre après une phrase finie pour la croire finie.
        public var wordsAfter = 3
        /// Gardé avant le premier son et après le dernier.
        public var before = 1.0
        public var after = 0.3

        public init() {}
    }

    public static let sampleRate = 16_000.0

    public let limits: Limits
    /// Premier échantillon de la fenêtre en cours.
    public private(set) var start = 0
    public private(set) var total = 0
    /// Fin du dernier son, et début du premier de la fenêtre.
    public private(set) var lastSound: Int?
    private var firstSound: Int?
    private var lastVoice: Int?
    /// Depuis la dernière transcription demandée : la voix, en échantillons, et le niveau de chaque paquet.
    private var fresh = 0
    private var unheard: [Packet] = []
    /// Niveaux depuis la dernière voix (les derniers, pendant une longue attente), et bruit de la pièce tel que le dernier vrai
    /// silence l'a montré.
    private var hush: [Double] = []
    private var quiet: Double?
    private var ear = Ear()

    private struct Packet: Equatable, Sendable {
        var end: Int
        var count: Int
        var rms: Double
    }

    public init(limits: Limits = Limits()) { self.limits = limits }

    /// Un paquet du micro. Rend la fenêtre à transcrire si une pause vient de se former.
    public mutating func note(count: Int, rms: Double) -> Range<Int>? {
        guard count > 0 else { return nil }
        let before = total
        total += count
        let sound = ear.hear(rms, seconds: seconds(count))
        unheard.append(Packet(end: total, count: count, rms: rms))
        if sound != .silence {
            if firstSound == nil { firstSound = before }
            lastSound = total
        }
        if sound == .voice {
            learnQuiet()
            hush.removeAll(keepingCapacity: true)
            lastVoice = total
            fresh += count
            // Parole sans aucune pause : la fenêtre est écoutée quand même, pour pouvoir être figée à temps.
            guard seconds(total - start) >= limits.longest, seconds(fresh) >= 4 else { return nil }
            return ask()
        }
        guard let lastVoice else { return nil }
        if hush.count >= 500 { hush.removeFirst(100) }
        hush.append(rms)
        guard seconds(total - lastVoice) >= limits.pause, seconds(fresh) >= limits.worthListening else { return nil }
        return ask()
    }

    private mutating func learnQuiet() {
        guard let lastVoice, seconds(total - lastVoice) >= limits.hush, !hush.isEmpty else { return }
        quiet = hush.sorted()[hush.count / 2]
    }

    /// Ce qu'il reste à transcrire à la fin ; nil si la dernière transcription demandée couvre déjà tout ce qui s'entend.
    /// Jugé après coup : le silence qui suit une fin de phrase dite tout bas montre que ce n'était pas le bruit de la pièce.
    public mutating func close() -> Range<Int>? {
        learnQuiet()
        // Le bruit a pu baisser depuis : les creux de la fin le disent.
        let room = unheard.isEmpty ? nil : quiet.map { min($0, unheard.map(\.rms).sorted()[unheard.count / 4]) }
        // Un mot dit aussitôt et relâché aussitôt : la pièce ne s'est pas encore fait entendre.
        let isBrief = seconds(total) < 2 * limits.hush
        let audible = unheard.filter { ear.mayBeSpeech($0.rms, over: isBrief ? 0 : room) }
        guard let last = audible.last, seconds(max(fresh, audible.reduce(0) { $0 + $1.count })) >= limits.shortestWord else { return nil }
        lastSound = max(lastSound ?? 0, last.end)
        firstSound = firstSound ?? max(start, audible[0].end - audible[0].count)
        return ask()
    }

    /// Une phrase de la fenêtre est-elle finie pour de bon ? Rend son texte, celui qui la suit, et l'échantillon entre
    /// les deux.
    public func split(_ heard: Heard, window: Range<Int>) -> (done: String, rest: String, at: Int)? {
        let length = seconds(window.count)
        guard length >= limits.freeze, heard.words.count > limits.wordsAfter else { return nil }
        let words = heard.words
        let candidates = 0..<(words.count - limits.wordsAfter)
        var last = candidates.last { Self.closesSentence(words[$0].text) }
        if last == nil, length >= limits.longest {
            // Une seule phrase interminable : coupe au plus grand silence de sa seconde moitié.
            last = candidates.filter { words[$0].end >= length * 0.4 }
                .max { words[$0 + 1].start - words[$0].end < words[$1 + 1].start - words[$1].end }
        }
        guard let last, let edge = Self.position(after: last, words: words, in: heard.text) else { return nil }
        let at = window.lowerBound + Int((words[last].end + words[last + 1].start) / 2 * Self.sampleRate)
        guard at > start, at < window.upperBound else { return nil }
        return (String(heard.text[..<edge]).trimmingCharacters(in: .whitespacesAndNewlines),
                String(heard.text[edge...]).trimmingCharacters(in: .whitespacesAndNewlines), at)
    }

    /// Silence après chaque phrase de l'extrait, sauf la dernière.
    static func pauses(in heard: Heard) -> [SpokenPauses.Mark] {
        var marks: [SpokenPauses.Mark] = [], cursor = heard.text.startIndex, count = 0
        var previous: Heard.Word?
        for word in heard.words where !word.text.isEmpty {
            guard let found = heard.text.range(of: word.text, range: cursor..<heard.text.endIndex) else { return marks }
            // « 20 %. » : le moteur ne donne pas de place à un signe seul.
            let between = heard.text[cursor..<found.lowerBound]
            count += SpokenPauses.words(in: String(between)).count
            if let previous, closesSentence(previous.text) || between.contains(where: { ".!?…".contains($0) }) {
                marks.append(SpokenPauses.Mark(words: count, seconds: max(0, word.start - previous.end)))
            }
            // Un mot collé au précédent (« peut-être ») n'en fait qu'un.
            if found.lowerBound == heard.text.startIndex || heard.text[heard.text.index(before: found.lowerBound)].isWhitespace { count += SpokenPauses.words(in: word.text).count }
            cursor = found.upperBound
            previous = word
        }
        return marks
    }

    /// Ce qui précède `sample` est définitif : la fenêtre suivante commence là.
    public mutating func freeze(at sample: Int) {
        guard sample > start else { return }
        start = sample
        firstSound = (lastSound ?? 0) > sample ? max(firstSound ?? sample, sample) : nil
    }

    private func seconds(_ samples: Int) -> Double { Double(samples) / Self.sampleRate }

    private mutating func ask() -> Range<Int>? {
        guard let firstSound, let lastSound else { return nil }
        fresh = 0
        unheard.removeAll(keepingCapacity: true)
        let from = max(start, firstSound - Int(limits.before * Self.sampleRate))
        let to = min(total, lastSound + Int(limits.after * Self.sampleRate))
        return from < to ? from..<to : nil
    }

    private static func closesSentence(_ word: String) -> Bool {
        let bare = word.drop { "«\"“(".contains($0) }
        guard let last = bare.last(where: { !$0.isWhitespace && !"»”\")’'".contains($0) }), ".!?…。！？".contains(last) else { return false }
        // « M. », « A. » : une initiale ou une abréviation, pas une fin.
        let letters = bare.filter(\.isLetter)
        return !(last == "." && letters.count <= 2 && letters.first?.isUppercase == true) && !abbreviations.contains(letters.lowercased())
    }

    private static let abbreviations: Set<String> = ["etc", "mme", "mlle", "dr", "pr", "mr", "mrs", "st", "vs", "cf", "env"]

    /// Position, dans le texte, juste après ce mot. nil si le texte et les mots ne se suivent pas : on ne fige rien.
    private static func position(after index: Int, words: [Heard.Word], in text: String) -> String.Index? {
        var cursor = text.startIndex
        for word in words[...index] where !word.text.isEmpty {
            guard let found = text.range(of: word.text, range: cursor..<text.endIndex) else { return nil }
            cursor = found.upperBound
        }
        return cursor
    }
}
