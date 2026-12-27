import SwiftUI
import WispadCore

/// Dans Moteurs, sous le modèle : lancer la lecture, et revoir ce qu'elle a appris.
struct VoiceFittingRows: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let fixes = model.settings.voiceFixes
        SettingRow(String(localized: "Adapter Wispad à ta voix"),
                   String(localized: "Tu lis quelques phrases, et Wispad retient les mots qu'il entend mal. Deux minutes, tout reste sur ce Mac.")) {
            Button(fixes.isEmpty ? String(localized: "Commencer") : String(localized: "Refaire")) { model.fitVoice() }
                .buttonStyle(.quiet)
                .disabled(!model.canFitVoice)
        }
        if !fixes.isEmpty {
            SettingLine {
                FlowLayout(spacing: 8) {
                    ForEach(fixes, id: \.self) { fix in
                        HStack(spacing: 6) {
                            FixText(fix: fix, size: 12.5)
                            IconButton("xmark", String(localized: "Oublier cette correction"), size: 18) { model.forget(fix) }
                        }
                        .padding(.leading, 11)
                        .padding(.trailing, 5)
                        .padding(.vertical, 4)
                        .background(Capsule().fill(.primary.opacity(0.05)))
                    }
                }
            }
        }
    }
}

/// « versel → Vercel »
private struct FixText: View {
    var fix: VoiceFix
    var size: CGFloat = 14

    var body: some View {
        HStack(spacing: 6) {
            Text(verbatim: fix.heard).foregroundStyle(.secondary).strikethrough(color: .secondary.opacity(0.6))
            Image(systemName: "arrow.right").font(.system(size: size * 0.7, weight: .semibold)).foregroundStyle(Palette.voice)
            Text(verbatim: fix.meant).fontWeight(.semibold)
        }
        .font(.system(size: size))
        .accessibilityElement()
        .accessibilityLabel(String(localized: "« \(fix.heard) » devient « \(fix.meant) »"))
    }
}

