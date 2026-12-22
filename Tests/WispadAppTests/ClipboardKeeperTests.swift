import AppKit
import Testing
import os
@testable import WispadApp
@testable import WispadCore

/// Ce que l'utilisateur avait copié, lu pendant la dictée puis rendu. Presse-papiers privés : jamais le vrai.
@MainActor
struct ClipboardKeeperTests {
    private func privateBoard() -> NSPasteboard {
        NSPasteboard(name: .init("wispad-presse-papiers-" + UUID().uuidString))
    }

    private func item(_ formats: [(String, Data)]) -> NSPasteboardItem {
        let item = NSPasteboardItem()
        for (type, data) in formats { item.setData(data, forType: .init(type)) }
        return item
    }

    private func contents(_ board: NSPasteboard) -> [[String: Data]] {
        (board.pasteboardItems ?? []).map { item in
            Dictionary(uniqueKeysWithValues: item.types.compactMap { type in item.data(forType: type).map { (type.rawValue, $0) } })
        }
    }

    /// Tous les formats de tous les objets reviennent, dans le même ordre : le premier est celui que les apps préfèrent.
    @Test func everyFormatComesBackInTheSameOrder() async throws {
        let board = privateBoard()
        defer { board.releaseGlobally() }
        board.clearContents()
        board.writeObjects([
            item([("public.html", Data("<b>Lien</b>".utf8)), ("public.utf8-plain-text", Data("Lien".utf8)),
                  ("com.example.fictif.format", Data([0, 1, 2, 255]))]),
            item([("public.png", Data(repeating: 7, count: 1_500_000)), ("org.nspasteboard.ConcealedType", Data())]),
        ])
        let before = contents(board)
        let order = board.pasteboardItems?.map { $0.types.map(\.rawValue) }
        let keeper = ClipboardKeeper(board)
        await keeper.save()
        let paste = try #require(keeper.lend("Dictée."))
        #expect(board.string(forType: .string) == "Dictée.")
        // Marquée temporaire : les gestionnaires de presse-papiers ne la gardent pas dans leur historique.
        #expect(board.types?.contains(PasteboardTransaction.transientType) == true)
        paste.restoreIfUnchanged()
        #expect(contents(board) == before)
        #expect(board.pasteboardItems?.map { $0.types.map(\.rawValue) } == order)
    }

    /// App figée sur un format fourni à la demande : ni le collage ni le fil principal ne l'attendent, et le texte,
    /// lu en premier, revient quand même.
    @Test func aFrozenAppOnlyLosesTheFormatItKeeps() async throws {
        let board = privateBoard()
        defer { board.releaseGlobally() }
        board.clearContents()
        board.writeObjects([item([("com.example.fictif.promesse", Data("jamais rendu".utf8)),
                                  ("public.utf8-plain-text", Data("copie de l'utilisateur".utf8))])])
        let frozen = DispatchSemaphore(value: 0)
        defer { frozen.signal() }
        let keeper = ClipboardKeeper(board) { name in
            let read = ClipboardReading.system(name)
            return { index, type in
                if type == "com.example.fictif.promesse" { frozen.wait(); return nil }
                #expect(!Thread.isMainThread)
                return read(index, type)
            }
        }
        // Rend la main alors que l'app ne répond toujours pas : le sémaphore n'est levé qu'à la fin du test.
        await keeper.save()
        let paste = try #require(keeper.lend("Texte dicté."))
        #expect(board.string(forType: .string) == "Texte dicté.")
        paste.restoreIfUnchanged()
        #expect(board.string(forType: .string) == "copie de l'utilisateur")
    }

    /// Lu une fois pendant la dictée, puis réutilisé tant que l'utilisateur n'a rien copié d'autre.
    @Test func theReadingMadeDuringTheDictationIsReused() async throws {
        let board = privateBoard()
        defer { board.releaseGlobally() }
        board.clearContents()
        board.setString("Premier lien", forType: .string)
        let readings = OSAllocatedUnfairLock(initialState: 0)
        let keeper = ClipboardKeeper(board) { name in
            readings.withLock { $0 += 1 }
            return ClipboardReading.system(name)
        }
        keeper.prepare()
        keeper.prepare()
        await keeper.save()
        #expect(readings.withLock { $0 } == 1)
        // Copie faite avant la fin de la dictée : c'est elle qui revient.
        board.clearContents()
        board.setString("Second lien", forType: .string)
        await keeper.save()
        #expect(readings.withLock { $0 } == 2)
        try #require(keeper.lend("Dictée.")).restoreIfUnchanged()
        #expect(board.string(forType: .string) == "Second lien")
        // Dictée enchaînée : Wispad vient de rendre ce contenu, il le connaît déjà.
        await keeper.save()
        #expect(readings.withLock { $0 } == 2)
        try #require(keeper.lend("Suite.")).restoreIfUnchanged()
        #expect(board.string(forType: .string) == "Second lien")
    }

    /// ⌘V ignoré : la dictée s'en va tout de suite, le contenu de l'utilisateur revient plus tard, ou à la fermeture de
    /// Wispad. La dictée suivante le reprend, sans jamais prendre le vide ou la dictée pour une copie.
    @Test func anIgnoredPasteLeavesNothingToPasteThenGivesTheCopyBack() async throws {
        let board = privateBoard()
        defer { board.releaseGlobally() }
        board.clearContents()
        board.setString("Lien copié", forType: .string)
        let keeper = ClipboardKeeper(board)
        await keeper.save()
        let ignored = try #require(keeper.lend("Dictée."))
        ignored.withdraw(for: 60)
        #expect(ignored.wasIgnored)
        #expect(board.pasteboardItems?.isEmpty != false)
        await keeper.save()
        let next = try #require(keeper.lend("Suite."))
        #expect(board.string(forType: .string) == "Suite.")
        #expect(next.wasRead)
        next.withdraw(for: 60)
        #expect(!next.wasIgnored)
        keeper.giveBack()
        #expect(board.string(forType: .string) == "Lien copié")
    }

    /// Une copie faite pendant que la dictée occupe le presse-papiers reste, quel que soit le moment du retour.
    @Test func aNewCopyIsNeverErased() async throws {
        let board = privateBoard()
        defer { board.releaseGlobally() }
        board.clearContents()
        board.setString("Ancienne copie", forType: .string)
        let keeper = ClipboardKeeper(board)
        await keeper.save()
        let paste = try #require(keeper.lend("Dictée."))
        board.clearContents()
        board.setString("Nouvelle copie", forType: .string)
        paste.restoreIfUnchanged()
        paste.withdraw(for: 0)
        keeper.giveBack()
        #expect(board.string(forType: .string) == "Nouvelle copie")
        #expect(!paste.wasIgnored)
    }
}
