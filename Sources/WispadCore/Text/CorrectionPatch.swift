import Foundation

/// Compare deux écoutes d'une même dictée mot à mot, en un ou deux endroits courts : le garde-fou s'en sert pour garder un
/// petit mot réellement entendu (`keepHeardWord`), et le vote des écoutes pour ses mots (`ListeningVote`).
public enum CorrectionPatch {
    /// Au plus deux endroits, de trois mots au plus de chaque côté : au-delà, le sens a pu changer.
    static let maxBlocks = 2
    static let maxWordsPerSide = 3
    static let maxWords = 400

    struct Word {
        let range: Range<String.Index>
        let key: String
    }

    /// Un endroit où les deux écoutes diffèrent. Côté flux vide : mot ajouté par le fichier ; côté fichier vide : mot
    /// retiré. Ces deux-là sont toujours entre deux mots communs.
    struct Block {
        let stream: Range<Int>
        let file: Range<Int>
    }

    /// Mots : suites de lettres et de chiffres. La ponctuation, les apostrophes et les tirets les séparent ;
    /// la clé ignore casse et accents, et les hésitations sont écartées.
    static func words(in text: String) -> [Word] {
        var result: [Word] = []
        var start: String.Index?
        var index = text.startIndex
        func close(_ end: String.Index) {
            guard let begin = start else { return }
            start = nil
            let key = text[begin..<end].lowercased().folding(options: .diacriticInsensitive, locale: Locale(identifier: "fr_FR"))
            if !TranscriptEquivalence.fillers.contains(key) { result.append(Word(range: begin..<end, key: key)) }
        }
        while index < text.endIndex {
            let character = text[index]
            if character.isLetter || character.isNumber {
                if start == nil { start = index }
            } else {
                close(index)
            }
            index = text.index(after: index)
        }
        close(text.endIndex)
        return result
    }

    /// Écarts entre les deux écoutes, alignées sur leur plus longue sous-suite commune.
    static func blocks(_ stream: [Word], _ file: [Word]) -> [Block]? {
        let a = stream.map(\.key), b = file.map(\.key)
        guard !a.isEmpty, !b.isEmpty, a.count <= maxWords, b.count <= maxWords else { return nil }
        var table = Array(repeating: Array(repeating: 0, count: b.count + 1), count: a.count + 1)
        for i in stride(from: a.count - 1, through: 0, by: -1) {
            for j in stride(from: b.count - 1, through: 0, by: -1) {
                table[i][j] = a[i] == b[j] ? table[i + 1][j + 1] + 1 : max(table[i + 1][j], table[i][j + 1])
            }
        }
        var blocks: [Block] = []
        var i = 0, j = 0, gapA = 0, gapB = 0
        func flush() -> Bool {
            defer { gapA = i; gapB = j }
            guard gapA < i || gapB < j else { return true }
            let removed = i - gapA, added = j - gapB
            guard removed <= maxWordsPerSide, added <= maxWordsPerSide else { return false }
            if removed == 0 || added == 0 {
                // Mot ajouté ou retiré : seulement entre deux mots communs. Au bord, c'est un flux tronqué (« DDR »
                // contre « DDR4 ce bâtard ») ou une fin entendue d'un seul côté : correction complète.
                guard gapA > 0, gapB > 0, i < a.count, j < b.count else { return false }
            } else {
                // Un écart de taille dit un flux tronqué plutôt qu'un mot mal entendu.
                guard abs(removed - added) <= 1 else { return false }
            }
            blocks.append(Block(stream: gapA..<i, file: gapB..<j))
            return blocks.count <= maxBlocks
        }
        while i < a.count, j < b.count {
            if a[i] == b[j] {
                guard flush() else { return nil }
                i += 1; j += 1
                gapA = i; gapB = j
            } else if table[i + 1][j] >= table[i][j + 1] {
                i += 1
            } else {
                j += 1
            }
        }
        i = a.count; j = b.count
        guard flush(), !blocks.isEmpty else { return nil }
        return blocks
    }

    /// Petits mots qui changent le sens sans se confondre à l'oreille : pronoms, articles et déterminants.
    static let functionWords: Set<String> = [
        "le", "la", "les", "lui", "leur", "leurs", "un", "une", "des", "du", "il", "elle", "ils", "elles", "on", "ce", "cet",
        "cette", "ces", "son", "sa", "ses", "mon", "ma", "mes", "ton", "ta", "tes", "y", "en", "me", "te", "se", "nous", "vous",
        "he", "she", "it", "they", "him", "her", "them", "his", "its", "their",
    ]

