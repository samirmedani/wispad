import Foundation

/// Voie à écouter quand un micro en livre plusieurs (interface audio, capsules séparées du micro intégré quand une
/// autre app active le traitement de la voix) : la plus forte, sans jamais les additionner. Une addition divisait le
/// niveau par le nombre de voies, ou rendait des zéros parfaits sur des voies discrètes.
///
/// Une autre voie ne prend la place que si elle domine nettement et durablement : un claquement près d'une entrée
/// libre ne fait pas changer de micro en pleine phrase.
public struct ChannelPicker: Equatable, Sendable {
    /// Écart d'énergie exigé pour changer de voie (6 dB).
    static let margin: Float = 4
    /// Durée pendant laquelle l'autre voie doit dominer ; bien moins si la voie écoutée ne livre plus que des zéros.
    static let patience = 0.6
    static let patienceWhenDead = 0.1
    /// Énergie moyenne sous laquelle une voie est tenue pour muette (environ -80 dBFS).
    static let silence: Float = 1e-8

    public private(set) var channel = 0
    private var levels: [Float] = []
    private var challenger: (index: Int, seconds: Double)?

    public init() {}

    public static func == (lhs: ChannelPicker, rhs: ChannelPicker) -> Bool {
        lhs.channel == rhs.channel && lhs.levels == rhs.levels
            && lhs.challenger?.index == rhs.challenger?.index && lhs.challenger?.seconds == rhs.challenger?.seconds
    }

    /// Énergie moyenne de chaque voie dans ce paquet, et sa durée. Rend la voie à écouter.
    @discardableResult
    public mutating func note(energies: [Float], seconds: Double) -> Int {
        guard energies.count > 1 else {
            channel = 0
            levels = energies
            challenger = nil
            return 0
        }
        let started = levels.count == energies.count && levels.contains { $0 > Self.silence }
        guard started else {
            // Premier paquet qui porte du son : la voie la plus forte, tout de suite.
            levels = energies
            challenger = nil
            channel = Self.loudest(energies, preferring: min(channel, energies.count - 1))
            return channel
        }
        let keep = Float(exp(-seconds / 0.3))
        for index in energies.indices {
            levels[index] = levels[index] * keep + energies[index] * (1 - keep)
        }
        let best = Self.loudest(levels, preferring: channel)
        guard best != channel, levels[best] > max(levels[channel], Self.silence) * Self.margin else {
            challenger = nil
            return channel
        }
        let held = (challenger?.index == best ? challenger?.seconds ?? 0 : 0) + seconds
        guard held >= (energies[channel] > 0 ? Self.patience : Self.patienceWhenDead) else {
            challenger = (best, held)
            return channel
        }
        channel = best
        challenger = nil
        return channel
    }

    /// À égalité, la voie déjà écoutée.
    private static func loudest(_ levels: [Float], preferring current: Int) -> Int {
        var best = current
        for index in levels.indices where levels[index] > levels[best] * 1.0001 { best = index }
        return best
    }
}
