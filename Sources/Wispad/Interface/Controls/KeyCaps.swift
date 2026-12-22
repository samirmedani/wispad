import SwiftUI
import WispadCore

/// Une touche de clavier dessinée : face claire, lèvre en bas, comme une vraie touche de Mac.
struct KeyCap: View {
    enum Size {
        case small, medium, large

        var height: CGFloat { switch self { case .small: 22; case .medium: 34; case .large: 64 } }
        var font: CGFloat { switch self { case .small: 11; case .medium: 14; case .large: 20 } }
        var radius: CGFloat { height * 0.27 }
        var lip: CGFloat { switch self { case .small: 1.5; case .medium: 2; case .large: 4 } }
    }

    var key: ShortcutKey
    var size: Size = .small
    /// Touche enfoncée ou reçue.
    var isPressed = false
    /// Sur un fond vermillon, la touche est blanche dans les deux apparences.
    var onVoice = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: size.radius, style: .continuous)
        HStack(spacing: size.font * 0.3) {
            if let image = key.systemImage {
                Image(systemName: image).font(.system(size: size.font * 0.86)).opacity(0.62)
            } else if let symbol = key.symbol {
                Text(symbol).font(.system(size: size.font)).opacity(0.62)
            }
            Text(key.name).font(.system(size: key.isGlyph ? size.font * 1.12 : size.font, weight: .semibold))
        }
        .foregroundStyle(ink)
        .lineLimit(1)
        .fixedSize()
        .padding(.horizontal, size.height * 0.34)
        .frame(minWidth: size.height * 1.12)
        .frame(height: size.height)
        .background { shape.fill(face) }
        .overlay { shape.strokeBorder(edge, lineWidth: 1) }
        .offset(y: isPressed ? size.lip : 0)
        .background { shape.fill(lip).offset(y: size.lip) }
        .animation(.snappy(duration: 0.12), value: isPressed)
    }

    private var ink: Color { onVoice ? Palette.ink : isPressed ? Palette.voice : .primary }
    private var face: Color { onVoice ? .white : Palette.sheet }
    private var edge: Color { onVoice ? .black.opacity(0.08) : .primary.opacity(isPressed ? 0.24 : 0.14) }
    private var lip: Color { onVoice ? Color(red: 0.62, green: 0.13, blue: 0.04) : .primary.opacity(0.22) }
}

/// Un raccourci entier, lu d'un bloc par VoiceOver.
struct KeyCaps: View {
    var keys: [ShortcutKey]
    var size: KeyCap.Size = .small
    var isPressed = false
    var onVoice = false

    var body: some View {
        HStack(spacing: size.height * 0.2) {
            ForEach(Array(keys.enumerated()), id: \.offset) { _, key in
                KeyCap(key: key, size: size, isPressed: isPressed, onVoice: onVoice)
            }
        }
        .padding(.bottom, size.lip)
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(ShortcutKeys.spoken(keys))
    }
}

/// Le raccourci de dictée et ses deux gestes.
struct ShortcutHint: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 14) {
            KeyCaps(keys: model.dictationKeys, size: .medium)
            VStack(alignment: .leading, spacing: 2) {
                Text("Maintiens pour dicter").font(.system(size: 13, weight: .medium))
                Text("Deux appuis rapides : mains libres").font(.system(size: 12)).foregroundStyle(.secondary)
            }
        }
    }
}

extension AppModel {
    /// Le raccourci choisi.
    var chosenKeys: [ShortcutKey] { ShortcutKeys.dictation(keyCode: settings.keyCode, modifiers: settings.modifierFlags) }

    /// Ce qu'il faut tenir en ce moment, où qu'on soit : le raccourci choisi, ou sa doublure tant que macOS le retient.
    var dictationKeys: [ShortcutKey] { plainShortcut.map { ShortcutKeys.paste($0) } ?? chosenKeys }

    /// Le même, en une ligne de menu.
    var dictationShortcut: String {
        plainShortcut.map { KeyLabels.describe(keyCode: $0.keyCode, modifiers: $0.modifiers) }
            ?? KeyLabels.describe(keyCode: settings.keyCode, modifiers: settings.modifierFlags)
    }
}
