import SwiftUI
import WispadCore

/// Genre d'un message : son icône. La couleur ne sert qu'à prévenir.
enum MessageKind {
    case success, info, relay, error, update, ready, learning

    var symbol: String {
        switch self {
        case .success: "checkmark"
        case .info: "info.circle"
        case .relay: "arrow.triangle.branch"
        case .error: "exclamationmark.triangle"
        case .update: "arrow.down.circle"
        case .ready: "text.cursor"
        case .learning: "character.book.closed"
        }
    }

    var isWarning: Bool { self == .error || self == .relay }
}

/// Bouton d'un message : un titre, une action ; `prominent` pour celle à ne pas manquer.
struct MessageAction {
    var title: String
    var prominent = false
    var help: String?
    var perform: () -> Void
}

/// Messages de la bulle : une ligne brève, ou une carte pour récupérer un texte.
struct BubbleMessage: View {
    @Environment(AppModel.self) private var model
    var mode: OverlayMode

    var body: some View {
        content
    }

    @ViewBuilder private var content: some View {
        let coordinator = model.coordinator
        switch mode {
        case .failure(let message):
            failure(message).id(message).transition(.opacity)
        case .notice(let message):
            MessageLine(kind: coordinator.noticeIsRelay ? .relay : coordinator.noticeIsInfo ? .info : .success,
                        message: message, countdown: coordinator.noticeTimer.countdown, onDismiss: coordinator.closeMessage)
                .id(message).transition(.opacity)
        case .learning(let message):
            learning(fallback: message).id(message).transition(.opacity)
        case .update(let message):
            MessageLine(kind: .update, message: message, countdown: coordinator.noticeTimer.countdown, onDismiss: coordinator.closeMessage,
                        actions: [MessageAction(title: String(localized: "Voir"), prominent: true) { coordinator.openUpdateOffer() },
                                  MessageAction(title: String(localized: "Plus tard")) { coordinator.declineUpdateOffer() }])
                .id(message).transition(.opacity)
        case .listening, .handsFree, .finishing:
            EmptyView()
        }
    }

    /// Texte à récupérer en carte ; « Copié » après Copier ; erreur sur une ligne, avec ses dictées si elle y est gardée.
    @ViewBuilder private func failure(_ message: String) -> some View {
        let coordinator = model.coordinator
        let countdown = coordinator.failureTimer.countdown
        if coordinator.failureCopied {
            MessageLine(kind: .success, message: message, countdown: countdown, onDismiss: coordinator.closeMessage)
        } else if let text = coordinator.failureText {
            MessageCard(title: String(localized: "Ton texte est prêt"), message: coordinator.failureDetail ?? message, text: text,
                        countdown: countdown, onDismiss: coordinator.closeMessage,
                        actions: [MessageAction(title: String(localized: "Copier")) { coordinator.copyReadyText() },
                                  MessageAction(title: String(localized: "Coller ici"), prominent: true) { coordinator.pasteReadyText() }])
        } else if !coordinator.failureOffersHistory {
            MessageLine(kind: .error, message: message, countdown: countdown, onDismiss: coordinator.closeMessage)
        } else {
            MessageLine(kind: .error, message: message, countdown: countdown, onDismiss: coordinator.closeMessage,
                        actions: [MessageAction(title: String(localized: "Voir")) {
                            coordinator.dismissFailure()
                            model.open(.main(.dictations))
                        }])
        }
    }

    private func learning(fallback: String) -> some View {
        let coordinator = model.coordinator
        let terms = coordinator.learningOfferedTerms
        return MessageLine(
            kind: .learning, message: terms.isEmpty ? fallback : DictationCoordinator.learnedLine(terms),
            countdown: coordinator.noticeTimer.countdown, onDismiss: coordinator.closeMessage, actions: [
                MessageAction(title: String(localized: "Retirer"),
                              help: terms.count > 1 ? String(localized: "Retirer ces ajouts et ne plus les apprendre automatiquement")
                                  : String(localized: "Retirer ce mot et ne plus l'apprendre automatiquement")) {
                    coordinator.declineLearning()
                },
            ]
        )
    }
}

/// Une ligne : icône, texte de 13 points (deux lignes au plus), actions. Sous le pointeur, l'icône devient la croix et le
/// décompte s'arrête ; rien ne bouge.
struct MessageLine: View {
    @Environment(AppModel.self) private var model
    var kind: MessageKind
    var message: String
    var countdown: MessageCountdown?
    var onDismiss: (() -> Void)?
    var actions: [MessageAction] = []

