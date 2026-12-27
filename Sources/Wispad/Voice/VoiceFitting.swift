import Foundation
import Observation
import WispadCore

/// Adapte Wispad à une voix : la personne lit des phrases connues, ce Mac les transcrit, et un mot raté deux fois de suite
/// devient une correction qu'elle garde ou non. Tout se passe sur ce Mac ; l'enregistrement est effacé dès qu'il est écrit.
@MainActor
@Observable
final class VoiceFitting: Identifiable {
    enum Stage: Equatable {
        case intro
        case reading(Int)
        /// Seconde lecture des phrases où un mot a été raté.
        case again
        case result
    }

    enum Microphone: Equatable { case closed, opening, listening, writing }

    static let limit = Duration.seconds(90)
    static let ownWords = 6
    /// Moins de la moitié du texte retrouvé : la personne a lu autre chose, ou le micro n'a rien pris.
    static let followed = 0.5
    private static let sentencesAgain = 6

    private(set) var stage = Stage.intro
    private(set) var microphone = Microphone.closed
    /// Ce qui n'a pas marché à la dernière lecture.
    private(set) var problem: String?
    private(set) var passages: [VoicePassage] = []
    private(set) var sentencesToRepeat: [String] = []
    /// Corrections trouvées, et celles que la personne garde.
    private(set) var fixes: [VoiceFix] = []
    var kept: Set<VoiceFix> = []
    /// Mots pris pour un autre vrai mot : impossibles à corriger sans relire la phrase.
    private(set) var confusions: [VoiceReading.Miss] = []
    /// Noms et mots de la personne, séparés par des virgules.
    var ownDraft = ""

    @ObservationIgnored private unowned let model: AppModel
    @ObservationIgnored private let language: DictationLanguage
    @ObservationIgnored private var misses: [VoiceReading.Miss] = []
    @ObservationIgnored private var capture: (any AudioRecording)?
    @ObservationIgnored private var session: (any SpeechStreaming)?
    @ObservationIgnored private var folder: URL?
    @ObservationIgnored private var work: Task<Void, Never>?
    @ObservationIgnored private var string = VoiceString()
    @ObservationIgnored private var last: Date?

    init(model: AppModel, language: DictationLanguage) {
        self.model = model
        self.language = language
        let terms = model.dictionary.map(\.term).filter { $0.count >= 3 }
        ownDraft = terms.sorted { model.termScores[$0, default: 0] > model.termScores[$1, default: 0] }.prefix(Self.ownWords).joined(separator: ", ")
    }

    /// Mots écrits par la personne, sans doublon.
    var ownTerms: [String] {
        var seen: Set<String> = []
        return ownDraft.split { ",;\n".contains($0) }.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { $0.count >= 2 && $0.count <= 50 && seen.insert($0.lowercased()).inserted }
    }

    /// Mots qui rejoindront le dictionnaire si la personne garde le résultat.
    var newTerms: [String] {
        let known = Set(model.dictionary.map { $0.term.lowercased() })
        return ownTerms.filter { !known.contains($0.lowercased()) }
    }

    /// Phrases à l'écran.
    var sentences: [String] {
        switch stage {
        case .reading(let index): passages[index].sentences
        case .again: sentencesToRepeat
        case .intro, .result: []
        }
    }

    // MARK: - Étapes

    func begin() {
        passages = VoicePassage.all(in: language, own: Array(ownTerms.prefix(Self.ownWords)))
        misses = []
        stage = .reading(0)
    }

    /// Ce texte ne ressemble pas à ce que la personne dicte.
    func skip() {
        stop()
        advance()
    }

    private func advance() {
        problem = nil
        switch stage {
        case .reading(let index) where index + 1 < passages.count:
            stage = .reading(index + 1)
        case .reading:
            var seen: Set<String> = []
            sentencesToRepeat = Array(misses.filter(\.isFixable).map(\.sentence).filter { seen.insert($0).inserted }.prefix(Self.sentencesAgain))
            stage = sentencesToRepeat.isEmpty ? .result : .again
        case .again: stage = .result
        case .intro, .result: break
        }
        if stage == .result { conclude() }
    }

    private func conclude() {
        var seen: Set<String> = []
        confusions = misses.filter { !$0.isFixable && $0.meant.count >= 4 && seen.insert($0.meant.lowercased()).inserted }
    }

    /// Garde ce qui est coché, et ferme.
    func save() {
        let chosen = fixes.filter(kept.contains)
        model.addTerms(newTerms)
        model.settings.voiceFixes.removeAll { old in chosen.contains { $0.heard == old.heard } }
        model.settings.voiceFixes += chosen
        model.saveSettings()
        close()
    }

    func close() {
        stop()
        model.voiceFitting = nil
    }

