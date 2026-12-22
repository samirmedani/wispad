import Carbon.HIToolbox
import SwiftUI
import WispadCore

/// Le clavier du Mac posé sur le papier, avec les touches du raccourci enfoncées.
struct KeyboardStage: View {
    var keys: [ShortcutKey]
    /// Une touche est attendue : le clavier s'efface derrière la consigne.
    var isRecording = false

    var body: some View {
        GeometryReader { proxy in
            let unit = proxy.size.width / (MacKeyboardLayout.width + 2 * Self.margin)
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: unit * 0.42, style: .continuous).fill(.primary.opacity(0.045))
                keyboard(unit: unit)
                    .opacity(isRecording ? 0.35 : 1)
                    .offset(x: Self.margin * unit, y: Self.margin * unit)
                if isRecording { prompt.frame(width: proxy.size.width, height: proxy.size.height).transition(.opacity.combined(with: .scale(scale: 0.97))) }
            }
        }
        .aspectRatio((MacKeyboardLayout.width + 2 * Self.margin) / (MacKeyboardLayout.height + 2 * Self.margin), contentMode: .fit)
        .animation(Motion.quick, value: keys)
        .animation(Motion.quick, value: isRecording)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(isRecording ? String(localized: "Appuie sur les touches de ton choix") : ShortcutKeys.spoken(keys))
    }

    private static let margin: CGFloat = 0.34

    private func keyboard(unit: CGFloat) -> some View {
        let characters = KeyboardLayout.characters(for: KeyboardLayout.characterKeyCodes)
        let lit = isRecording ? [] : Set(keys.map(\.keyCode))
        let gap = unit * 0.1
        return ZStack(alignment: .topLeading) {
            ForEach(MacKeyboardLayout.current, id: \.self) { key in
                StageKey(label: key.label ?? MacKeyboardLayout.engraving(characters[key.code] ?? "", code: key.code),
                         isLit: lit.contains(key.code), unit: unit, notch: key.notch * unit)
                    .frame(width: key.width * unit - gap, height: key.height * unit - gap)
                    .offset(x: key.x * unit + gap / 2, y: key.y * unit + gap / 2)
            }
        }
    }

    private var prompt: some View {
        HStack(spacing: 12) {
            Circle().fill(Palette.voiceOnInk).frame(width: 8, height: 8)
            Text("Appuie sur les touches de ton choix").font(.system(size: 13, weight: .semibold)).foregroundStyle(.white)
            Text("Échap annule").font(.system(size: 12)).foregroundStyle(.white.opacity(0.6))
        }
        .padding(.horizontal, 18)
        .frame(height: 38)
        .background(Capsule().fill(Palette.ink))
    }
}

private struct StageKey: View {
    var label: String
    var isLit: Bool
    var unit: CGFloat
    var notch: CGFloat = 0

    var body: some View {
        let shape = KeyShape(radius: unit * 0.17, notch: notch)
        let lip = unit * 0.045
        Text(label)
            .font(.system(size: unit * (isLit ? 0.34 : 0.29), weight: isLit ? .semibold : .regular))
            .foregroundStyle(isLit ? .white : .primary.opacity(0.5))
            .lineLimit(1)
            .minimumScaleFactor(0.5)
            .padding(.leading, notch)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background { shape.fill(isLit ? Palette.voiceField : Palette.sheet) }
            .overlay { shape.stroke(isLit ? .clear : .primary.opacity(0.1), lineWidth: 0.75) }
            // Une touche enfoncée n'a plus d'épaisseur.
            .offset(y: isLit ? lip : 0)
            .background { shape.fill(.primary.opacity(isLit ? 0 : 0.14)).offset(y: lip) }
    }
}

/// Une touche : un rectangle arrondi, ou l'équerre de l'Entrée européenne.
private struct KeyShape: Shape {
    var radius: CGFloat
    var notch: CGFloat

    func path(in rect: CGRect) -> Path {
        guard notch > 0 else { return Path(roundedRect: rect, cornerRadius: radius, style: .continuous) }
        let top = CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: rect.height / 2)
        let stem = CGRect(x: rect.minX + notch, y: rect.minY, width: rect.width - notch, height: rect.height)
        return Path(roundedRect: top, cornerRadius: radius, style: .continuous).union(Path(roundedRect: stem, cornerRadius: radius, style: .continuous))
    }
}

/// Clavier de MacBook en unités de touche : une lettre fait 1 × 1, la rangée des touches de fonction est moins haute. Les
/// positions suivent les codes de touche de macOS, indépendants de la disposition.
enum MacKeyboardLayout {
    struct Key: Hashable {
        /// Code de touche macOS ; -1 pour Touch ID, qui n'en a pas.
        var code: Int
        /// Inscription fixe (esc, ⇧, ⌘…) ; nil pour une touche de caractère, lue dans la disposition active.
        var label: String?
        var x: CGFloat
        var y: CGFloat
        var width: CGFloat
        var height: CGFloat
        /// Retrait à gauche de la rangée du bas : l'Entrée européenne, en équerre sur deux rangées.
        var notch: CGFloat = 0

