import Foundation

/// Touches tapées pendant « Modifier » dans Réglages › Raccourci : dit quel raccourci elles forment. Une touche compte
/// à l'enfoncement, avec ses modificateurs. Un modificateur seul (`LoneModifier`) compte à son relâchement, si rien
/// d'autre n'a été enfoncé avec lui : fn + F5 reste F5, ⌥ droite + une touche reste une combinaison.
public struct ShortcutCapture: Equatable, Sendable {
    public struct Typed: Equatable, Sendable {
        public var keyCode: Int
        public var flags: UInt64

        public init(keyCode: Int, flags: UInt64) {
            self.keyCode = keyCode
            self.flags = flags
        }
    }

    private var alone: LoneModifier?

    public init() {}

    public mutating func handle(_ event: KeyEvent) -> Typed? {
        switch event.phase {
        case .flags:
            guard let modifier = LoneModifier(keyCode: event.keyCode) else {
                alone = nil
                return nil
            }
            if modifier.isAlone(in: event.flags) {
                alone = modifier
                return nil
            }
            defer { alone = nil }
            let released = event.flags & ModifierMask.relevant == 0
            return alone == modifier && released ? Typed(keyCode: modifier.keyCode, flags: modifier.mask) : nil
        case .down:
            alone = nil
            guard !event.autorepeat, event.keyCode != ChordMatcher.functionKeyCode else { return nil }
            return Typed(keyCode: event.keyCode, flags: event.flags & ModifierMask.relevant)
        case .up:
            return nil
        }
    }
}
