import LocalVoice
import SwiftUI
import WispadCore

/// Ce qui transforme la voix en texte, et ce qui le relit.
struct EnginesPane: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        SettingsPage(pane: .engines, subtitle: String(localized: "Ce qui transforme ta voix en texte, et ce qui le relit.")) {
            if !model.relayLines().isEmpty { ServicesOnHold() }
            voice
            ProofreadingGroup()
            KeysGroup()
            SpendingGroup()
        }
        .sheet(item: Binding(get: { model.voiceFitting }, set: { if $0 == nil { model.voiceFitting?.close() } })) { fitting in
            VoiceFittingSheet(fitting: fitting).environment(model)
        }
        .task(id: model.cleanupKeys.keys.sorted()) { await TextModelDirectory.shared.refresh(keys: model.cleanupKeys) }
    }

    private var voice: some View {
        let source = model.chosenVoiceSource
        return SettingGroup(String(localized: "Ta voix")) {
            SettingChoice(String(localized: "Sur ce Mac"),
                          String(localized: "Gratuit et sans connexion. Ta voix ne sort pas d'ici."),
                          isOn: source == .mac) { model.chooseVoiceSource(.mac) }
            if source == .mac {
                LocalVoiceRows().padding(.leading, SettingChoice.indent)
            } else if !model.needsLocalVoice, let kept = model.voice.keptSize {
                SettingLine {
                    HStack {
                        SettingLabel(title: String(localized: "Le modèle est toujours là"), detail: String(localized: "\(kept) sur ton disque."))
                        Spacer()
                        Button("Supprimer") { model.voice.installed.forEach(model.voice.remove) }.buttonStyle(.quiet)
                    }
                }
                .padding(.leading, SettingChoice.indent)
            }
            SettingChoice(String(localized: "En ligne"), String(localized: "Chez xAI ou OpenAI, avec ta clé. Ta voix leur est envoyée."),
                          isOn: source == .online) { model.chooseVoiceSource(.online) }
            if source == .online { OnlineVoiceRows().padding(.leading, SettingChoice.indent) }
        }
    }
}

// MARK: - Sur ce Mac

extension VoiceModel {
    var name: String { self == .fast ? String(localized: "Rapide") : String(localized: "Précis") }

    var size: String { bytes.formatted(.byteCount(style: .file)) }

    /// Mesuré sur 120 enregistrements publics en français (docs/BANC-VOIX.md).
    var promise: String {
        self == .fast ? String(localized: "Se trompe sur 4 mots sur 100. \(size) sur ton disque.")
            : String(localized: "Se trompe sur 3 mots sur 100. \(size) sur ton disque.")
    }
}

extension VoiceEngine {
    /// Place prise par les modèles gardés ; nil sans modèle.
    var keptSize: String? {
        installed.isEmpty ? nil : installed.reduce(0) { $0 + $1.bytes }.formatted(.byteCount(style: .file))
    }
}

private struct LocalVoiceRows: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let chosen = model.chosenVoiceModel
        VStack(spacing: 0) {
            SettingRow(String(localized: "Modèle"),
                       chosen == .recommended() ? String(localized: "\(chosen.promise) Conseillé pour ce Mac.") : chosen.promise) {
                Segments(selection: Binding(get: { chosen }, set: { model.chooseVoiceModel($0) }), options: VoiceModel.all) { $0.name }
            }
            SettingLine { VoiceModelStatus() }
            VoiceFittingRows()
        }
    }
}

/// Où en est le modèle : prêt, en chemin, ou arrêté avec ce qu'il faut faire. `spare` : il ne sert qu'en secours.
struct VoiceModelStatus: View {
    @Environment(AppModel.self) private var model
    var spare = false

    var body: some View {
        let voice = model.voice
        switch voice.activity {
        case .idle:
            Label {
                Text(voice.active == nil ? String(localized: "Le modèle arrive dès que le réseau est là.") : String(localized: "Prêt, même sans connexion."))
            } icon: {
                Image(systemName: voice.active == nil ? "arrow.down.circle" : "checkmark.circle.fill")
                    .foregroundStyle(voice.active == nil ? Palette.caution : Palette.voice)
            }
            .font(.system(size: 12.5))
            .frame(maxWidth: .infinity, alignment: .leading)
        case .downloading(let coming, let received):
            progress(coming, share: Double(received) / Double(coming.bytes),
                     text: String(localized: "\(received.formatted(.byteCount(style: .file))) sur \(coming.size)"))
        case .checking(let coming):
            progress(coming, share: 1, text: String(localized: "Vérification…"))
        case .stopped(let coming, let error):
            HStack(spacing: 12) {
                Image(systemName: error == .metered ? "arrow.down.circle" : "exclamationmark.triangle.fill").foregroundStyle(Palette.caution)
                SettingLabel(title: error == .metered ? String(localized: "Le modèle \(coming.name.lowercased()) attend")
                                 : String(localized: "Le modèle \(coming.name.lowercased()) n'est pas arrivé"),
                             detail: error.explanation)
                Spacer(minLength: 12)
                Button(error == .metered ? String(localized: "Télécharger quand même") : String(localized: "Réessayer")) { voice.retry() }
                    .buttonStyle(.quiet)
            }
        }
    }

    private func progress(_ coming: VoiceModel, share: Double, text: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ProgressThread(share: share)
            HStack {
                Text(waiting)
                Spacer()
                Text(text).monospacedDigit()
            }
            .font(.system(size: 12))
            .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }

    private var waiting: String {
        if model.settings.voiceMovesHere {
            return String(localized: "D'ici là, tes dictées passent encore par \(model.settings.provider.displayName).")
        }
        if let current = model.voice.active { return String(localized: "En attendant, le modèle \(current.name.lowercased()) écrit pour toi.") }
        return spare ? String(localized: "Il prendra la suite dès qu'il est là.") : String(localized: "Tu pourras dicter dès qu'il est là.")
    }
}

