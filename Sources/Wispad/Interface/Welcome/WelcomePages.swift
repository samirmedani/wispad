import SwiftUI
import WispadCore

/// Un grand titre qui s'écrit, suivi de son curseur.
private struct WrittenTitle: View {
    var text: LocalizedStringKey

    var body: some View {
        TwoMaterials { inVoice in
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(text).font(.display(78)).tracking(-2).lineLimit(1).minimumScaleFactor(0.6)
                TextCaret(height: 66, color: inVoice ? .white : Palette.voice).alignmentGuide(.firstTextBaseline) { $0[.bottom] - 5 }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

/// Texte courant de l'accueil.
private struct WelcomeText: View {
    var text: LocalizedStringKey
    var width: CGFloat = 560

    init(_ text: LocalizedStringKey, width: CGFloat = 560) {
        self.text = text
        self.width = width
    }

    var body: some View {
        Text(text)
            .font(.system(size: 17))
            .foregroundStyle(.primary.opacity(0.72))
            .lineSpacing(3.5)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: width, alignment: .leading)
    }
}

// MARK: - Bienvenue

struct WelcomePage: View {
    @Environment(AppModel.self) private var model
    var controller: OnboardingController

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            WrittenTitle(text: "C'est écrit.")
            if model.settings.voiceSource == .mac {
                WelcomeText("Dans toutes tes apps. Gratuit, sans compte, et ta voix ne quitte pas ton Mac.")
            } else {
                WelcomeText("Dans toutes tes apps. Gratuit, open source, avec le moteur de ton choix.")
            }
            if let failure = model.mover.failure {
                Text(failure.message).font(.system(size: 13)).foregroundStyle(Palette.caution).fixedSize(horizontal: false, vertical: true)
            } else if model.mover.destination != nil {
                Text("Wispad commence par se ranger dans ton dossier Applications.").font(.system(size: 13)).foregroundStyle(Palette.faint)
            }
            HStack(spacing: 16) {
                VoiceArrival()
                Spacer(minLength: 0)
                Button("J'ai déjà une configuration") { model.chooseConfiguration() }
                    .buttonStyle(TextLinkStyle(color: .secondary))
                    .font(.system(size: 12.5))
            }
        }
    }
}

/// Le moteur de voix finit d'arriver pendant qu'on lit.
private struct VoiceArrival: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        switch model.voiceObstacle {
        case .arriving(let share):
            HStack(spacing: 10) {
                ProgressThread(share: share).frame(width: 120)
                Text("La voix s'installe : \(share.formatted(.percent.precision(.fractionLength(0))))").monospacedDigit()
            }
            .font(.system(size: 12.5))
            .foregroundStyle(.secondary)
        case .stopped(let error):
            HStack(spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Palette.caution)
                Text(error.explanation).fixedSize(horizontal: false, vertical: true)
                Button("Réessayer") { model.voice.retry() }.buttonStyle(TextLinkStyle())
            }
            .font(.system(size: 12.5))
            .foregroundStyle(.secondary)
        case .noKey, nil:
            EmptyView()
        }
    }
}

// MARK: - Micro

struct MicrophonePage: View {
    @Environment(AppModel.self) private var model
    var controller: OnboardingController

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            explanation
            if controller.microphoneAccess == .granted, controller.currentStatus.issue != .noInputDevice {
                HStack(spacing: 10) {
                    Image(systemName: "mic.fill").foregroundStyle(.secondary)
                    Picker("Micro", selection: Binding(get: { controller.effectiveMicrophoneUID ?? "" }, set: { controller.selectMicrophone($0) })) {
                        Text(controller.systemInput.map { "Celui du Mac (\($0.name))" } ?? "Celui du Mac").tag("")
                        ForEach(controller.devices, id: \.uid) { Text($0.name).tag($0.uid) }
                    }
                    .labelsHidden()
                    .fixedSize()
                }
                .font(.system(size: 13))
            }
        }
    }

    @ViewBuilder private var explanation: some View {
        switch controller.currentStatus {
        case .succeeded:
            WelcomeText("C'est tout ce qu'il faut. Le micro s'ouvre quand tu dictes et se ferme juste après.")
        case .failed(.silence):
            WelcomeText("Vérifie que c'est le bon micro, qu'il n'est pas coupé, et que son volume d'entrée n'est pas au minimum dans Réglages Système › Son.")
        case .failed(.microphoneDenied):
            WelcomeText("Dans Réglages Système › Confidentialité et sécurité › Microphone, active **Wispad**. L'accueil reprend tout seul.")
        case .failed(.noInputDevice):
            WelcomeText("Branche un micro ou un casque : il apparaîtra ici.")
        case .failed:
            VStack(alignment: .leading, spacing: 12) {
                WelcomeText("Une autre app l'occupe peut-être. Choisis-en un autre, ou réessaie.")
                Button("Réessayer") { controller.startMicrophoneTest() }.buttonStyle(.quiet)
            }
        case .todo, .inProgress:
            if controller.microphoneAccess == .granted {
                WelcomeText("Quelques mots suffisent. Rien n'est enregistré.")
            } else {
                WelcomeText("macOS va te demander l'accès au micro. Wispad ne l'ouvre que pendant tes dictées.")
            }
        }
    }
}

