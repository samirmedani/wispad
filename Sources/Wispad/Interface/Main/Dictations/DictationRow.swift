import SwiftUI
import WispadCore

/// Ce qui n'a pas marché pour une dictée, en deux mots. Une dictée collée n'affiche rien : c'est le cas normal.
struct DeliveryNote: Equatable {
    var text: String
    var isProblem: Bool

    init?(_ status: String) {
        // « pasteSent » : graphie des premières versions de Wispad Windows.
        if status == "pasteSent" { return nil }
        switch InsertionStatus(rawValue: status) {
        case .inserted, .pasteSent, nil: return nil
        case .pending: (text, isProblem) = (String(localized: "Pas encore collé"), false)
        case .cancelled: (text, isProblem) = (String(localized: "Annulée"), false)
        case .copied: (text, isProblem) = (String(localized: "Copié"), false)
        case .transcriptionFailed: (text, isProblem) = (String(localized: "À retranscrire"), true)
        case .failed, .noTarget: (text, isProblem) = (String(localized: "Pas collé : aucun champ de texte"), true)
        case .refusedSecure: (text, isProblem) = (String(localized: "Pas collé : champ protégé"), true)
        }
    }
}

/// Une dictée dans le journal : l'heure en marge, le texte, l'app où il est parti. Un clic l'ouvre sur place.
struct DictationRow: View {
    @Environment(AppModel.self) private var model
    @Environment(\.isCompactPage) private var isCompact
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var record: DictationRecord
    var query = ""
    var isOpen = false
    var isSelected = false
    var isBlurred = false
    var toggle: () -> Void = {}
    @State private var hovering = false
    @State private var diff: SaidAndWritten?

    static let gutter: CGFloat = 60

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            if !isCompact {
                Text(time)
                    .font(.system(size: 12))
                    .monospacedDigit()
                    .foregroundStyle(isOpen ? AnyShapeStyle(.primary) : AnyShapeStyle(Palette.faint))
                    .frame(width: Self.gutter, alignment: .leading)
            }
            VStack(alignment: .leading, spacing: 8) {
                words
                footer
                if isOpen {
                    DictationDetail(record: record, diff: diff)
                        .padding(.top, 8)
                        .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: -6)))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 13)
        .background {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(isOpen ? AnyShapeStyle(Palette.sheet) : AnyShapeStyle(.primary.opacity(isSelected ? 0.055 : hovering ? 0.035 : 0)))
                .shadow(color: .black.opacity(isOpen ? 0.07 : 0), radius: 14, y: 4)
        }
        .overlay {
            if isOpen { RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Palette.hairline, lineWidth: 1) }
        }
        .overlay(alignment: .topTrailing) {
            if hovering, !isOpen { quickActions.padding(.trailing, 10).padding(.top, 8).transition(.opacity) }
        }
        .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .onTapGesture { toggle() }
        .onHover { hovering = $0 }
        .animation(Motion.fade, value: hovering)
        .contextMenu { DictationMenu(record: record) }
        .task(id: isOpen ? record : nil) {
            guard isOpen, record.rawText != record.finalText else {
                diff = nil
                return
            }
            let (said, written) = (record.rawText, record.finalText)
            let compared = await Task.detached(priority: .userInitiated) { SaidAndWritten(said: said, written: written) }.value
            guard !Task.isCancelled else { return }
            withAnimation(Motion.fade) { diff = compared }
        }
        .accessibilityElement(children: isOpen ? .contain : .combine)
        .accessibilityAction { toggle() }
        .accessibilityHint(isOpen ? Text("Referme la dictée") : Text("Ouvre la dictée"))
    }

    @ViewBuilder private var words: some View {
        if record.finalText.isEmpty {
            Text(record.rawText.isEmpty ? String(localized: "La voix est gardée, pas encore son texte.") : record.rawText)
                .font(Font.reading)
                .italic(record.rawText.isEmpty)
                .foregroundStyle(.secondary)
                .lineLimit(isOpen ? nil : 3)
        } else if isOpen {
            Text(diff.map { DictationExcerpt.written($0.written) } ?? AttributedString(record.finalText))
                .font(Font.reading)
                .lineSpacing(3.5)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        } else {
            Text(DictationExcerpt.text(record.finalText, query: query))
                .font(Font.reading)
                .lineSpacing(3.5)
                .lineLimit(4)
                .blur(radius: isBlurred ? 5 : 0)
                .accessibilityHidden(isBlurred)
        }
    }

    private var footer: some View {
        HStack(spacing: 6) {
            if isCompact {
                Text(time).monospacedDigit()
                Text("·")
            }
            if let app = record.targetApp {
                if let icon = AppIcons.icon(bundleID: record.targetBundle, size: 14, dark: scheme == .dark) {
                    Image(nsImage: icon).resizable().frame(width: 14, height: 14)
                }
                Text(app).lineLimit(1)
            } else if record.isFromRemoteDevice(localDeviceID: model.sync.config.deviceId) {
                Image(systemName: DeviceSymbol.name(record.sourceDevicePlatform)).font(.system(size: 11))
                Text(record.sourceDeviceName ?? String(localized: "Autre appareil"))
            }
            if let note = DeliveryNote(record.insertionStatus) {
                if record.targetApp != nil { Text("·") }
                Text(note.text)
                    .foregroundStyle(note.isProblem ? AnyShapeStyle(Palette.caution) : AnyShapeStyle(.secondary))
                    .fontWeight(note.isProblem ? .medium : .regular)
            }
        }
        .font(.system(size: 12))
        .foregroundStyle(Palette.faint)
    }

    private var quickActions: some View {
        HStack(spacing: 1) {
            if !record.finalText.isEmpty {
                IconButton("doc.on.doc", String(localized: "Copier le texte")) { model.copy(record.finalText) }
            }
            if record.audioPath != nil {
                let playing = model.historyPlayer.recordID == record.id && model.historyPlayer.isPlaying
                IconButton(playing ? "pause.fill" : "play.fill", playing ? String(localized: "Mettre en pause") : String(localized: "Écouter ma voix"),
                           tint: playing ? Palette.voice : nil) { model.play(record) }
            }
            if record.finalText.isEmpty, record.audioPath != nil {
                IconButton("arrow.clockwise", String(localized: "Retranscrire")) { Task { await model.coordinator.retranscribe(record) } }
            }
            IconButton("trash", String(localized: "Supprimer")) { withAnimation(Motion.settle) { model.requestDeletion(of: record) } }
        }
        .padding(3)
        .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(Palette.sheet))
        .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(Palette.hairline, lineWidth: 1))
        .shadow(color: .black.opacity(0.1), radius: 8, y: 3)
    }

    private var time: String { DictationClock.time(record.createdAt) }
}

