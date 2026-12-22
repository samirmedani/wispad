import SwiftUI
import WispadCore

/// Ce qui sort de ce Mac avec les réglages du moment, et ce que Wispad garde ici.
struct PrivacyPane: View {
    @Environment(AppModel.self) private var model
    @State private var confirmsErasing = false
    @State private var kept: Int?

    var body: some View {
        SettingsPage(pane: .privacy) {
            SettingGroup(String(localized: "Ce qui sort de ce Mac"), note: String(localized: "Avec tes réglages du moment. Wispad n'envoie rien d'autre.")) {
                ForEach(DataTrip.current(model)) { DataTripRow(trip: $0) }
            }
            SettingGroup(String(localized: "À toi de voir")) {
                if model.proofreads {
                    SettingToggle(String(localized: "Lire la conversation autour"),
                                  String(localized: "La relecture voit aussi les derniers messages de la fenêtre où tu écris : les noms et les nombres sont plus justes."),
                                  isOn: model.setting(\.useWindowContext))
                }
                SettingToggle(String(localized: "Compter ce Mac"),
                              String(localized: "yatofix.com, le site de Wispad, reçoit ta version une fois par jour. Il propose aussi les mises à jour quand GitHub ne répond pas."),
                              isOn: model.setting(\.contactsYatofix))
            }
            voice
            SettingGroup {
                SettingRow(String(localized: "Effacer toutes tes dictées"), String(localized: "Les textes et les voix. Ton dictionnaire et tes réglages restent.")) {
                    Button("Effacer…") { confirmsErasing = true }.buttonStyle(.quiet).disabled(model.history.isEmpty)
                }
            }
        }
        .confirmationDialog("Effacer toutes tes dictées ?", isPresented: $confirmsErasing) {
            Button("Effacer", role: .destructive) { model.deleteAllHistory() }
        } message: {
            if let note = model.deletionNote() { Text(note) }
        }
        .task(id: model.history.count) { kept = await model.keptAudioBytes() }
    }

    private var voice: some View {
        SettingGroup(String(localized: "Ta voix, sur ton disque")) {
            SettingRow(String(localized: "Garder les enregistrements"), String(localized: "Pour réécouter une dictée, ou la refaire si elle a mal tourné.")) {
                Segments(selection: retention(\.retention), options: RetentionMode.allCases, title: \.short)
            }
            if model.settings.retention == .temporary {
                SettingRow(String(localized: "Pendant")) {
                    Picker("Pendant", selection: retention(\.temporaryHours)) {
                        ForEach(Self.durations(including: model.settings.temporaryHours), id: \.self) { Text(Self.duration($0)).tag($0) }
                    }
                }
            }
            if model.settings.retention != .deleteOnSuccess {
                SettingRow(String(localized: "Jusqu'à"), kept.map { String(localized: "\($0.formatted(.byteCount(style: .file))) en ce moment. Au-delà, les plus anciens partent d'abord.") }) {
                    Picker("Jusqu'à", selection: retention(\.maxStorageMB)) {
                        ForEach(Self.sizes(including: model.settings.maxStorageMB), id: \.self) { Text(Self.size($0)).tag($0) }
                    }
                }
            }
        }
    }

    private func retention<Value: Equatable>(_ path: WritableKeyPath<AppSettings, Value>) -> Binding<Value> {
        model.setting(path) { model.retentionChanged() }
    }

    /// La valeur en place reste proposée, même réglée ailleurs.
    static func durations(including hours: Int) -> [Int] { Set([1, 6, 24, 72, 168, 336, hours]).sorted() }
    static func sizes(including megabytes: Int) -> [Int] { Set([100, 250, 500, 1_000, 2_000, 5_000, megabytes]).sorted() }

    static func duration(_ hours: Int) -> String {
        let units: Set<Duration.UnitsFormatStyle.Unit> = hours > 24 && hours % 24 == 0 ? [.days] : [.hours]
        return Duration.seconds(hours * 3_600).formatted(.units(allowed: units, width: .wide).locale(appLocale))
    }

    static func size(_ megabytes: Int) -> String { (megabytes * 1_000_000).formatted(.byteCount(style: .file).locale(appLocale)) }
}

extension RetentionMode {
    var short: String {
        switch self {
        case .deleteOnSuccess: return String(localized: "Non")
        case .temporary: return String(localized: "Un moment")
        case .keepWithHistory: return String(localized: "Toujours")
        }
    }
}

extension AppModel {
    /// Place prise par les voix gardées.
    func keptAudioBytes() async -> Int {
        let paths = history.compactMap(\.audioPath)
        return await BlockingQueue.run(label: "wispad.voix-gardees", qos: .utility) {
            paths.reduce(0) { $0 + ((try? FileManager.default.attributesOfItem(atPath: $1)[.size] as? Int) ?? 0) }
        }
    }
}

// MARK: - Trajets

/// Une donnée, et où elle va. `destination` nil : elle reste sur ce Mac.
struct DataTrip: Identifiable, Equatable {
    enum Kind { case voice, text, history, keys, downloads, count }
    var kind: Kind
    var title: String
    var detail: String
    var destination: String?
    var id: Kind { kind }