// MARK: - Clé

struct KeyPage: View {
    @Environment(AppModel.self) private var model
    var controller: OnboardingController

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            WelcomeText("La voix de ce Mac est transcrite en ligne, avec ta propre clé : tu paies le fournisseur à l'usage, jamais Wispad.")
            VStack(alignment: .leading, spacing: 14) {
                Segments(selection: provider, options: ProviderID.allCases) { $0.displayName }
                switch controller.voiceKeyCheck {
                case .valid:
                    Label("Clé vérifiée chez \(model.settings.provider.displayName).", systemImage: "checkmark").font(.system(size: 13, weight: .medium))
                case .verifying:
                    Label("Vérification…", systemImage: "ellipsis").font(.system(size: 13)).foregroundStyle(.secondary)
                case .missing:
                    KeyField(expected: controller.voiceAccount, canCancel: false) {}
                case .rejected, .unverified, .offline, .notSaved:
                    let copy = WelcomeCopy.key(controller.voiceKeyCheck, provider: model.settings.provider)
                    NoticeRow(title: copy.title, message: copy.detail, action: String(localized: "Réessayer")) { controller.retryVoiceKey() }
                    KeyField(expected: controller.voiceAccount, canCancel: false) {}
                }
            }
            .frame(maxWidth: 560, alignment: .leading)
        }
    }

    private var provider: Binding<ProviderID> {
        Binding(get: { model.settings.provider }, set: {
            model.settings.provider = $0
            model.saveSettings()
            controller.checkStoredKeys()
        })
    }
}

// MARK: - Essai

struct TrialPage: View {
    @Environment(AppModel.self) private var model
    var controller: OnboardingController

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            writing
            aside
        }
    }

    /// La page elle-même reçoit le texte ; le curseur le suit, où que la ligne se coupe.
    private var writing: some View {
        CaretBeat(isBlinking: !controller.dictating) { visible in
            Text(line(caret: visible))
        }
        .font(.system(size: 24))
        .lineSpacing(5)
        .lineLimit(4)
        .frame(maxWidth: 660, minHeight: 74, alignment: .topLeading)
        .fixedSize(horizontal: false, vertical: true)
        .animation(Motion.settle, value: controller.trialText)
        .accessibilityElement()
        .accessibilityLabel(controller.trialText.isEmpty ? String(localized: "Le texte de ton essai s'écrira ici.") : controller.trialText)
    }

    private func line(caret visible: Bool) -> AttributedString {
        // Une fine espace le détache du texte sans changer de ligne.
        var caret = AttributedString("|")
        caret.font = .system(size: 26, weight: .light)
        caret.foregroundColor = visible ? Palette.voice : .clear
        if !controller.trialText.isEmpty { return AttributedString(controller.trialText + "\u{202F}") + caret }
        guard !controller.dictating else { return caret }
        var example = AttributedString("\u{202F}" + Self.example)
        example.foregroundColor = Palette.faint.opacity(0.72)
        return caret + example
    }

    private static let example = String(localized: "On se retrouve à dix-neuf heures devant la gare, je prends les billets.")

    @ViewBuilder private var aside: some View {
        if model.isRecordingShortcut {
            HStack(spacing: 14) {
                Text("Tape la touche ou la combinaison de ton choix.").foregroundStyle(.primary)
                Button("Annuler") { model.stopRecordingShortcuts() }.buttonStyle(TextLinkStyle(color: .secondary))
            }
            .font(.system(size: 13))
        } else if let obstacle = model.voiceObstacle {
            if obstacle == .noKey { WelcomeText("Il manque la clé de ton fournisseur : reviens d'une étape.") } else { VoiceArrival() }
        } else if case .failed(let issue) = controller.currentStatus, case .trial(let failure) = issue {
            let copy = WelcomeCopy.trial(failure)
            NoticeRow(title: copy.title, message: copy.detail).frame(maxWidth: 560)
        } else {
            VStack(alignment: .leading, spacing: 10) {
                Text(controller.currentStatus.isSucceeded ? "Recommence autant que tu veux." : "Lis cette phrase, ou dis ce que tu veux. Relâche pour écrire.")
                    .foregroundStyle(.secondary)
                HStack(spacing: 16) {
                    Button("Autre touche…") { model.startRecordingShortcut() }.buttonStyle(TextLinkStyle(color: .secondary))
                    if let problem = model.shortcutProblem { Text(problem).foregroundStyle(Palette.caution) }
                }
                if controller.fnSettingMatters {
                    HStack(spacing: 8) {
                        Text("macOS se sert aussi de la touche 🌐. Règle « Appuyer sur la touche 🌐 pour » sur « Ne rien faire ».").foregroundStyle(.secondary)
                        Button("Ouvrir") { controller.openKeyboardSettings() }.buttonStyle(TextLinkStyle())
                    }
                }
            }
            .font(.system(size: 13))
        }
    }
}

