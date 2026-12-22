import Foundation

/// Quel modèle sert maintenant, lesquels télécharger, lesquels effacer : selon le choix de la personne et ce qui est déjà
/// sur le Mac.
public struct VoiceModelPlan: Equatable, Sendable {
    /// nil : aucun modèle n'est encore là.
    public var active: VoiceModel?
    /// Dans l'ordre. Une première installation reçoit d'abord le modèle rapide, pour dicter en moins d'une minute.
    public var downloads: [VoiceModel]
    /// Remplacés par un modèle qui a déjà tourné sur ce Mac.
    public var leftovers: [VoiceModel]

    /// Place à garder sur le disque pour que le modèle précis arrive de lui-même.
    static let roomyDisk: Int64 = 10_000_000_000

    /// - Parameters:
    ///   - choice: modèle choisi ; nil : le meilleur pour ce Mac.
    ///   - proven: modèle ouvert sans erreur depuis le lancement.
    ///   - urgent: rien d'autre ne permet de dicter en attendant. Sinon, seul le modèle voulu vient.
    public init(choice: VoiceModel?, ready: Set<VoiceModel>, proven: VoiceModel? = nil, urgent: Bool = true,
                memory: UInt64 = ProcessInfo.processInfo.physicalMemory, freeSpace: Int64? = nil) {
        var target = choice ?? .recommended(memory: memory)
        if choice == nil, !ready.contains(target), let freeSpace, freeSpace < target.bytes + Self.roomyDisk { target = .fast }
        active = ready.contains(target) ? target : VoiceModel.all.last { ready.contains($0) }
        downloads = ready.contains(target) ? [] : (urgent && ready.isEmpty && target != .fast ? [.fast, target] : [target])
        leftovers = proven == target ? VoiceModel.all.filter { ready.contains($0) && $0 != target } : []
    }
}
