import SwiftUI
import WispadCore

/// Canevas fixe du panneau ; la bulle y naît, change de forme et disparaît sans que la fenêtre bouge.
struct OverlayBar: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion

    var body: some View {
        let state = model.overlay.state
        let reduceMotion = systemReduceMotion || state.forcesReduceMotion
        ZStack(alignment: .bottom) {
            Color.clear
            if state.presented {
                BubbleContent(mode: state.mode)
                    .background {
                        GeometryReader { proxy in
                            Color.clear.preference(key: BubbleFrameKey.self, value: proxy.frame(in: .named(OverlayLayout.space)))
                        }
                    }
                    .transition(reduceMotion ? .opacity : .bubbleBirth)
            }
        }
        // Au niveau du canevas : la place de la bulle s'anime avec sa largeur, elle reste centrée.
        .animation(reduceMotion ? Motion.fade : BubbleMotion.morph, value: state.mode)
        .padding(.bottom, OverlayLayout.bottomMargin)
        .frame(width: OverlayLayout.panelSize.width, height: OverlayLayout.panelSize.height)
        .coordinateSpace(.named(OverlayLayout.space))
        .onPreferenceChange(BubbleFrameKey.self) { frame in
            state.pillFrame = frame
        }
        .environment(\.bubbleReduceMotion, reduceMotion)
    }
}

private struct BubbleFrameKey: PreferenceKey {
    static let defaultValue = CGRect.zero
    static func reduce(value: inout CGRect, nextValue: () -> CGRect) {
        let next = nextValue()
        if !next.isEmpty { value = next }
    }
}

/// Dictée ou message, sur la même laque.
struct BubbleContent: View {
    var mode: OverlayMode

    var body: some View {
        ZStack {
            if mode.isMessage {
                BubbleMessage(mode: mode).transition(Self.swap)
            } else {
                DictationBubble(mode: mode).transition(Self.swap)
            }
        }
    }

    private static var swap: AnyTransition { .opacity.combined(with: .scale(scale: 0.96, anchor: .bottom)) }
}

/// Bulle de dictée : le trait seul tant que la touche est tenue ; en mains libres, Annuler, le temps et Terminer.
struct DictationBubble: View {
    @Environment(AppModel.self) private var model
    var mode: OverlayMode

    var body: some View {
        let metrics = BubbleMetrics(size: model.settings.bubbleSize)
        let handsFree = mode == .handsFree
        let coordinator = model.coordinator
        HStack(spacing: 0) {
            if handsFree {
                BubbleControl(symbol: "xmark", help: String(localized: "Annuler (Échap)"), metrics: metrics) { coordinator.cancel() }
                    .padding(.leading, metrics.controlInset)
                    .transition(.opacity.combined(with: .offset(x: 14)))
            }
            BubbleLine(mode: mode, metrics: metrics)
            if handsFree {
                BubbleClock(since: model.overlay.state.listeningSince, metrics: metrics)
                BubbleControl(symbol: "checkmark", help: String(localized: "Terminer et écrire"), prominent: true, metrics: metrics) {
                    model.hotkeys?.sessionEnded()
                    let send = NSEvent.modifierFlags.contains(.shift)
                    coordinator.enqueue { coordinator.endCapture(sendAfterPaste: send) }
                }
                .padding(.trailing, metrics.controlInset)
                .transition(.opacity.combined(with: .offset(x: -14)))
            }
        }
        .frame(width: handsFree ? metrics.handsFreeWidth : metrics.width, height: metrics.height)
        .modifier(BubbleSurface(cornerRadius: metrics.height / 2))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(mode == .finishing ? Text("Wispad écrit") : Text("Wispad écoute"))
    }
}

/// Le trait et son état : écoute, micro coupé, texte en cours.
private struct BubbleLine: View {
    @Environment(AppModel.self) private var model
    @Environment(\.bubbleReduceMotion) private var reduceMotion
    @State private var finishedAt = Date()
    var mode: OverlayMode
    var metrics: BubbleMetrics

    var body: some View {
        let coordinator = model.coordinator
        Group {
            if mode == .finishing {
                TimelineView(.animation(minimumInterval: 1.0 / 60)) { timeline in
                    let elapsed = max(0, timeline.date.timeIntervalSince(finishedAt))
                    VoiceThread(string: coordinator.voiceMeter.string, tone: coordinator.relay == nil ? .voice : .caution,
                                written: BubbleProgress.written(after: elapsed), liveliness: exp(-elapsed / 0.09), reduceMotion: reduceMotion)
                }
            } else if coordinator.microphoneMuted {
                HStack(spacing: 6 * metrics.scale) {
                    Image(systemName: "mic.slash.fill").font(.system(size: 11 * metrics.scale, weight: .semibold))
                    Text("Micro coupé").font(.system(size: 12 * metrics.scale, weight: .semibold)).lineLimit(1).fixedSize()
                    Spacer(minLength: 0)
                }
                .foregroundStyle(Palette.cautionOnInk)
                .padding(.leading, 14 * metrics.scale)
                .transition(.opacity)
            } else {
                LiveThread(tone: !coordinator.isListening ? .opening : coordinator.relay == nil ? .voice : .caution)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(Motion.fade, value: coordinator.microphoneMuted)
        .onChange(of: mode, initial: true) { _, mode in
            if mode == .finishing { finishedAt = Date() }
        }
    }
}

enum BubbleProgress {
    /// Part du trait déjà blanche : vite au début, puis elle attend le vrai texte en respirant près du curseur.
    static func written(after elapsed: Double) -> CGFloat {
        let arrival = 0.86 * (1 - exp(-elapsed / 0.42))
        let breath = elapsed > 1.2 ? 0.07 * sin((elapsed - 1.2) * 3.4) : 0
        return CGFloat(arrival + breath)
    }
}

/// Lit la voix lui-même : seul ce petit morceau se redessine à la cadence de l'écran.
private struct LiveThread: View {
    @Environment(AppModel.self) private var model
    @Environment(\.bubbleReduceMotion) private var reduceMotion
    var tone: VoiceThread.Tone

    var body: some View {
        VoiceThread(string: model.coordinator.voiceMeter.string, tone: tone, reduceMotion: reduceMotion)
    }
}

private struct BubbleClock: View {
    var since: Date
    var metrics: BubbleMetrics

    var body: some View {
        TimelineView(.periodic(from: since, by: 1)) { timeline in
            let seconds = max(0, Int(timeline.date.timeIntervalSince(since).rounded(.down)))
            Text(verbatim: String(format: "%d:%02d", seconds / 60, seconds % 60))
                .font(.system(size: 11.5 * metrics.scale, weight: .medium).monospacedDigit())
                .foregroundStyle(.white.opacity(0.6))
                .frame(minWidth: metrics.clockWidth)
        }
        .accessibilityLabel(Text("Durée de la dictée"))
    }
}

/// Bouton rond posé dans la bulle.
struct BubbleControl: View {
    @State private var hovered = false
    var symbol: String
    var help: String
    var prominent = false
    var metrics = BubbleMetrics()
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 10.5 * metrics.scale, weight: .bold))
                .foregroundStyle(.white.opacity(prominent || hovered ? 1 : 0.75))
                .frame(width: metrics.control, height: metrics.control)
                .background {
                    Circle().fill(prominent ? Palette.voiceField : Color.white.opacity(hovered ? 0.2 : 0.11))
                        .brightness(prominent && hovered ? 0.08 : 0)
                }
                .contentShape(Circle().inset(by: -4))
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .animation(Motion.fade, value: hovered)
        .help(help)
        .accessibilityLabel(help)
    }
}