    @MainActor static func current(_ model: AppModel) -> [DataTrip] {
        [voice(model), text(model), history(model), keys(model), downloads(model), count(model)].compactMap(\.self)
    }

    @MainActor private static func voice(_ model: AppModel) -> DataTrip {
        let title = String(localized: "Ta voix")
        guard model.settings.voiceSource == .online else {
            return DataTrip(kind: .voice, title: title, detail: String(localized: "Elle devient du texte ici, sans connexion."))
        }
        let provider = model.settings.provider
        let relay = model.voiceRelayModel(for: provider)?.provider
        let detail = [String(localized: "Pour la transcrire, avec ta clé."), relay.map { next($0.displayName) }].compactMap(\.self)
        return DataTrip(kind: .voice, title: title, detail: detail.joined(separator: " "), destination: provider.displayName)
    }

    private static func next(_ relay: String) -> String { String(localized: "\(relay) prend la suite en cas de panne.") }

    @MainActor private static func text(_ model: AppModel) -> DataTrip {
        let title = String(localized: "Ton texte")
        let services = model.proofreads ? TextCleaner.services(model.speechRequest(context: nil)) : []
        guard let service = services.first else { return DataTrip(kind: .text, title: title, detail: String(localized: "Mis au propre sur ce Mac.")) }
        guard service.account != CleanupModel.localAccount else {
            return DataTrip(kind: .text, title: title, detail: String(localized: "Relu par le modèle qui tourne sur ce Mac."))
        }
        let around = model.settings.useWindowContext
            ? String(localized: "Pour le relire, avec le nom de l'app, ce qui entoure ton curseur et la conversation visible.")
            : String(localized: "Pour le relire, avec le nom de l'app et ce qui entoure ton curseur.")
        let relay = services.dropFirst().first { $0.provider != service.provider && $0.account != CleanupModel.localAccount }?.provider
        return DataTrip(kind: .text, title: title, detail: [around, relay.map(next)].compactMap(\.self).joined(separator: " "),
                        destination: service.provider)
    }

    @MainActor private static func history(_ model: AppModel) -> DataTrip {
        let title = String(localized: "Tes dictées et ton dictionnaire")
        guard model.sync.config.enabled, model.sync.config.storage.isConfigured else {
            return DataTrip(kind: .history, title: title, detail: String(localized: "Dans un fichier que seul ton compte peut lire."))
        }
        return DataTrip(kind: .history, title: title, detail: String(localized: "Chiffrés ici avant de partir. Ta clé ne quitte pas tes appareils."),
                        destination: model.sync.config.storage.placeName)
    }

    @MainActor private static func keys(_ model: AppModel) -> DataTrip {
        let vault = model.dependencies.keyStore == .vault
        return DataTrip(kind: .keys, title: String(localized: "Tes clés"),
                        detail: vault ? String(localized: "Lues dans ton gestionnaire. Chacune ne sert qu'auprès de son fournisseur.")
                            : String(localized: "Chacune ne sert qu'auprès de son fournisseur."))
    }

    @MainActor private static func downloads(_ model: AppModel) -> DataTrip {
        guard model.needsLocalVoice else {
            return DataTrip(kind: .downloads, title: String(localized: "La recherche de mises à jour"),
                            detail: String(localized: "Quelques fois par jour. Il voit ton adresse IP, rien d'autre."), destination: "GitHub")
        }
        return DataTrip(kind: .downloads, title: String(localized: "Les téléchargements"),
                        detail: String(localized: "Le modèle de voix, une fois, puis les mises à jour. Ils voient ton adresse IP, rien d'autre."),
                        destination: "Hugging Face, GitHub")
    }

    /// Une version compilée soi-même ne se compte pas.
    @MainActor private static func count(_ model: AppModel, kind: BuildKind = BuildStatus.shared.kind) -> DataTrip? {
        guard model.settings.contactsYatofix, kind == .release else { return nil }
        return DataTrip(kind: .count, title: String(localized: "Un signe par jour"),
                        detail: String(localized: "La version de Wispad, pour savoir combien de Mac s'en servent. Rien qui te nomme."), destination: "yatofix.com")
    }
}

private struct DataTripRow: View {
    var trip: DataTrip

    var body: some View {
        SettingLine {
            HStack(spacing: 20) {
                SettingLabel(title: trip.title, detail: trip.detail).frame(maxWidth: .infinity, alignment: .leading)
                HStack(spacing: 6) {
                    Text(trip.destination ?? String(localized: "Reste ici"))
                    Image(systemName: trip.destination == nil ? "lock.fill" : "arrow.up.right").font(.system(size: 10.5, weight: .semibold))
                }
                .font(.system(size: 12.5, weight: trip.destination == nil ? .regular : .semibold))
                .foregroundStyle(trip.destination == nil ? AnyShapeStyle(.secondary) : trip.kind == .voice ? AnyShapeStyle(Palette.voice) : AnyShapeStyle(.primary))
                .lineLimit(1)
                .fixedSize()
            }
            .accessibilityElement(children: .combine)
        }
    }
}
