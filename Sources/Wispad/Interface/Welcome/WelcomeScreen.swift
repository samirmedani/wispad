import SwiftUI
import WispadCore

/// L'accueil. En haut, la voix ; en bas, le papier. D'étape en étape la voix recule et le texte prend la place.
struct WelcomeScreen: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Group {
            if let onboarding = model.onboarding {
                WelcomeStage(controller: onboarding)
            } else {
                Palette.paper
            }
        }
        .ignoresSafeArea()
        .configurationImport()
    }
}

/// Le sondage repart à chaque étape et à chaque réouverture de la fenêtre.
private struct PollKey: Equatable {
    var step: OnboardingStep
    var activation: Int
}

struct WelcomeStage: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Bindable var controller: OnboardingController

    static let gutter: CGFloat = 60

    var body: some View {
        GeometryReader { space in
            TideStage(controller: controller, size: space.size) {
                ZStack(alignment: .topLeading) {
                    Palette.paper
                    VoiceTide()
                    VStack(alignment: .leading, spacing: 0) {
                        heading.frame(height: max(0, space.size.height * controller.tideShare - 24), alignment: .bottomLeading)
                        page
                            .id(controller.step)
                            .padding(.top, controller.step.titleCrossesTheTide ? 26 : 58)
                            .transition(transition)
                        Spacer(minLength: 12)
                        WelcomeFooter(controller: controller)
                    }
                    .padding(.horizontal, Self.gutter)
                    .padding(.bottom, 34)
                }
            }
        }
        .animation(reduceMotion ? Motion.fade : Motion.settle, value: controller.step)
        .animation(Motion.fade, value: controller.heading)
        .onAppear { controller.resume() }
        .onDisappear { controller.suspend() }
        .task(id: PollKey(step: controller.step, activation: controller.activation)) { await controller.poll() }
        .onChange(of: model.coordinator.isListening) { _, listening in
            if listening { controller.dictationStarted() }
        }
        .onChange(of: model.lastCompletion) { controller.noteTrialProgress() }
        .onChange(of: controller.trialText) { controller.noteTrialProgress() }
    }

    private var transition: AnyTransition {
        reduceMotion ? .opacity : .asymmetric(insertion: .opacity.combined(with: .offset(y: 16)), removal: .opacity)
    }

    /// Le titre est du côté de la voix, sauf à la fin.
    @ViewBuilder private var heading: some View {
        if let heading = controller.heading {
            HStack(alignment: .center, spacing: 18) {
                if controller.step == .trial {
                    KeyCaps(keys: model.chosenKeys, size: .medium, isPressed: model.coordinator.isListening, onVoice: true)
                }
                TwoMaterials { _ in
                    Text(heading)
                        .font(.display(controller.step == .welcome ? 78 : 40))
                        .tracking(controller.step == .welcome ? -2 : -0.8)
                        .lineLimit(2)
                        .minimumScaleFactor(0.6)
                }
                .accessibilityAddTraits(.isHeader)
            }
            .id(heading)
            .transition(.opacity)
        }
    }

    @ViewBuilder private var page: some View {
        switch controller.step {
        case .welcome: WelcomePage(controller: controller)
        case .microphone: MicrophonePage(controller: controller)
        case .key: KeyPage(controller: controller)
        case .trial: TrialPage(controller: controller)
        case .everywhere: EverywherePage(controller: controller)
        case .finish: FinishPage(controller: controller)
        }
    }
}

private extension OnboardingStep {
    /// Au début et à la fin, le titre écrit commence dans la voix.
    var titleCrossesTheTide: Bool { self == .welcome || self == .finish }
}

extension OnboardingController {
    /// Part de la voix dans la fenêtre : la plus haute quand on parle au micro, presque rien à la fin.
    var tideShare: CGFloat {
        switch step {
        case .welcome: 0.44
        case .microphone: 0.5
        case .key: 0.36
        case .trial: 0.33
        case .everywhere: 0.27
        case .finish: 0.13
        }
    }

    var tideVoice: TideVoice {
        switch step {
        case .welcome: return .demo
        case .microphone: return .microphone
        case .trial: return .dictation
        case .key, .everywhere, .finish: return .still
        }
    }

