import AppKit
import WispadCore
import os

/// Garde ce que l'utilisateur avait copié pendant qu'une dictée occupe le presse-papiers, puis le lui rend. La lecture
/// se fait pendant la dictée, hors du fil principal, et 150 ms au plus : juste avant de coller, une app lente qui
/// fournit ses formats à la demande arrêtait tout Wispad, et une app figée le bloquait deux minutes.
@MainActor
final class ClipboardKeeper {
    static let general = ClipboardKeeper(.general)
    private static let log = Logger.wispad("insertion")
    static let readLimit = 0.15
    /// Sans dictée depuis ce temps, le contenu lu est oublié : une capture d'écran pèse des dizaines de mégaoctets.
    private static let memory = 60.0

    let pasteboard: NSPasteboard
    private let open: ClipboardReading.Open
    private var reading: ClipboardReading?
    /// Contenu de l'utilisateur, et la version du presse-papiers où Wispad l'a constaté, ou remplacé par le sien.
    private var known: (version: Int, contents: ClipboardContents)?
    /// La dictée, ou rien, occupe la place de ce contenu.
    private var away = false
    private var later: Task<Void, Never>?
    private var forgetting: Task<Void, Never>?

    /// `open` : la lecture des données, remplacée dans les tests.
    init(_ pasteboard: NSPasteboard, open: @escaping ClipboardReading.Open = ClipboardReading.system) {
        self.pasteboard = pasteboard
        self.open = open
    }

    /// Lit d'avance ce que l'utilisateur a copié. Sans effet tant que rien n'a changé.
    func prepare() {
        forgetLater()
        let version = pasteboard.changeCount
        guard known?.version != version, reading?.version != version else { return }
        known = nil
        away = false
        reading?.abandon()
        reading = ClipboardReading(pasteboard, open: open)
    }

    /// Attend cette lecture, 150 ms au plus depuis son début.
    func save() async {
        // Une copie faite pendant la lecture est relue une fois ; ensuite on colle quand même.
        for attempt in 1...2 {
            prepare()
            guard let reading else { return }
            let contents = await reading.contents(within: Self.readLimit)
            let version = pasteboard.changeCount
            guard version == reading.version || attempt == 2 else { continue }
            if contents.missing > 0 {
                Self.log.notice("presse-papiers : \(contents.missing, privacy: .public) format(s) non sauvegardé(s), app muette ou lente")
            }
            reading.abandon()
            self.reading = nil
            known = (version, contents)
            return
        }
    }

    /// Pose la dictée à la place de ce contenu. Nil si macOS refuse l'écriture.
    func lend(_ text: String) -> PasteboardTransaction? {
        later?.cancel()
        let contents = known?.version == pasteboard.changeCount ? known?.contents : nil
        let provider = DictationProvider(text: text)
        let item = NSPasteboardItem()
        // Sur ce Mac seulement : le presse-papiers universel la lirait avant l'app visée.
        pasteboard.prepareForNewContents(with: .currentHostOnly)
        let written = item.setDataProvider(provider, forTypes: [.string])
            && item.setData(Data(), forType: PasteboardTransaction.transientType)
            && pasteboard.writeObjects([item])
        away = true
        known = (pasteboard.changeCount, contents ?? ClipboardContents())
        guard written else { giveBack(); return nil }
        return PasteboardTransaction(keeper: self, provider: provider)
    }

    /// Rend ce que l'utilisateur avait copié, sauf s'il a copié autre chose depuis.
    func giveBack() {
        later?.cancel()
        later = nil
        guard away, let known, known.version == pasteboard.changeCount else { return }
        away = false
        pasteboard.clearContents()
        let items = known.contents.items.map { formats in
            let item = NSPasteboardItem()
            for format in formats { item.setData(format.data, forType: NSPasteboard.PasteboardType(format.type)) }
            return item
        }
        if !items.isEmpty { pasteboard.writeObjects(items) }
        self.known = (pasteboard.changeCount, known.contents)
        forgetLater()
    }

    /// Retire la dictée, et ne rend ce contenu que plus tard. La dictée suivante le reprend sans attendre.
    func empty(for seconds: Double) {
        guard seconds > 0 else { giveBack(); return }
        guard away, let known, known.version == pasteboard.changeCount else { return }
        pasteboard.clearContents()
        self.known = (pasteboard.changeCount, known.contents)
        later = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            if !Task.isCancelled { self?.giveBack() }
        }
    }

    private func forgetLater() {
        forgetting?.cancel()
        forgetting = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(Self.memory * 1_000_000_000))
            guard let self, !Task.isCancelled, !self.away else { return }
            self.known = nil
            self.reading?.abandon()
            self.reading = nil
        }
    }
}

extension NSPasteboard {
    /// Un texte, à la place de ce qui était copié.
    func replace(with text: String) {
        clearContents()
        setString(text, forType: .string)
    }
}