/// Clic droit sur une dictée : les mêmes actions qu'une fois ouverte.
struct DictationMenu: View {
    @Environment(AppModel.self) private var model
    var record: DictationRecord

    var body: some View {
        if !record.finalText.isEmpty {
            Button("Copier le texte") { model.copy(record.finalText) }
        }
        if !record.rawText.isEmpty, record.rawText != record.finalText {
            Button("Copier les mots dits") { model.copy(record.rawText) }
        }
        if record.audioPath != nil {
            Divider()
            Button("Écouter ma voix") { model.play(record) }
            Button("Retranscrire") { Task { await model.coordinator.retranscribe(record) } }
        }
        Divider()
        Button("Supprimer", role: .destructive) { withAnimation(Motion.settle) { model.requestDeletion(of: record) } }
    }
}

enum DeviceSymbol {
    static func name(_ platform: String?) -> String {
        switch platform {
        case DevicePlatform.ios.rawValue: return "iphone"
        case DevicePlatform.windows.rawValue: return "desktopcomputer"
        default: return "laptopcomputer"
        }
    }
}

/// Heures du journal. Formater une date coûte cher pendant un défilement : une par minute de la journée, gardée.
@MainActor
enum DictationClock {
    private static var cache: [Int: String] = [:]
    private static var key = ""

    static func time(_ date: Date, calendar: Calendar = .current, locale: Locale = appLocale) -> String {
        let current = "\(locale.identifier)|\(calendar.identifier)|\(calendar.timeZone.identifier)"
        if key != current {
            key = current
            cache.removeAll()
        }
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        let minute = (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
        if let known = cache[minute] { return known }
        var style = Date.FormatStyle.dateTime.hour().minute().locale(locale)
        style.timeZone = calendar.timeZone
        let text = date.formatted(style)
        cache[minute] = text
        return text
    }
}
