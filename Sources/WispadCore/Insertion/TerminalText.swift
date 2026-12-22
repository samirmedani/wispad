import Foundation

/// Dans un terminal, chaque fin de ligne lance une commande. Les shells modernes gardent un collage de plusieurs lignes
/// sans rien exécuter (collage entre crochets) ; une fin de ligne en trop, ou des lignes tapées une à une, les lancent.
public enum TerminalText {
    static let apps: Set<String> = [
        "com.apple.Terminal", "com.googlecode.iterm2", "com.mitchellh.ghostty", "com.github.wez.wezterm",
        "net.kovidgoyal.kitty", "org.alacritty", "io.alacritty", "dev.warp.Warp-Stable",
    ]
    /// Champ où un terminal dessiné par une page (xterm.js) reçoit les touches : celui de VS Code et de ses dérivés.
    private static let webInput = "xterm-helper-textarea"

    public static func isTerminal(bundleID: String?) -> Bool {
        bundleID.map(apps.contains) ?? false
    }

    public static func isTerminal(webClasses: [String]) -> Bool {
        webClasses.contains(webInput)
    }

    /// Le texte sans sa fin de ligne : la commande attend Entrée.
    public static func pasted(_ text: String) -> String {
        let kept = text.lastIndex { !$0.isWhitespace }.map { text.index(after: $0) } ?? text.startIndex
        return text[kept...].contains(where: \.isNewline) ? String(text[..<kept]) : text
    }
}