extension VoiceModelDownloadError {
    var explanation: String {
        switch self {
        case .notEnoughSpace(let missing):
            return String(localized: "Il manque \(missing.formatted(.byteCount(style: .file))) sur ton disque.")
        case .interrupted: return String(localized: "Connexion coupée. Il reprendra tout seul, là où il en était.")
        case .metered: return String(localized: "Ton réseau limite les données. Il viendra sur une meilleure connexion.")
        case .unavailable: return String(localized: "Le serveur ne répond pas. Nouvel essai dans un moment.")
        case .corrupted: return String(localized: "Le fichier reçu était abîmé. Rien n'a été installé.")
        case .disk: return String(localized: "Wispad n'a pas pu l'écrire sur ton disque.")
        }
    }
}

/// Le trait de la marque, qui avance.
struct ProgressThread: View {
    var share: Double
    var color: Color = Palette.voice
    var track: Color = .primary.opacity(0.12)

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(track)
                Capsule().fill(color).frame(width: max(4, proxy.size.width * min(1, max(0, share))))
            }
        }
        .frame(height: 4)
        .animation(Motion.settle, value: share)
        .accessibilityElement()
        .accessibilityValue(share.formatted(.percent.precision(.fractionLength(0))))
    }
}

// MARK: - En ligne

private struct OnlineVoiceRows: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let provider = model.settings.provider
        let speech = ProviderCatalog.liveModel(id: model.settings.liveModel, provider: provider)
        let relay = model.voiceRelayModel(for: provider).flatMap { model.hasKey($0.provider) || model.chosenVoiceRelay != nil ? $0 : nil }
        let here = model.settings.voiceRelay == AppSettings.voiceRelayMac
        VStack(spacing: 0) {
            SettingRow(String(localized: "Modèle"), String(localized: "\(MoneyFormat.price(speech.streamingUSDPerHour)) par heure de parole.")) {
                Menu(speech.displayName) {
                    ForEach(ProviderID.allCases) { item in
                        Section(model.hasKey(item) ? item.displayName : String(localized: "\(item.displayName), sans clé")) {
                            ForEach(ProviderCatalog.models(for: item)) { other in
                                CheckedItem(title: other.displayName, detail: price(other), isOn: other == speech) {
                                    model.chooseVoice(item, model: other.id)
                                }
                            }
                        }
                        .disabled(!model.hasKey(item))
                    }
                }
            }
            MissingKeyRow(account: provider.rawValue)
            SettingRow(String(localized: "En secours"),
                       here ? String(localized: "Prend la main si \(provider.displayName) ne répond pas, et quand tu n'as pas de connexion.")
                           : String(localized: "Prend la main si \(provider.displayName) ne répond pas.")) {
                Menu(here ? String(localized: "Ce Mac") : relay?.displayName ?? String(localized: "Aucun")) {
                    CheckedItem(title: String(localized: "Ce Mac"), detail: String(localized: "Marche sans connexion"), isOn: here) {
                        model.chooseVoiceRelay(AppSettings.voiceRelayMac)
                    }
                    CheckedItem(title: String(localized: "Aucun"), isOn: relay == nil && !here) { model.chooseVoiceRelay(AppSettings.voiceRelayOff) }
                    Section(model.hasKey(provider.other) ? provider.other.displayName : String(localized: "\(provider.other.displayName), sans clé")) {
                        ForEach(ProviderCatalog.models(for: provider.other)) { other in
                            CheckedItem(title: other.displayName, detail: price(other), isOn: other == relay) { model.chooseVoiceRelay(other.id) }
                        }
                    }
                    .disabled(!model.hasKey(provider.other))
                }
            }
            if here { SettingLine { VoiceModelStatus(spare: true) } }
            if let relay, model.hasKey(provider) { MissingKeyRow(account: relay.provider.rawValue) }
            SettingToggle(String(localized: "Réécouter à la fin"),
                          String(localized: "L'enregistrement complet est transcrit une seconde fois : les derniers mots sont plus sûrs. \(MoneyFormat.price(speech.batchUSDPerHour)) par heure en plus."),
                          isOn: model.setting(\.verifyWithFile))
        }
    }

    private func price(_ speech: SpeechModel) -> String { String(localized: "\(MoneyFormat.price(speech.streamingUSDPerHour)) par heure") }
}

/// Un article de menu avec sa coche et une précision.
struct CheckedItem: View {
    var title: String
    var detail: String?
    var isOn: Bool
    var choose: () -> Void

    var body: some View {
        Toggle(isOn: Binding(get: { isOn }, set: { _ in choose() })) {
            Text(title)
            if let detail { Text(detail) }
        }
    }
}

// MARK: - Services en pause

/// Un service qui ne répond plus est mis de côté : on le dit, avec ce qui prend sa place.
private struct ServicesOnHold: View {
    @Environment(AppModel.self) private var model
    @State private var checking = false

    var body: some View {
        // La mise de côté expire avec le temps.
        TimelineView(.periodic(from: .now, by: 60)) { _ in
            let lines = model.relayLines()
            if !lines.isEmpty {
                NoticeRow(symbol: "arrow.triangle.branch", title: lines[0], message: lines.dropFirst().joined(separator: "\n").nonEmpty,
                          action: checking ? String(localized: "Essai…") : String(localized: "Réessayer")) {
                    guard !checking else { return }
                    checking = true
                    Task {
                        await model.checkDownServices()
                        checking = false
                    }
                }
            }
        }
    }
}

extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}