// MARK: - Partout

struct EverywherePage: View {
    @Environment(AppModel.self) private var model
    var controller: OnboardingController
    private let labels = SystemLabels.current

    var body: some View {
        switch controller.reach {
        case .ask, .waiting:
            HStack(alignment: .top, spacing: 36) {
                VStack(alignment: .leading, spacing: 20) {
                    WelcomeText("Pour entendre ta touche et écrire dans tes autres apps, Wispad a besoin d'un accord de macOS.", width: 380)
                    GuideSteps(steps: ControlGuide.current.steps(labels))
                    Text(ControlGuide.current == .overrides
                         ? "macOS t'avertit en rouge, comme pour toute app de ce genre : l'accord est large. Wispad s'en sert seulement pour ta touche et ton texte, et son code est public."
                         : "Wispad s'en sert pour trois choses : ta touche, le champ où tu écris, ton texte. Tes frappes ne sont jamais gardées.")
                        .font(.system(size: 12))
                        .foregroundStyle(Palette.faint)
                        .lineSpacing(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: ControlGuide.current == .overrides ? 380 : 560, alignment: .leading)
                if ControlGuide.current == .overrides {
                    OverrideChoice(labels: labels).padding(.top, 6)
                }
            }
        case .someApps:
            VStack(alignment: .leading, spacing: 20) {
                WelcomeText("Wispad n'a accès qu'aux apps que tu as choisies : il peut y écrire, mais macOS ne lui transmet pas ta touche.")
                GuideSteps(steps: ControlGuide.widening(labels))
            }
        case .pressKey:
            VStack(alignment: .leading, spacing: 18) {
                WelcomeText("L'accord est donné. Un appui pour vérifier que ta touche arrive bien.")
                KeyCaps(keys: model.dictationKeys, size: .large)
            }
        case .deaf:
            VStack(alignment: .leading, spacing: 20) {
                WelcomeText("Une ancienne version de Wispad n'avait pas eu le droit de lire le clavier, et macOS s'en souvient.")
                GuideSteps(steps: ControlGuide.listening(labels))
            }
        case .done:
            VStack(alignment: .leading, spacing: 18) {
                WelcomeText("Dans un mail, un document, un terminal : mets ton curseur où tu veux, et parle.")
                KeyCaps(keys: model.dictationKeys, size: .large, isPressed: true)
            }
        }
    }
}

// MARK: - Fin

struct FinishPage: View {
    @Environment(AppModel.self) private var model
    var controller: OnboardingController

