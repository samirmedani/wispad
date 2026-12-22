import Foundation

/// Raccourci de dictée quand macOS ne transmet pas les frappes des autres apps : une combinaison ordinaire, que le
/// système signale lui-même sans rien demander. Impossible avec fn ou un modificateur seul.
public enum PlainShortcut {
    /// ⌃⌥D : d'une main, à côté de ⌃⌥V qui colle la dernière dictée.
    public static let standard = PasteShortcut(keyCode: 2, modifiers: ModifierMask.control | ModifierMask.option)
    /// ⌃⌥ sont les touches de VoiceOver.
    public static let withVoiceOver = PasteShortcut(keyCode: 2, modifiers: ModifierMask.control | ModifierMask.shift)

    /// Le raccourci choisi s'il est ordinaire, sinon le premier libre. `system` : raccourcis activés dans macOS.
    public static func choice(keyCode: Int, flags: UInt64, voiceOver: Bool, system: [PasteShortcut]) -> PasteShortcut {
        let own = PasteShortcut(keyCode: keyCode, modifiers: flags)
        let needsFunction = flags & ModifierMask.function != 0 && !PasteShortcutRules.carriesFunctionFlag(keyCode)
        if LoneModifier(keyCode: keyCode) == nil, !needsFunction { return own }
        let candidates = voiceOver ? [withVoiceOver] : [standard, withVoiceOver]
        return candidates.first { candidate in !system.contains { $0.sameCombination(as: candidate) } } ?? candidates[0]
    }
}

extension PasteShortcut {
    /// Modificateurs au format de Carbon, l'inverse de `modifiers(carbon:)`.
    public var carbonModifiers: Int {
        var carbon = 0
        if modifiers & ModifierMask.command != 0 { carbon |= 0x100 }
        if modifiers & ModifierMask.shift != 0 { carbon |= 0x200 }
        if modifiers & ModifierMask.option != 0 { carbon |= 0x800 }
        if modifiers & ModifierMask.control != 0 { carbon |= 0x1000 }
        return carbon
    }
}