        /// Place prise, en un ou deux rectangles.
        var areas: [CGRect] {
            guard notch > 0 else { return [CGRect(x: x, y: y, width: width, height: height)] }
            return [CGRect(x: x, y: y, width: width, height: height / 2),
                    CGRect(x: x + notch, y: y + height / 2, width: width - notch, height: height / 2)]
        }
    }

    static let width: CGFloat = 14.5
    static let functionRowHeight: CGFloat = 0.6
    static let height: CGFloat = functionRowHeight + 5

    static let american = keys(european: false)
    /// Une touche de plus à côté de Maj, et l'Entrée en équerre : les Mac vendus en Europe.
    static let european = keys(european: true)

    /// Le clavier utilisé en dernier.
    static var current: [Key] { KBGetLayoutType(Int16(LMGetKbdType())) == PhysicalKeyboardLayoutType(kKeyboardISO) ? european : american }

    private struct Spec {
        var code: Int
        var label: String?
        var width: CGFloat = 1
    }

    private static func rows(european: Bool) -> [[Spec]] {
        // Touches de caractère : inscription lue dans la disposition active.
        func letters(_ codes: Int...) -> [Spec] { codes.map { Spec(code: $0) } }
        let functions = [122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111, -1].map { Spec(code: $0, label: "") }
        let digits = letters(18, 19, 20, 21, 23, 22, 26, 28, 25, 29, 27, 24)
        let top = letters(12, 13, 14, 15, 17, 16, 32, 34, 31, 35, 33, 30)
        let home = letters(0, 1, 2, 3, 5, 4, 38, 40, 37, 41, 39)
        let bottom = letters(6, 7, 8, 9, 11, 45, 46, 43, 47, 44)
        return [
            [Spec(code: 53, label: "esc", width: 1.5)] + functions,
            letters(european ? 10 : 50) + digits + [Spec(code: 51, label: "⌫", width: 1.5)],
            [Spec(code: 48, label: "⇥", width: 1.5)] + top + (european ? [] : letters(42)),
            [Spec(code: 57, label: "⇪", width: 1.75)] + home + (european ? letters(42) : [Spec(code: 36, label: "↩", width: 1.75)]),
            [Spec(code: 56, label: "⇧", width: european ? 1.25 : 2.25)] + (european ? letters(50) : []) + bottom + [Spec(code: 60, label: "⇧", width: 2.25)],
            [
                Spec(code: 63, label: "fn"), Spec(code: 59, label: "⌃"), Spec(code: 58, label: "⌥"),
                Spec(code: 55, label: "⌘", width: 1.25), Spec(code: 49, label: "", width: 5),
                Spec(code: 54, label: "⌘", width: 1.25), Spec(code: 61, label: "⌥"),
            ],
        ]
    }

    private static func keys(european: Bool) -> [Key] {
        var keys: [Key] = []
        for (index, row) in rows(european: european).enumerated() {
            let y = index == 0 ? 0 : functionRowHeight + CGFloat(index - 1)
            let height = index == 0 ? functionRowHeight : 1
            var x: CGFloat = 0
            for spec in row {
                keys.append(Key(code: spec.code, label: spec.label, x: x, y: y, width: spec.width, height: height))
                x += spec.width
            }
        }
        if european { keys.append(Key(code: 36, label: "↩", x: 13.5, y: functionRowHeight + 1, width: 1, height: 2, notch: 0.25)) }
        // Flèches en T inversé : ← et → pleine hauteur, ↑ et ↓ en demi-touches l'une sur l'autre.
        let bottom = functionRowHeight + 4
        keys.append(Key(code: 123, label: "←", x: 11.5, y: bottom, width: 1, height: 1))
        keys.append(Key(code: 126, label: "↑", x: 12.5, y: bottom, width: 1, height: 0.5))
        keys.append(Key(code: 125, label: "↓", x: 12.5, y: bottom + 0.5, width: 1, height: 0.5))
        keys.append(Key(code: 124, label: "→", x: 13.5, y: bottom, width: 1, height: 1))
        return keys
    }

    /// Gravée comme sur les Mac : les lettres en capitales, mais « é » et « ç » en minuscules au-dessus des chiffres.
    static func engraving(_ character: String, code: Int) -> String {
        let digits: Set = [18, 19, 20, 21, 23, 22, 26, 28, 25, 29]
        return digits.contains(code) || "ÉÈÀÙÒÌ".contains(character) ? character.lowercased() : character
    }
}