    var heading: String? {
        switch step {
        case .welcome:
            return String(localized: "Parle.")
        case .microphone:
            switch currentStatus {
            case .succeeded: return String(localized: "Je t'entends.")
            case .failed(.silence): return String(localized: "Je n'entends rien.")
            case .failed(.microphoneDenied): return String(localized: "Le micro est coupé.")
            case .failed(.noInputDevice): return String(localized: "Il manque un micro.")
            case .failed: return String(localized: "Le micro ne s'ouvre pas.")
            case .todo, .inProgress: return String(localized: "Dis quelque chose.")
            }
        case .key:
            return voiceKeyCheck == .valid ? String(localized: "Ta clé marche.") : String(localized: "Il faut une clé.")
        case .trial:
            if model.coordinator.isListening { return String(localized: "Je t'écoute.") }
            if dictating { return String(localized: "J'écris.") }
            return currentStatus.isSucceeded ? String(localized: "C'est écrit.") : String(localized: "Maintiens, et parle.")
        case .everywhere:
            switch reach {
            case .ask, .waiting: return String(localized: "Et maintenant, partout.")
            case .someApps: return String(localized: "Presque.")
            case .pressKey: return String(localized: "Appuie sur ta touche.")
            case .deaf: return String(localized: "macOS retient ta touche.")
            case .done: return String(localized: "Elle répond partout.")
            }
        case .finish:
            return nil
        }
    }
}

// MARK: - Bas de page

private struct WelcomeFooter: View {
    @Environment(AppModel.self) private var model
    var controller: OnboardingController

    var body: some View {
        HStack(spacing: 18) {
            primary
            if controller.step.allowsLater, !controller.canContinue {
                Button(later) { controller.later() }.buttonStyle(TextLinkStyle(color: .secondary))
            }
            Spacer(minLength: 12)
            if controller.replay {
                Button("Fermer") { model.completeOnboarding() }.buttonStyle(TextLinkStyle(color: .secondary))
            }
            if controller.previousStep != nil {
                Button("Retour") { controller.back() }.buttonStyle(TextLinkStyle(color: .secondary))
            }
        }
        .font(.system(size: 13))
        .frame(height: 38)
    }

    private var later: String {
        controller.step == .everywhere ? String(localized: "Continuer sans") : String(localized: "Plus tard")
    }

    @ViewBuilder private var primary: some View {
        switch controller.step {
        case .welcome:
            Button(model.mover.isMoving ? "Rangement…" : model.mover.failure == nil ? "Commencer" : "Continuer quand même") { controller.begin() }
                .buttonStyle(WelcomeButtonStyle())
                .keyboardShortcut(.defaultAction)
                .disabled(model.mover.isMoving)
        case .microphone where controller.microphoneAccess == .notRequested || controller.microphoneAccess == .waiting:
            Button("Autoriser le micro") { controller.requestMicrophone() }
                .buttonStyle(WelcomeButtonStyle())
                .keyboardShortcut(.defaultAction)
                .disabled(controller.microphoneAccess == .waiting)
        case .microphone where controller.microphoneAccess == .denied:
            Button("Ouvrir Réglages Système") { controller.openSettings(.microphone) }.buttonStyle(WelcomeButtonStyle())
        case .everywhere where controller.reach == .ask || controller.reach == .waiting:
            Button(controller.reach == .ask ? "Autoriser Wispad" : "Rouvrir Réglages Système") { controller.requestControl() }
                .buttonStyle(WelcomeButtonStyle())
        case .everywhere where controller.reach == .someApps:
            Button("Ouvrir Réglages Système") { controller.openSettings(.control) }.buttonStyle(WelcomeButtonStyle())
        case .everywhere where controller.reach == .deaf:
            Button("Ouvrir Réglages Système") { controller.openSettings(.inputMonitoring) }.buttonStyle(WelcomeButtonStyle())
            Button("Relancer Wispad") { controller.relaunch() }.buttonStyle(TextLinkStyle(color: .secondary))
        case .finish:
            Button("C'est parti") { controller.finish() }
                .buttonStyle(WelcomeButtonStyle())
                .keyboardShortcut(.defaultAction)
        default:
            Button("Continuer") { controller.advance() }
                .buttonStyle(WelcomeButtonStyle())
                .keyboardShortcut(.defaultAction)
                .disabled(!controller.canContinue)
        }
    }
}

/// L'action de chaque étape : une capsule d'encre, plus grande que dans les réglages.
struct WelcomeButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { WelcomeButtonBody(configuration: configuration) }

    private struct WelcomeButtonBody: View {
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.colorScheme) private var scheme
        @State private var hovering = false
        var configuration: Configuration

        var body: some View {
            configuration.label
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(scheme == .dark ? Palette.ink : .white)
                .padding(.horizontal, 22)
                .frame(height: 38)
                .background(Capsule().fill((scheme == .dark ? Color.white : Palette.ink).opacity(hovering ? 0.86 : 1)))
                .opacity(isEnabled ? 1 : 0.3)
                .scaleEffect(configuration.isPressed ? 0.97 : 1)
                .animation(Motion.quick, value: configuration.isPressed)
                .animation(Motion.fade, value: isEnabled)
                .onHover { hovering = $0 && isEnabled }
        }
    }
}
