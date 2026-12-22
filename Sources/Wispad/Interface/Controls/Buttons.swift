import SwiftUI

/// Boutons de Wispad. Encre : l'action attendue. Vermillon : ce qui touche à la voix. Discret : tout le reste.
struct InkButtonStyle: ButtonStyle {
    enum Tone { case ink, voice, quiet, onVoice }
    var tone: Tone = .ink
    var compact = false

    func makeBody(configuration: Configuration) -> some View {
        InkButtonBody(configuration: configuration, tone: tone, compact: compact)
    }

    private struct InkButtonBody: View {
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.colorScheme) private var scheme
        @State private var hovering = false
        var configuration: Configuration
        var tone: Tone
        var compact: Bool

        var body: some View {
            configuration.label
                .font(.system(size: compact ? 12 : 13, weight: tone == .quiet ? .medium : .semibold))
                .lineLimit(1)
                .foregroundStyle(foreground)
                .padding(.horizontal, compact ? 11 : 16)
                .frame(height: compact ? 26 : 34)
                .background(Capsule(style: .continuous).fill(background))
                .contentShape(Capsule())
                .opacity(isEnabled ? 1 : 0.4)
                .scaleEffect(configuration.isPressed ? 0.97 : 1)
                .animation(Motion.quick, value: configuration.isPressed)
                .animation(Motion.fade, value: hovering)
                .onHover { hovering = $0 && isEnabled }
        }

        private var foreground: Color {
            switch tone {
            case .ink: return scheme == .dark ? Palette.ink : .white
            case .voice: return .white
            case .quiet: return .primary.opacity(0.86)
            case .onVoice: return Palette.voiceField
            }
        }

        private var background: Color {
            let pressed = configuration.isPressed
            switch tone {
            case .ink: return (scheme == .dark ? Color.white : Palette.ink).opacity(pressed ? 0.8 : hovering ? 0.88 : 1)
            case .voice: return Palette.voiceField.opacity(pressed ? 0.82 : hovering ? 0.92 : 1)
            case .quiet: return .primary.opacity(pressed ? 0.14 : hovering ? 0.1 : 0.06)
            case .onVoice: return .white.opacity(pressed ? 0.82 : hovering ? 0.92 : 1)
            }
        }
    }
}

extension ButtonStyle where Self == InkButtonStyle {
    static var ink: InkButtonStyle { InkButtonStyle() }
    static var voice: InkButtonStyle { InkButtonStyle(tone: .voice) }
    static var onVoice: InkButtonStyle { InkButtonStyle(tone: .onVoice) }
    static var quiet: InkButtonStyle { InkButtonStyle(tone: .quiet, compact: true) }
}

/// Bouton d'icône : sans fond au repos, une pastille au survol.
struct IconButton: View {
    var symbol: String
    var label: String
    var tint: Color?
    var size: CGFloat = 26
    var action: () -> Void
    @State private var hovering = false

    init(_ symbol: String, _ label: String, tint: Color? = nil, size: CGFloat = 26, action: @escaping () -> Void) {
        self.symbol = symbol
        self.label = label
        self.tint = tint
        self.size = size
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size * 0.48, weight: .medium))
                .foregroundStyle(tint ?? .primary.opacity(hovering ? 0.92 : 0.62))
                .contentTransition(.symbolEffect(.replace.downUp))
                .frame(width: size, height: size)
                .background(RoundedRectangle(cornerRadius: size * 0.3, style: .continuous).fill(.primary.opacity(hovering ? 0.08 : 0)))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(Motion.fade, value: hovering)
        .help(label)
        .accessibilityLabel(label)
    }
}

/// Lien dans une phrase ou sous un texte : souligné au survol.
struct TextLinkStyle: ButtonStyle {
    var color: Color = .primary

    func makeBody(configuration: Configuration) -> some View {
        LinkBody(configuration: configuration, color: color)
    }

    private struct LinkBody: View {
        @State private var hovering = false
        var configuration: Configuration
        var color: Color

        var body: some View {
            configuration.label
                .foregroundStyle(color)
                .underline(hovering, color: color.opacity(0.5))
                .opacity(configuration.isPressed ? 0.6 : 1)
                .contentShape(Rectangle())
                .onHover { hovering = $0 }
        }
    }
}
