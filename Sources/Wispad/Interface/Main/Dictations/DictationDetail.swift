import SwiftUI
import WispadCore

/// Une dictée ouverte dans le journal : la voix à réécouter, ce qui a été dit face à ce qui a été écrit, et de quoi
/// reprendre le texte.
struct DictationDetail: View {
    @Environment(AppModel.self) private var model
    var record: DictationRecord
    var diff: SaidAndWritten?
    @State private var correcting: String?
    @State private var facts: [String] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            if record.audioPath != nil {
                VoicePlayback(record: record)
            }
            if let diff, !diff.isSame {
                said(diff)
            }
            if let draft = correcting {
                CorrectionEditor(text: Binding(get: { draft }, set: { correcting = $0 })) {
                    withAnimation(Motion.settle) { correcting = nil }
                } save: {
                    if model.correct(record, to: draft) { withAnimation(Motion.settle) { correcting = nil } }
                }
            } else {
                actions
            }
            if !facts.isEmpty {
                Text(facts.joined(separator: "  ·  "))
                    .font(.system(size: 11.5))
                    .monospacedDigit()
                    .foregroundStyle(Palette.faint)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .task(id: FactsKey(record: record, revision: model.traceRevision)) {
            let traces = (try? await DictationTraces.load(in: model.store, dictationID: record.id)) ?? []
            guard !Task.isCancelled else { return }
            facts = DictationFacts.lines(record, trace: traces.first { $0.origin != .retry } ?? traces.first)
        }
    }

    private struct FactsKey: Equatable {
        var record: DictationRecord
        var revision: Int
    }

    private func said(_ diff: SaidAndWritten) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text("Mot pour mot")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(Palette.voice)
                Spacer()
                IconButton("doc.on.doc", String(localized: "Copier les mots dits"), size: 22) { model.copy(record.rawText) }
            }
            Text(DictationExcerpt.said(diff.said))
                .font(.system(size: 13.5))
                .lineSpacing(3)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.leading, 14)
        .overlay(alignment: .leading) { Capsule().fill(Palette.voice).frame(width: 2.5) }
    }

    private var actions: some View {
        HStack(spacing: 8) {
            if !record.finalText.isEmpty {
                Button("Copier", systemImage: "doc.on.doc") { model.copy(record.finalText) }
                Button("Corriger", systemImage: "pencil") { withAnimation(Motion.settle) { correcting = record.finalText } }
                    .help("Corriger ce texte : Wispad retient les noms et les mots que tu remplaces")
            }
            if record.audioPath != nil {
                Button("Retranscrire", systemImage: "arrow.clockwise") { Task { await model.coordinator.retranscribe(record) } }
                    .disabled(model.coordinator.phase != .idle)
            }
            Spacer(minLength: 4)
            IconButton("trash", String(localized: "Supprimer cette dictée")) { withAnimation(Motion.settle) { model.requestDeletion(of: record) } }
        }
        .buttonStyle(.quiet)
    }
}

/// Lecture de la voix d'une dictée.
private struct VoicePlayback: View {
    @Environment(AppModel.self) private var model
    var record: DictationRecord
    @State private var envelope = AudioEnvelope.quiet

    private var player: HistoryAudioPlayer { model.historyPlayer }
    private var isCurrent: Bool { player.recordID == record.id }

    var body: some View {
        let playing = isCurrent && player.isPlaying
        let duration = isCurrent && player.duration > 0 ? player.duration : record.durationSeconds
        let position = isCurrent ? player.position : 0
        HStack(spacing: 14) {
            Button { model.play(record) } label: {
                Image(systemName: playing ? "pause.fill" : "play.fill")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(.white)
                    .contentTransition(.symbolEffect(.replace.downUp))
                    .offset(x: playing ? 0 : 1)
                    .frame(width: 34, height: 34)
                    .background(Circle().fill(Palette.voiceField))
            }
            .buttonStyle(.plain)
            .help(playing ? String(localized: "Mettre en pause") : String(localized: "Écouter ma voix"))
            .accessibilityLabel(playing ? String(localized: "Mettre en pause") : String(localized: "Écouter ma voix"))
            AudioThread(envelope: envelope, played: duration > 0 ? position / duration : 0, duration: duration) { time in
                if !isCurrent { model.play(record) }
                player.seek(to: time)
            } onDrag: { dragging in
                if dragging { player.beginSeeking() } else { player.endSeeking() }
            }
            .frame(height: 38)
            Text(position > 0 ? "\(ClockText.short(position)) / \(ClockText.short(duration))" : ClockText.short(duration))
                .font(.system(size: 11.5))
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .fixedSize()
        }
        .task(id: record.audioPath) {
            guard let path = record.audioPath, let loaded = await AudioEnvelope.load(URL(fileURLWithPath: path)) else { return }
            withAnimation(Motion.settle) { envelope = loaded }
        }
    }
}

/// Le texte, à reprendre à la main. Les mots remplacés servent de leçon au dictionnaire.
private struct CorrectionEditor: View {
    @Binding var text: String
    var cancel: () -> Void
    var save: () -> Void
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            TextEditor(text: $text)
                .font(Font.reading)
                .lineSpacing(3)
                .scrollContentBackground(.hidden)
                .focused($focused)
                .padding(.horizontal, 7)
                .padding(.vertical, 9)
                .frame(minHeight: 76, maxHeight: 220)
                .fixedSize(horizontal: false, vertical: true)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(.primary.opacity(0.045)))
                .accessibilityLabel("Texte à corriger")
            HStack(spacing: 8) {
                Text("Wispad retient les noms et les mots que tu remplaces.")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 8)
                Button("Annuler", action: cancel).buttonStyle(.quiet).keyboardShortcut(.cancelAction)
                Button("Enregistrer", action: save)
                    .buttonStyle(InkButtonStyle(tone: .ink, compact: true))
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .onAppear { focused = true }
    }
}

/// Mesures d'une dictée, lues dans la base hors du fil principal : elle peut attendre qu'un autre programme la rende.
enum DictationTraces {
    static let reads = BlockingQueue(label: "wispad.historique")

    static func load(in store: HistoryStore, dictationID: String) async throws -> [DictationTrace] {
        try await reads.run { try store.traces(dictationID: dictationID) }
    }
}

/// La ligne discrète sous une dictée ouverte : durée, attente, qui a transcrit et relu.
enum DictationFacts {
    static func lines(_ record: DictationRecord, trace: DictationTrace?) -> [String] {
        var lines: [String] = []
        let seconds = record.durationSeconds.formatted(.number.precision(.fractionLength(record.durationSeconds < 10 ? 1 : 0)).locale(appLocale))
        lines.append(record.wordCount == 1 ? String(localized: "1 mot en \(seconds) s") : String(localized: "\(record.wordCount) mots en \(seconds) s"))
        if let wait = trace?.timings.pasteSentAfterReleaseMs ?? trace?.timings.afterReleaseMs, wait > 0, trace?.origin != .retry {
            let text = (Double(wait) / 1_000).formatted(.number.precision(.fractionLength(1)).locale(appLocale))
            lines.append(String(localized: "écrit en \(text) s"))
        }
        lines.append(engine(record, trace: trace))
        return lines
    }

    private static func engine(_ record: DictationRecord, trace: DictationTrace?) -> String {
        let voice = ProviderID(rawValue: record.provider).flatMap { ProviderCatalog.model(id: record.model, provider: $0)?.displayName } ?? record.providerLabel
        guard let proof = trace?.calls.last(where: { $0.succeeded && $0.api.isCorrection }) else { return voice }
        return String(localized: "\(voice), relu par \(proof.api.provider)")
    }
}
