import Foundation

public enum WordCount {
    /// Le chinois et le japonais s'écrivent sans espace : deux signes y comptent pour un mot, à peu près la longueur d'un mot dans
    /// ces langues. « 明日は10時に会議があります » compte 7 mots : 12 signes, puis « 10 ».
    public static func count(_ text: String) -> Int {
        func isListMarker(_ token: Substring) -> Bool {
            if ["-", "*", "+", "•"].contains(token) { return true }
            guard token.last == "." || token.last == ")" else { return false }
            let digits = token.dropLast()
            return !digits.isEmpty && digits.allSatisfy { $0.isASCII && $0.isNumber }
        }

        var count = 0
        var fence: (character: Character, length: Int)?
        for line in text.split(whereSeparator: { $0.isNewline }) {
            let tokens = line.split(whereSeparator: { $0.isWhitespace })
            count += tokens.reduce(0) { $0 + words(in: $1) }
            if fence == nil, tokens.count > 1, let first = tokens.first, isListMarker(first) {
                count -= 1
            }

            let content = line.drop(while: { $0.isWhitespace })
            guard let head = content.first, head == "`" || head == "~" else { continue }
            let run = content.prefix(while: { $0 == head }).count
            guard run >= 3 else { continue }
            if let current = fence {
                if current.character == head, run >= current.length,
                   content.dropFirst(run).allSatisfy({ $0.isWhitespace }) {
                    fence = nil
                }
            } else {
                fence = (head, run)
            }
        }
        return count
    }

    private static func words(in token: Substring) -> Int {
        let signs = token.unicodeScalars.reduce(0) { $0 + ($1.isUnspacedScript ? 1 : 0) }
        guard signs > 0 else { return 1 }
        // Un mot latin ou un nombre au milieu des signes compte pour un.
        let others = token.split { $0.isUnspacedScript || !($0.isLetter || $0.isNumber) }.count
        return (signs + 1) / 2 + others
    }
}
