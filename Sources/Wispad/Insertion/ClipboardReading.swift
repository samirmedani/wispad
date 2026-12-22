import AppKit
import ApplicationServices
import WispadCore
import os

/// Ce que l'utilisateur avait copié. En mémoire seulement : jamais enregistré ni journalisé.
struct ClipboardContents: Sendable {
    struct Format: Sendable {
        let type: String
        let data: Data
    }
    /// Un élément par objet copié. Ses formats gardent l'ordre de l'app : le plus riche d'abord.
    var items: [[Format]] = []
    /// Formats que l'app n'a pas donnés, ou pas à temps.
    var missing = 0
}

/// Une lecture du presse-papiers hors du fil principal. `NSPasteboard` n'accepte pas deux fils à la fois : un fil qui
/// lit pendant que le fil principal écrit fait planter l'app (reproduit le 22 décembre 2026). Les types se listent donc
/// sur le fil principal, et chaque donnée se lit avec l'interface C de macOS, sur une référence propre à la lecture.
final class ClipboardReading: @unchecked Sendable {
    /// Ouvre le presse-papiers de ce nom sur le fil de lecture ; rend de quoi lire un format (élément, type).
    typealias Open = @Sendable (String) -> (Int, String) -> Data?

    /// Version du presse-papiers (`changeCount`) dont les types ont été listés.
    let version: Int
    private let started = Date()
    private let types: [[String]]
    private let done = AsyncResult<Void>()
    private let state: OSAllocatedUnfairLock<State>

    private struct State {
        var data: [[String: Data]]
        var abandoned = false
    }

    @MainActor init(_ pasteboard: NSPasteboard, open: @escaping Open) {
        _ = Self.ready
        version = pasteboard.changeCount
        let types = (pasteboard.pasteboardItems ?? []).map { $0.types.map(\.rawValue) }
        self.types = types
        state = OSAllocatedUnfairLock(initialState: State(data: Array(repeating: [:], count: types.count)))
        guard types.contains(where: { !$0.isEmpty }) else { done.resolve(.success(())); return }
        let name = pasteboard.name.rawValue
        Task.detached(priority: .userInitiated) { [self] in
            await BlockingQueue.run(label: "wispad.presse-papiers") { self.read(open(name)) }
            done.resolve(.success(()))
        }
    }

    /// Le contenu lu `seconds` au plus après le début de la lecture. Une app qui fournit ses formats à la demande peut
    /// répondre en plusieurs secondes, ou jamais : ce qui est déjà lu suffit alors.
    func contents(within seconds: Double) async -> ClipboardContents {
        let done = done
        let left = seconds - Date().timeIntervalSince(started)
        if left > 0 {
            _ = await DictationCoordinator.value(of: Task { try? await done.value() }, within: left)
        }
        let data = state.withLock { $0.data }
        var contents = ClipboardContents()
        for (index, list) in types.enumerated() {
            let formats = list.compactMap { type in data[index][type].map { ClipboardContents.Format(type: type, data: $0) } }
            contents.missing += list.count - formats.count
            if !formats.isEmpty { contents.items.append(formats) }
        }
        return contents
    }

    /// Plus personne n'attend cette lecture : elle s'arrête au prochain format, sans insister auprès d'une app figée.
    func abandon() { state.withLock { $0.abandoned = true } }

    private func read(_ format: (Int, String) -> Data?) {
        let all = types.enumerated().flatMap { index, list in list.map { (index: index, type: $0) } }
        // Le texte et les fichiers d'abord : si l'app est lente, c'est ce qui manquerait le plus.
        let first: Set<String> = [NSPasteboard.PasteboardType.string.rawValue, NSPasteboard.PasteboardType.fileURL.rawValue]
        for (index, type) in all.filter({ first.contains($0.type) }) + all.filter({ !first.contains($0.type) }) {
            guard !state.withLock({ $0.abandoned }) else { return }
            guard let data = format(index, type) else { continue }
            state.withLock { $0.data[index][type] = data }
        }
    }

    static let system: Open = { name in
        var reference: Pasteboard?
        guard PasteboardCreate(name as CFString, &reference) == noErr, let reference else { return { _, _ in nil } }
        PasteboardSynchronize(reference)
        return { index, type in
            var item: PasteboardItemID?
            var data: CFData?
            guard PasteboardGetItemIdentifier(reference, index + 1, &item) == noErr, let item,
                  PasteboardCopyItemFlavorData(reference, item, type as CFString, &data) == noErr else { return nil }
            return data as Data?
        }
    }

    /// Tout premier appel à cette interface, sur le fil principal : deux premiers appels simultanés font planter macOS
    /// (reproduit le 22 décembre 2026). Un presse-papiers sans nom, propre à Wispad.
    @MainActor static let ready: Void = {
        var reference: Pasteboard?
        guard PasteboardCreate(nil, &reference) == noErr, let reference,
              let item = PasteboardItemID(bitPattern: 1) else { return }
        PasteboardClear(reference)
        PasteboardPutItemFlavor(reference, item, "public.utf8-plain-text" as CFString, Data("-".utf8) as CFData, [])
        var flavors: CFArray?
        PasteboardCopyItemFlavors(reference, item, &flavors)
    }()
}
