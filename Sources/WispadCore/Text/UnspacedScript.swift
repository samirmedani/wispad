import Foundation

extension Unicode.Scalar {
    /// Sinogramme ou kana : une écriture sans espace, où chaque signe compte.
    var isUnspacedScript: Bool {
        switch value {
        // Avant les kana et les sinogrammes, rien : le cas de presque tous les textes.
        case 0..<0x3005: return false
        // 々〆〇, hiragana, katakana et ses extensions.
        case 0x3005...0x3007, 0x3041...0x3096, 0x309D...0x309F, 0x30A1...0x30FA, 0x30FC...0x30FF, 0x31F0...0x31FF, 0xFF66...0xFF9F: return true
        case 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, 0x20000...0x323AF: return true
        default: return false
        }
    }

    var isKana: Bool { isUnspacedScript && (0x3041...0x31FF ~= value || 0xFF66...0xFF9F ~= value) }
}

extension Character {
    var isUnspacedScript: Bool { unicodeScalars.first?.isUnspacedScript == true }

    /// Ponctuation pleine chasse (« 、 », « 。 », « 「 », « ！ ») : elle porte déjà son blanc.
    var isWidePunctuation: Bool {
        guard let value = unicodeScalars.first?.value else { return false }
        return switch value {
        case 0x3001...0x3003, 0x3008...0x3011, 0x3014...0x301F, 0xFF01...0xFF0F, 0xFF1A...0xFF20, 0xFF3B...0xFF40, 0xFF5B...0xFF65: true
        default: false
        }
    }
}
