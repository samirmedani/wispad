import Foundation

/// Combien de temps la dictée reste au presse-papiers après ⌘V, avant de rendre ce que l'utilisateur avait copié.
/// Une lecture ne prouve pas que l'app visée a collé : un presse-papiers partagé (machine virtuelle, bureau à distance)
/// lit aussi, et souvent avant elle. Rendu trop tôt, l'ancien contenu se collait à la place de la dictée.
public struct ClipboardHold: Equatable, Sendable {
    /// Ce que le champ montre depuis ⌘V.
    public enum Field: Equatable, Sendable { case unreadable, unchanged, changed }

    /// Jamais lue : une app occupée (page web chargée, Electron) peut encore la demander.
    public var unread = 1.5
    /// Lue, champ illisible : rien ne dit quelle app l'a lue.
    public var unreadable = 1.0
    /// Lue, champ encore identique : l'app visée n'a peut-être pas commencé.
    public var unchanged = 2.5
    /// Lue, et le champ a changé : le temps des lectures groupées (texte, puis autres formats demandés).
    public var grace = 0.15
    /// ⌘V que l'app n'a pas pris : il peut encore passer, et ne doit alors rien trouver à coller.
    public var late = 3.0

    public init() {}

    /// Secondes pendant lesquelles garder encore la dictée, 0 quand le presse-papiers peut être rendu.
    /// `elapsed` : depuis ⌘V. `sinceRead` : depuis sa première lecture, nil sans lecture.
    public func remaining(elapsed: Double, sinceRead: Double?, field: Field) -> Double {
        guard let sinceRead else { return max(0, unread - elapsed) }
        let grouped = grace - sinceRead
        switch field {
        case .changed: return max(0, grouped)
        case .unchanged: return max(0, grouped, unchanged - elapsed)
        case .unreadable: return max(0, grouped, unreadable - elapsed)
        }
    }
}