/// La lecture, étape par étape : un texte à la fois, lu à voix haute.
struct VoiceFittingSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Bindable var fitting: VoiceFitting

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            switch fitting.stage {
            case .intro: intro
            case .reading(let index):
                reading(title: fitting.passages[index].title, step: String(localized: "Texte \(index + 1) sur \(fitting.passages.count)"))
            case .again:
                reading(title: String(localized: "Encore une fois"), step: String(localized: "Un mot raté deux fois est un vrai défaut, pas un hasard."))
            case .result: result
            }
        }
        .padding(28)
        .frame(width: 560)
        .background(Palette.paper)
        .animation(reduceMotion ? Motion.fade : Motion.settle, value: fitting.stage)
        .onChange(of: model.coordinator.phase) { _, phase in if phase != .idle { fitting.stop() } }
        .onDisappear { fitting.stop() }
    }

    // MARK: Accueil

    @ViewBuilder private var intro: some View {
        heading(String(localized: "Adapter Wispad à ta voix"),
                String(localized: "Lis quelques phrases à voix haute, comme tu parles d'habitude. Wispad compare avec le texte et te montre les mots qu'il entend mal. Rien ne change sans ton accord."))
        VStack(alignment: .leading, spacing: 8) {
            Text("Des noms ou des mots que tu dis souvent ?").font(.system(size: 13.5, weight: .semibold))
            TextField("Un prénom, un outil, une marque", text: $fitting.ownDraft, axis: .vertical)
                .textFieldStyle(.roundedBorder)
                .lineLimit(1...3)
            Text("Facultatif, séparés par des virgules. Les \(VoiceFitting.ownWords) premiers seront dans le texte à lire.")
                .font(.system(size: 12)).foregroundStyle(.secondary)
        }
        footer {
            Button("Annuler") { fitting.close() }.buttonStyle(InkButtonStyle(tone: .quiet)).keyboardShortcut(.cancelAction)
            Button("Commencer") { fitting.begin() }.buttonStyle(.ink).keyboardShortcut(.defaultAction)
        }
    }

    // MARK: Lecture

    @ViewBuilder private func reading(title: String, step: String) -> some View {
        heading(title, step)
        Text(verbatim: fitting.sentences.joined(separator: " "))
            .font(.system(size: 21))
            .lineSpacing(8)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, minHeight: 170, alignment: .topLeading)
        Group {
            if fitting.microphone == .opening || fitting.microphone == .listening {
                InkThread(isOpen: fitting.microphone == .listening, string: fitting.string)
            } else if fitting.microphone == .writing {
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text("Wispad compare…").foregroundStyle(.secondary)
                }
            } else if let problem = fitting.problem {
                Label(problem, systemImage: "exclamationmark.circle").foregroundStyle(Palette.caution).fixedSize(horizontal: false, vertical: true)
            } else {
                Text("Clique sur Lire, puis parle.").foregroundStyle(.secondary)
            }
        }
        .font(.system(size: 13))
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        footer {
            Button("Annuler") { fitting.close() }.buttonStyle(InkButtonStyle(tone: .quiet)).keyboardShortcut(.cancelAction)
            Button("Passer") { fitting.skip() }.buttonStyle(InkButtonStyle(tone: .quiet)).disabled(fitting.microphone == .writing)
            switch fitting.microphone {
            case .closed: Button("Lire") { fitting.listen() }.buttonStyle(.voice).keyboardShortcut(.defaultAction)
            case .opening, .listening, .writing:
                Button("J'ai fini") { fitting.finishReading() }.buttonStyle(.ink).keyboardShortcut(.defaultAction).disabled(fitting.microphone != .listening)
            }
        }
    }

    // MARK: Résultat

    @ViewBuilder private var result: some View {
        let fixes = fitting.fixes, terms = fitting.newTerms
        heading(fixes.isEmpty ? String(localized: "Wispad t'entend bien") : String(localized: "Voilà ce que Wispad a appris"),
                fixes.isEmpty ? String(localized: "Aucun mot raté deux fois : il n'y a rien à corriger.")
                    : String(localized: "Ces mots seront rétablis dans tes prochaines dictées. Décoche ce que tu ne veux pas."))
        if !fixes.isEmpty {
            VStack(spacing: 0) {
                ForEach(fixes, id: \.self) { fix in
                    SettingLine {
                        Toggle(isOn: Binding(get: { fitting.kept.contains(fix) }, set: { isOn in
                            if isOn { fitting.kept.insert(fix) } else { fitting.kept.remove(fix) }
                        })) {
                            FixText(fix: fix).frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .toggleStyle(.switch)
                        .controlSize(.small)
                    }
                }
                Hairline()
            }
        }
        VStack(alignment: .leading, spacing: 8) {
            if !terms.isEmpty {
                Text("Ajoutés à ton dictionnaire : \(terms.joined(separator: ", ")).")
            }
            if !fitting.confusions.isEmpty {
                let list = fitting.confusions.prefix(4).map { String(localized: "« \($0.meant) » écrit « \($0.heard) »") }.joined(separator: ", ")
                Text("Wispad a aussi confondu de vrais mots : \(list). Il n'y touche pas, car il les changerait partout. La relecture, elle, regarde la phrase.")
            }
        }
        .font(.system(size: 12.5))
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
        footer {
            if fixes.isEmpty, terms.isEmpty {
                Button("Terminer") { fitting.close() }.buttonStyle(.ink).keyboardShortcut(.defaultAction)
            } else {
                Button("Ne rien garder") { fitting.close() }.buttonStyle(InkButtonStyle(tone: .quiet)).keyboardShortcut(.cancelAction)
                Button("Garder") { fitting.save() }.buttonStyle(.ink).keyboardShortcut(.defaultAction)
            }
        }
    }

    // MARK: Communs

    private func heading(_ title: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.display(20)).foregroundStyle(Palette.title).accessibilityAddTraits(.isHeader)
            Text(detail).font(.system(size: 13)).foregroundStyle(.secondary).lineSpacing(2).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func footer(@ViewBuilder _ buttons: () -> some View) -> some View {
        HStack(spacing: 8) {
            Spacer()
            buttons()
        }
    }
}