    // MARK: - Lecture

    func listen() {
        guard microphone == .closed, !sentences.isEmpty else { return }
        problem = nil
        guard model.coordinator.phase == .idle, let session = model.voice.session(language: language.isoCode, likely: language.isoCode) else {
            problem = String(localized: "Wispad est occupé. Réessaie dans un instant.")
            return
        }
        let capture = model.dependencies.makeReadingCapture()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("wispad-lecture-" + UUID().uuidString)
        capture.inputDeviceUID = model.settings.microphoneUID.isEmpty ? nil : model.settings.microphoneUID
        capture.onPCM = { session.send($0) }
        (self.capture, self.session, self.folder) = (capture, session, folder)
        (string, last) = (VoiceString(), nil)
        microphone = .opening
        work = Task { [weak self] in
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try await session.start()
                _ = try await capture.start(directory: folder)
            } catch {
                guard let self, self.capture === capture else { return }
                self.stop()
                self.problem = String(localized: "Le micro ne s'ouvre pas. Une autre app l'occupe peut-être.")
                return
            }
            // Fermé pendant l'ouverture : le micro se referme aussitôt.
            guard let self, self.capture === capture else {
                _ = capture.stop()
                try? FileManager.default.removeItem(at: folder)
                return
            }
            self.microphone = .listening
            guard (try? await Task.sleep(for: Self.limit)) != nil else { return }
            self.finishReading()
        }
    }

    func finishReading() {
        guard microphone == .listening, let capture, let session else { return }
        let expected = sentences
        work?.cancel()
        microphone = .writing
        work = Task { [weak self] in
            await capture.finishVoiceTail()
            _ = capture.stop()
            let heard = try? await session.finish().text
            guard let self, self.capture === capture, !Task.isCancelled else { return }
            self.release()
            self.read(heard, expected: expected)
        }
    }

    private func read(_ heard: String?, expected: [String]) {
        guard let heard else {
            problem = String(localized: "La lecture n'a pas pu être écrite. Recommence.")
            return
        }
        let dictionary = model.dictionary.map(\.term) + newTerms
        // Le texte tel qu'une vraie dictée l'aurait écrit : ce que Wispad corrige déjà n'est pas à apprendre.
        var request = CorrectionRequest(transcript: heard, dictionary: dictionary, structureDictation: false, language: language)
        (request.dateFormat, request.numberFormat) = (model.settings.dateFormat, model.settings.numberFormat)
        let written = TextCleaner.withoutCorrection(model.asMeant(heard), request: request).text
        let reading = VoiceReading(expected: expected, heard: written, dictionary: dictionary)
        guard reading.coverage >= Self.followed else {
            problem = String(localized: "Je n'ai pas retrouvé ce texte. Relis-le en entier, un peu plus près du micro.")
            return
        }
        if stage == .again {
            fixes = VoiceReading.confirmed(misses, reading.misses)
            kept = Set(fixes)
        } else {
            misses += reading.misses
        }
        advance()
    }

    /// Rend le micro et efface l'enregistrement, où qu'en soit la lecture.
    func stop() {
        guard let capture else { return }
        session?.cancel()
        if microphone == .opening { capture.abandonStart() } else { _ = capture.stop() }
        release()
    }

    private func release() {
        work?.cancel()
        if let folder { try? FileManager.default.removeItem(at: folder) }
        (work, capture, session, folder) = (nil, nil, nil, nil)
        microphone = .closed
    }

    /// L'onde à cet instant.
    func string(at date: Date) -> VoiceString {
        let elapsed = min(0.1, max(0, last.map { date.timeIntervalSince($0) } ?? 0))
        last = date
        string.advance(by: elapsed, bands: capture?.bands ?? [])
        return string
    }
}

extension AppModel {
    /// Un texte entendu, avec les mots de cette voix rétablis : ce que reçoivent la relecture et les finitions.
    func asMeant(_ text: String) -> String {
        VoiceFix.apply(settings.voiceFixes, to: FranglaisNormalizer.normalize(text, language: settings.language))
    }

    /// Proposé quand la voix reste sur ce Mac, dans une langue qui a ses textes : rien ne part en ligne pour ça.
    var canFitVoice: Bool {
        settings.voiceSource == .mac && voice.active != nil && microphoneStatus == .authorized && VoicePassage.language(for: settings.language) != nil
    }

    func fitVoice() {
        guard canFitVoice, voiceFitting == nil, let language = VoicePassage.language(for: settings.language) else { return }
        voice.prepare()
        voiceFitting = VoiceFitting(model: self, language: language)
    }

    func forget(_ fix: VoiceFix) {
        settings.voiceFixes.removeAll { $0 == fix }
        saveSettings()
    }
}
