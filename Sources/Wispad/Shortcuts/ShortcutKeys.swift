import Foundation
import WispadCore

/// Une touche d'un raccourci, comme sur un clavier Mac : symbole (⌃) et nom (« control »), ou le seul nom d'une
/// lettre (« V »). `keyCode` donne sa place sur le schéma du clavier.
struct ShortcutKey: Hashable {
    var keyCode: Int
    var symbol: String?
    var systemImage: String?
    var name: String

    init(keyCode: Int, symbol: String? = nil, systemImage: String? = nil, name: String) {
        self.keyCode = keyCode
        self.symbol = symbol
        self.systemImage = systemImage
        self.name = name
    }

    /// Lettre, chiffre ou flèche : un seul caractère, écrit en grand au centre de la touche.
    var isGlyph: Bool { symbol == nil && systemImage == nil && name.count == 1 }
}

/// Touches à dessiner pour un raccourci, dans l'ordre de macOS (fn ⌃ ⌥ ⇧ ⌘, puis la touche).
enum ShortcutKeys {
    /// Modificateurs de gauche : ceux que l'on allume sur le schéma.
    static let function = ShortcutKey(keyCode: ChordMatcher.functionKeyCode, systemImage: "globe", name: "fn")
    static let control = ShortcutKey(keyCode: 59, symbol: "⌃", name: "control")
    static let option = ShortcutKey(keyCode: 58, symbol: "⌥", name: "option")
    static let shift = ShortcutKey(keyCode: 56, symbol: "⇧", name: "shift")
    static let command = ShortcutKey(keyCode: 55, symbol: "⌘", name: "command")

    /// Raccourci de dictée : fn seule, un modificateur de droite seul, ou modificateurs (masques `ModifierMask`) puis une
    /// touche.
    /// `name` : nom de la touche, celui de la disposition active par défaut (fil principal).
    @MainActor static func dictation(keyCode: Int, modifiers: UInt64,
                          name: @MainActor (Int) -> String = KeyLabels.name(for:)) -> [ShortcutKey] {
        switch LoneModifier(keyCode: keyCode) {
        case .function?: return [function]
        case .rightOption?: return [ShortcutKey(keyCode: keyCode, symbol: "⌥", name: String(localized: "option droite"))]
        case .rightCommand?: return [ShortcutKey(keyCode: keyCode, symbol: "⌘", name: String(localized: "command droite"))]
        case .rightControl?: return [ShortcutKey(keyCode: keyCode, symbol: "⌃", name: String(localized: "control droite"))]
        default: break
        }
        var keys = modifierKeys(modifiers)
        // Flèches et touches F portent fn dans chaque frappe : ce n'est pas une touche de plus à enfoncer.
        if modifiers & ModifierMask.function != 0, !PasteShortcutRules.carriesFunctionFlag(keyCode) {
            keys.insert(function, at: 0)
        }
        return keys + [key(keyCode, name: name)]
    }

    /// « Coller la dernière dictée » : modificateurs puis touche, jamais fn.
    @MainActor static func paste(_ shortcut: PasteShortcut,
                                 name: @MainActor (Int) -> String = KeyLabels.name(for:)) -> [ShortcutKey] {
        modifierKeys(shortcut.modifiers) + [key(shortcut.keyCode, name: name)]
    }

    /// Lecture par VoiceOver : « control option V ».
    static func spoken(_ keys: [ShortcutKey]) -> String {
        keys.map(\.name).joined(separator: " ")
    }

    private static func modifierKeys(_ flags: UInt64) -> [ShortcutKey] {
        var keys: [ShortcutKey] = []
        if flags & ModifierMask.control != 0 { keys.append(control) }
        if flags & ModifierMask.option != 0 { keys.append(option) }
        if flags & ModifierMask.shift != 0 { keys.append(shift) }
        if flags & ModifierMask.command != 0 { keys.append(command) }
        return keys
    }

    @MainActor private static func key(_ keyCode: Int, name: @MainActor (Int) -> String) -> ShortcutKey {
        let symbols: [Int: String] = [36: "↩", 48: "⇥", 51: "⌫"]
        return ShortcutKey(keyCode: keyCode, symbol: symbols[keyCode], name: name(keyCode))
    }
}