    /// Là où les deux écoutes diffèrent d'un seul petit mot (« envoie-le » dans la Transcription, « envoie-lui » dans
    /// l'autre écoute), le texte garde l'un des deux, jamais un troisième que personne n'a entendu. Le 28 octobre 2026,
    /// la correction a « accordé » le mot de la Transcription avec un nom féminin de la phrase et écrit « envoie-la » ; la consigne,
    /// même explicite, ne l'en empêchait pas. En le changeant, elle l'a écarté : le mot de l'autre écoute prend sa place.
    /// La correction peut aussi fusionner les deux (« envoie-la-lui ») : seul le mot entendu reste. Seulement à un
    /// endroit sûr : mêmes voisins que dans la Transcription, une seule place possible, pas d'élision.
    public static func keepHeardWord(corrected: String, transcript: String, alternative: String) -> String {
        let file = words(in: transcript), stream = words(in: alternative), written = words(in: corrected)
        guard let blocks = blocks(stream, file) else { return corrected }
        var replacements: [(range: Range<String.Index>, text: String)] = []
        for block in blocks where block.stream.count == 1 && block.file.count == 1 {
            let saidLive = stream[block.stream.lowerBound], saidFile = file[block.file.lowerBound]
            guard functionWords.contains(saidLive.key), functionWords.contains(saidFile.key),
                  !endsInElision(block.stream, of: stream, in: alternative),
                  !endsInElision(block.file, of: file, in: transcript) else { continue }
            let before = block.file.lowerBound > 0 ? file[block.file.lowerBound - 1].key : nil
            let after = block.file.upperBound < file.count ? file[block.file.upperBound].key : nil
            // Place des petits mots écrits entre les mêmes voisins : un ou deux mots (« envoie-la-lui » fusionne les deux
            // écoutes en ajoutant « la », que personne n'a dit).
            var regions: [Range<Int>] = []
            for start in written.indices where before.map({ start > 0 && written[start - 1].key == $0 }) ?? (start == 0) {
                for end in (start + 1)...min(start + 2, written.count)
                where after.map({ end < written.count && written[end].key == $0 }) ?? (end == written.count) {
                    regions.append(start..<end)
                }
            }
            guard regions.count == 1, let region = regions.first else { continue }
            let keys = written[region].map(\.key)
            guard keys.allSatisfy(functionWords.contains), keys != [saidLive.key], keys != [saidFile.key],
                  !endsInElision(region, of: written, in: corrected) else { continue }
            let hasLive = keys.contains(saidLive.key), hasFile = keys.contains(saidFile.key)
            guard !(hasLive && hasFile) else { continue }
            // Le mot entendu déjà présent reste seul ; sinon celui de l'autre écoute, que la correction n'a pas écarté.
            let kept = hasFile ? String(transcript[saidFile.range]) : String(alternative[saidLive.range])
            let span = written[region.lowerBound].range.lowerBound..<written[region.upperBound - 1].range.upperBound
            replacements.append((span, matchCase(kept, like: String(corrected[written[region.lowerBound].range]))))
        }
        var result = corrected
        for replacement in replacements.sorted(by: { $0.range.lowerBound > $1.range.lowerBound }) {
            result.replaceSubrange(replacement.range, with: replacement.text)
        }
        return result
    }

    /// Vrai si le dernier mot est suivi d'une apostrophe : le début d'une élision (« t » de « t'as »).
    static func endsInElision(_ range: Range<Int>, of words: [Word], in text: String) -> Bool {
        guard !range.isEmpty else { return false }
        let end = words[range.upperBound - 1].range.upperBound
        return end < text.endIndex && "'’".contains(text[end])
    }

    /// Majuscule initiale de la correction gardée ; un mot à capitales internes (« GitHub ») reste tel quel.
    static func matchCase(_ replacement: String, like original: String) -> String {
        guard let first = replacement.first, let target = original.first, first.isLetter, target.isLetter else { return replacement }
        let rest = replacement.dropFirst().prefix { $0.isLetter }
        guard rest.allSatisfy({ !$0.isUppercase }) else { return replacement }
        return (target.isUppercase ? first.uppercased() : first.lowercased()) + replacement.dropFirst()
    }
}