    var body: some View {
        let keys = model.dictationKeys
        VStack(alignment: .leading, spacing: 34) {
            WrittenTitle(text: "À toi.")
            HStack(alignment: .top, spacing: 40) {
                gesture(String(localized: "Maintiens"), String(localized: "Parle, relâche : c'est écrit.")) { KeyCaps(keys: keys, size: .medium) }
                gesture(String(localized: "Deux appuis"), String(localized: "Mains libres. Un appui pour finir.")) {
                    HStack(spacing: 6) {
                        KeyCaps(keys: keys, size: .medium)
                        // Une combinaison ne tient pas deux fois.
                        if keys.count == 1 {
                            KeyCaps(keys: keys, size: .medium)
                        } else {
                            Text(verbatim: "× 2").font(.system(size: 14, weight: .semibold)).foregroundStyle(.secondary)
                        }
                    }
                }
                gesture(String(localized: "Échap"), String(localized: "Tu annules, rien ne s'écrit.")) {
                    KeyCaps(keys: [ShortcutKey(keyCode: HotkeyLogic.escapeKeyCode, name: "esc")], size: .medium)
                }
            }
            VStack(alignment: .leading, spacing: 12) {
                if model.plainShortcut != nil {
                    HStack(spacing: 8) {
                        Text("Sans l'accord de macOS, ton texte est copié : colle-le avec ⌘V.").foregroundStyle(.secondary)
                        Button("Autoriser Wispad partout") { controller.go(to: .everywhere) }.buttonStyle(TextLinkStyle())
                    }
                }
                Toggle("Ouvrir Wispad quand j'ouvre ma session", isOn: Binding(get: { model.settings.launchAtLogin }, set: { model.setLaunchAtLogin($0) }))
                    .toggleStyle(.checkbox)
                HStack(spacing: 8) {
                    WispSymbol().frame(width: 19, height: 15).foregroundStyle(.primary).accessibilityHidden(true)
                    Text("Wispad vit dans la barre des menus.").foregroundStyle(.secondary)
                    if model.canFitVoice {
                        Button("Adapter Wispad à ta voix") {
                            controller.finish(openSettings: .engines)
                            model.fitVoice()
                        }
                        .buttonStyle(TextLinkStyle(color: .secondary))
                    }
                    Button("Ajouter une relecture par IA") { controller.finish(openSettings: .engines) }.buttonStyle(TextLinkStyle(color: .secondary))
                }
            }
            .font(.system(size: 13))
        }
    }

    private func gesture(_ title: String, _ detail: String, @ViewBuilder keys: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            keys().frame(height: 40, alignment: .bottomLeading)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 14, weight: .semibold))
                Text(detail).font(.system(size: 12.5)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .fixedSize(horizontal: true, vertical: false)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Problèmes

/// Ce qui ne va pas, puis quoi faire.
enum WelcomeCopy {
    static func key(_ check: KeyCheck, provider: ProviderID) -> (title: String, detail: String) {
        switch check {
        case .rejected(403):
            return (String(localized: "\(provider.displayName) reconnaît ta clé, mais la refuse"),
                    String(localized: "Crédit épuisé, plafond atteint ou droits manquants : regarde dans ton compte."))
        case .rejected:
            return (String(localized: "\(provider.displayName) ne reconnaît pas cette clé"),
                    String(localized: "Copie-la de nouveau, en entier et sans espace."))
        case .unverified:
            return (String(localized: "\(provider.displayName) n'a pas répondu clairement"), String(localized: "Réessaie dans un instant."))
        case .offline:
            return (String(localized: "Pas de connexion"), String(localized: "Ta clé sera vérifiée dès que le réseau revient."))
        case .notSaved:
            return (String(localized: "Clé valide, mais pas enregistrée"), String(localized: "Le disque a refusé l'écriture. Réessaie."))
        case .missing, .verifying, .valid:
            return ("", "")
        }
    }

    static func trial(_ failure: TrialFailure) -> (title: String, detail: String) {
        switch failure {
        case .microphone:
            return (String(localized: "Le micro ne s'est pas ouvert"), String(localized: "Une autre app l'occupe peut-être. Réessaie, ou reviens choisir un autre micro."))
        case .key:
            return (String(localized: "Ta clé n'est pas utilisable"), String(localized: "Reviens d'une étape pour la vérifier."))
        case .network:
            return (String(localized: "Pas de connexion"), String(localized: "Ta voix n'a pas pu partir chez ton fournisseur. Réessaie quand le réseau revient."))
        case .provider:
            return (String(localized: "Ton fournisseur n'a pas transcrit"), String(localized: "Vérifie ta clé et le crédit de ton compte, puis réessaie."))
        case .voice:
            return (String(localized: "La voix n'a pas pu être écrite"), String(localized: "Réessaie. Si ça recommence, relance Wispad."))
        case .noSpeech:
            return (String(localized: "Rien entendu"), String(localized: "Garde la touche enfoncée pendant toute la phrase, puis relâche."))
        case .paste:
            return (String(localized: "Le texte n'est pas arrivé"), String(localized: "Garde cette fenêtre devant pendant l'essai, puis recommence."))
        case .cancelled:
            return (String(localized: "Dictée annulée"), String(localized: "Échap arrête l'écoute. Recommence quand tu veux."))
        case .storage:
            return (String(localized: "La dictée n'a pas pu être gardée"), String(localized: "Le disque de ce Mac est peut-être plein."))
        case .notStarted:
            return (String(localized: "L'écoute n'a pas commencé"), String(localized: "La touche est bien arrivée. Réessaie dans un instant."))
        case .timeout:
            return (String(localized: "C'est trop long"), String(localized: "La dictée ne s'est pas terminée en 45 secondes. Réessaie."))
        }
    }
}
