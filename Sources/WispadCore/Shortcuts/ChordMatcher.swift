import Foundation

public enum ModifierMask {
    public static let command: UInt64 = 1_048_576
    public static let shift: UInt64 = 131_072
    public static let option: UInt64 = 524_288
    public static let control: UInt64 = 262_144
    public static let function: UInt64 = 8_388_608
    public static let relevant = command | shift | option | control | function
}

/// Modificateur qui sert de raccourci à lui seul : fn (ou 🌐), et ⌥, ⌘ ou ⌃ de droite pour les claviers sans fn. Ceux
/// de gauche et ⇧ servent sans cesse aux combinaisons des apps : ils ne se choisissent pas seuls.
public struct LoneModifier: Equatable, Sendable {
    public let keyCode: Int
    /// Drapeau de la frappe, le même à gauche et à droite.
    public let mask: UInt64
    /// Bits du clavier (`IOLLEvent.h`) qui distinguent la touche de sa jumelle de gauche ; 0 pour fn, unique.
    private let right: UInt64
    private let left: UInt64

    public static let function = LoneModifier(keyCode: ChordMatcher.functionKeyCode, mask: ModifierMask.function, right: 0, left: 0)
    public static let rightOption = LoneModifier(keyCode: 61, mask: ModifierMask.option, right: 0x40, left: 0x20)
    public static let rightCommand = LoneModifier(keyCode: 54, mask: ModifierMask.command, right: 0x10, left: 0x08)
    public static let rightControl = LoneModifier(keyCode: 62, mask: ModifierMask.control, right: 0x2000, left: 0x01)
    public static let all = [function, rightOption, rightCommand, rightControl]

    private init(keyCode: Int, mask: UInt64, right: UInt64, left: UInt64) {
        self.keyCode = keyCode
        self.mask = mask
        self.right = right
        self.left = left
    }

    public init?(keyCode: Int) {
        guard let known = Self.all.first(where: { $0.keyCode == keyCode }) else { return nil }
        self = known
    }

    /// Enfoncé, et lui seul. Les bits du clavier manquent dans les frappes de certains logiciels : le drapeau suffit alors.
    public func isAlone(in flags: UInt64) -> Bool {
        guard flags & ModifierMask.relevant == mask else { return false }
        let sides = flags & (left | right)
        return sides == 0 || sides == right
    }
}

public enum KeyPhase: Equatable, Sendable {
    case down
    case up
    case flags
}

public enum ChordEdge: Equatable, Sendable {
    case down
    case up
    /// Raccourci combiné à une autre touche : ce n'était pas un appui, encore moins la moitié d'un double.
    case combined
}

public struct ChordTransition: Equatable, Sendable {
    public var swallow: Bool
    public var edge: ChordEdge?
    public var chordIsDown: Bool

    public init(swallow: Bool, edge: ChordEdge?, chordIsDown: Bool) {
        self.swallow = swallow
        self.edge = edge
        self.chordIsDown = chordIsDown
    }
}

public enum ChordMatcher {
    /// Code de la touche fn : configurée seule, elle sert de raccourci sans autre touche.
    public static let functionKeyCode = 63

    public static func step(
        phase: KeyPhase,
        keyCode: Int,
        flags: UInt64,
        configuredKey: Int,
        configuredFlags: UInt64,
        autorepeat: Bool,
        chordIsDown: Bool,
        recording: Bool
    ) -> ChordTransition {
        if recording {
            // « Modifier » dans Réglages : la fenêtre de Wispad lit la touche essayée (`ShortcutCapture`). Ici, elle ne
            // démarre rien et passe ; seule fn reste avalée, sinon macOS lancerait sa propre action. Un accord déjà
            // enfoncé se termine encore, relâché ou combiné à une autre touche.
            var transition = step(
                phase: phase, keyCode: keyCode, flags: flags, configuredKey: configuredKey, configuredFlags: configuredFlags,
                autorepeat: autorepeat, chordIsDown: chordIsDown, recording: false
            )
            if transition.edge == .down {
                transition.edge = nil
                transition.chordIsDown = chordIsDown
            }
            switch phase {
            case .down where !autorepeat: transition.swallow = false
            case .flags: transition.swallow = keyCode == functionKeyCode
            case .down, .up: break
            }
            return transition
        }
        if let modifier = LoneModifier(keyCode: configuredKey) {
            return alone(modifier, phase: phase, keyCode: keyCode, flags: flags, chordIsDown: chordIsDown)
        }
        let current = flags & ModifierMask.relevant
        let required = configuredFlags & ModifierMask.relevant
        if phase == .flags {
            if chordIsDown, current != required {
                return ChordTransition(swallow: false, edge: .up, chordIsDown: false)
            }
            return ChordTransition(swallow: false, edge: nil, chordIsDown: chordIsDown)
        }
        guard keyCode == configuredKey else {
            return ChordTransition(swallow: false, edge: nil, chordIsDown: chordIsDown)
        }
        if phase == .down {
            if autorepeat {
                return ChordTransition(swallow: chordIsDown, edge: nil, chordIsDown: chordIsDown)
            }
            guard current == required else {
                return ChordTransition(swallow: false, edge: nil, chordIsDown: chordIsDown)
            }
            if chordIsDown {
                return ChordTransition(swallow: true, edge: nil, chordIsDown: true)
            }
            return ChordTransition(swallow: true, edge: .down, chordIsDown: true)
        }
        if phase == .up, chordIsDown {
            return ChordTransition(swallow: true, edge: .up, chordIsDown: false)
        }
        return ChordTransition(swallow: false, edge: nil, chordIsDown: chordIsDown)
    }

    /// Modificateur seul : appui sans autre modificateur, fini au relâchement ou dès qu'une autre touche s'y ajoute.
    private static func alone(_ modifier: LoneModifier, phase: KeyPhase, keyCode: Int, flags: UInt64, chordIsDown: Bool) -> ChordTransition {
        let isAlone = modifier.isAlone(in: flags)
        switch phase {
        case .flags where keyCode == modifier.keyCode:
            // fn est avalée pour que macOS ne déclenche pas son action fn / 🌐 (dictée Apple, emojis). Les autres restent
            // à l'app, qui en a besoin pour ses combinaisons.
            let edge: ChordEdge? = isAlone == chordIsDown ? nil : (isAlone ? .down : .up)
            return ChordTransition(swallow: keyCode == functionKeyCode, edge: edge, chordIsDown: isAlone)
        case .flags:
            // Un autre modificateur relâché alors que fn reste tenue (fn ⌃ ←) n'est pas un appui sur fn.
            if chordIsDown, !isAlone {
                return ChordTransition(swallow: false, edge: .combined, chordIsDown: false)
            }
        case .down:
            if chordIsDown, keyCode != modifier.keyCode {
                return ChordTransition(swallow: false, edge: .combined, chordIsDown: false)
            }
        case .up:
            break
        }
        return ChordTransition(swallow: false, edge: nil, chordIsDown: chordIsDown)
    }
}
