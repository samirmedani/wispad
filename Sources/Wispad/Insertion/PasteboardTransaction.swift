import AppKit
import os

/// La dictée posée au presse-papiers le temps d'un collage. Une copie faite entre-temps par l'utilisateur ou par une
/// autre app n'est jamais effacée.
@MainActor
final class PasteboardTransaction {
    /// Marque reconnue par les gestionnaires de presse-papiers (nspasteboard.org) : contenu posé le temps d'un
    /// collage, à ne pas garder dans leur historique ni à lire d'avance.
    static let transientType = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")

    private let keeper: ClipboardKeeper
    /// Fournit la dictée à la demande, et note quand un programme la lit.
    private let provider: DictationProvider
    private let version: Int
    private var withdrawn = false

    init(keeper: ClipboardKeeper, provider: DictationProvider) {
        self.keeper = keeper
        self.provider = provider
        version = keeper.pasteboard.changeCount
    }

    var stillOwnsContents: Bool { keeper.pasteboard.changeCount == version }

    /// Première lecture de la dictée, par l'app visée ou par un autre programme.
    var readAt: Date? { provider.readAt }
    var wasRead: Bool { readAt != nil }
    /// Personne n'a lu la dictée, et elle n'est plus là : ce ⌘V n'a rien collé et ne collera plus rien.
    var wasIgnored: Bool { withdrawn && !wasRead }

    func restoreIfUnchanged() {
        if stillOwnsContents { keeper.giveBack() }
    }

    /// L'app n'a pas pris ce ⌘V. Il peut encore attendre dans une page figée : la dictée s'en va, et ce que
    /// l'utilisateur avait copié ne revient qu'après `seconds`. Sinon l'un ou l'autre se collerait en retard.
    func withdraw(for seconds: Double) {
        guard stillOwnsContents else { return }
        withdrawn = true
        keeper.empty(for: seconds)
    }
}

/// Texte d'une dictée fourni à la demande : AppKit l'appelle quand un programme lit le presse-papiers.
final class DictationProvider: NSObject, NSPasteboardItemDataProvider, @unchecked Sendable {
    private let text: String
    private let firstRead = OSAllocatedUnfairLock<Date?>(initialState: nil)

    init(text: String) { self.text = text }

    var readAt: Date? { firstRead.withLock { $0 } }

    func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem, provideDataForType type: NSPasteboard.PasteboardType) {
        firstRead.withLock { $0 = $0 ?? Date() }
        item.setString(text, forType: type)
    }
}