    var body: some View {
        let closable = model.overlay.state.isHovered && onDismiss != nil
        FittedWidth(maxWidth: OverlayLayout.messageMaxWidth) {
            HStack(spacing: 9) {
                MessageBadge(symbol: kind.symbol, warning: kind.isWarning, countdown: countdown, closable: closable, onDismiss: onDismiss)
                Text(OverlayText.display(message))
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.white)
                    .lineLimit(actions.isEmpty ? 2 : 3)
                    .fixedSize(horizontal: false, vertical: true)
                if !actions.isEmpty {
                    HStack(spacing: 6) {
                        ForEach(actions.indices, id: \.self) { MessageButton(action: actions[$0]) }
                    }
                }
            }
            .padding(.leading, 9)
            .padding(.trailing, actions.isEmpty ? 16 : 7)
            .padding(.vertical, 6)
            .frame(minHeight: OverlayLayout.messageHeight)
            .modifier(BubbleSurface(cornerRadius: OverlayLayout.messageHeight / 2))
        }
    }
}

/// Une carte : pourquoi le texte n'est pas dans le champ, le texte lui-même, et de quoi l'y mettre.
struct MessageCard: View {
    @Environment(AppModel.self) private var model
    var title: String
    var message: String
    var text: String
    var countdown: MessageCountdown?
    var onDismiss: () -> Void
    var actions: [MessageAction]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 9) {
                MessageBadge(symbol: MessageKind.ready.symbol, warning: false, countdown: countdown,
                             closable: model.overlay.state.isHovered, onDismiss: onDismiss)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(.white)
                    Text(OverlayText.display(message)).font(.system(size: 12)).foregroundStyle(.white.opacity(0.62))
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Text(text)
                .font(.system(size: 12.5))
                .foregroundStyle(.white.opacity(0.9))
                .lineLimit(2)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(.white.opacity(0.07)))
            HStack(spacing: 6) {
                Spacer(minLength: 0)
                ForEach(actions.indices, id: \.self) { MessageButton(action: actions[$0]) }
            }
        }
        .padding(11)
        .frame(width: OverlayLayout.cardWidth)
        .modifier(BubbleSurface(cornerRadius: 20))
    }
}

/// Icône du message, cerclée d'un fil qui se vide pendant le décompte. Sous le pointeur, elle ferme le message.
private struct MessageBadge: View {
    var symbol: String
    var warning: Bool
    var countdown: MessageCountdown?
    var closable: Bool
    var onDismiss: (() -> Void)?

    var body: some View {
        Button { onDismiss?() } label: {
            ZStack {
                Circle().fill(.white.opacity(closable ? 0.2 : 0.1))
                Image(systemName: closable ? "xmark" : symbol)
                    .font(.system(size: closable ? 9 : 11, weight: .semibold))
                    .foregroundStyle(warning && !closable ? Palette.cautionOnInk : .white)
                if let countdown, !closable {
                    TimelineView(.animation(minimumInterval: 1.0 / 20, paused: countdown.isPaused)) { timeline in
                        Circle().inset(by: 0.5)
                            .trim(from: 0, to: CGFloat(countdown.fraction(at: timeline.date)))
                            .stroke(.white.opacity(0.4), style: StrokeStyle(lineWidth: 1, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                    }
                }
            }
            .frame(width: 22, height: 22)
            .contentShape(Circle().inset(by: -5))
        }
        .buttonStyle(.plain)
        .allowsHitTesting(closable)
        .help(closable ? String(localized: "Fermer le message") : "")
        .accessibilityLabel("Fermer le message")
        // VoiceOver peut fermer le message sans déplacer le pointeur.
        .accessibilityHidden(onDismiss == nil)
        .animation(Motion.fade, value: closable)
    }
}

private struct MessageButton: View {
    @State private var hovered = false
    var action: MessageAction

    var body: some View {
        Button(action: action.perform) {
            Text(action.title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(action.prominent ? Palette.ink : .white)
                .padding(.horizontal, 11)
                .frame(height: 25)
                .background(Capsule().fill(.white.opacity(action.prominent ? (hovered ? 1 : 0.92) : (hovered ? 0.22 : 0.13))))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .fixedSize()
        .onHover { hovered = $0 }
        .animation(Motion.fade, value: hovered)
        .help(action.help ?? action.title)
    }
}

/// Propose au plus `maxWidth` à son contenu et prend sa taille : un message long passe à la ligne, un message court garde
/// sa largeur (la zone cliquable reste celle du message).
private struct FittedWidth: Layout {
    var maxWidth: CGFloat

    private func offer(_ proposal: ProposedViewSize, _ width: CGFloat? = nil) -> ProposedViewSize {
        ProposedViewSize(width: min(width ?? proposal.width ?? maxWidth, maxWidth), height: proposal.height)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        subviews.first?.sizeThatFits(offer(proposal)) ?? .zero
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: CGPoint(x: bounds.midX, y: bounds.midY), anchor: .center, proposal: offer(proposal, bounds.width))
    }
}
