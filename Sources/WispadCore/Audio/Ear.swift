import Foundation

/// Voix, son faible ou silence, d'après le seul niveau du micro : jamais les échantillons ni les mots.
///
/// Aucun seuil fixe ne vaut à la fois pour une voix posée, un chuchotement et un micro réglé très bas. Tout se juge donc par
/// rapport à la voix de la personne, au bruit de la pièce et au son le plus fort des derniers instants. Dans le doute, un son
/// faible : il peut être la fin d'un mot.
public struct Ear: Equatable, Sendable {
    public enum Sound: Equatable, Sendable { case silence, murmur, voice }

    /// Le plancher suit la voix, 30 dB plus bas : une voix normale laisse de côté le souffle de la pièce, un chuchotement ou
    /// un micro réglé très bas (-70 dBFS) s'entend quand même.
    private static let floors = 0.000_05...0.001
    private static let underVoice = 0.03
    /// Au-dessus de ce niveau (-30 dBFS), quelqu'un parle, quel que soit le bruit.
    private static let surelyVoice = 0.03
    /// Le bruit de la pièce se lit dans les creux des dernières secondes : la parole retombe entre deux syllabes, un
    /// ventilateur jamais.
    private static let slice = 0.5
    private static let slices = 16

    /// Part du son le plus fort des derniers instants à partir de laquelle un son est de la voix.
    private let voiceShare: Double
    private let peakMemory: Double

    private var lows: [Double] = []
    private var sliceLength = 0.0
    private var peak = 0.0
    /// Niveau de la voix depuis le début : monte en une demi-seconde, un clic de touche ne compte donc pas, et s'oublie
    /// lentement.
    private var voice = 0.0
    /// Bruit de la pièce tel qu'on le croyait pendant que la personne parlait.
    private var roomUnderVoice: Double?

    private var room: Double { lows.min() ?? 0 }
    private var floor: Double { min(Self.floors.upperBound, max(Self.floors.lowerBound, voice * Self.underVoice)) }

    /// - Parameters:
    ///   - voiceShare: basse, elle garde les fins de mots ; haute, elle voit plus tôt que la voix s'arrête.
    ///   - peakMemory: secondes pendant lesquelles compte le son le plus fort.
    public init(voiceShare: Double = 0.08, peakMemory: Double = 1.5) {
        self.voiceShare = voiceShare
        self.peakMemory = peakMemory
    }

    /// Voit vite que la voix s'arrête : ce qui reste d'un mot qui s'éteint compte déjà comme du silence.
    static let quickToClose = Ear(voiceShare: 0.2, peakMemory: 0.8)

    /// Un paquet du micro : son niveau (`LevelMeter`) et le temps écoulé depuis le précédent.
    public mutating func hear(_ level: Double, seconds: Double) -> Sound {
        let rms = level.isFinite ? level : 0
        peak = max(rms, peak * exp(-seconds / peakMemory))
        voice += (rms - voice) * (1 - exp(-seconds / (rms > voice ? 0.5 : 15)))
        // Un micro coupé ou qui s'ouvre envoie des zéros : ce n'est pas le bruit de la pièce.
        if rms > 1e-5 {
            if lows.isEmpty || sliceLength >= Self.slice {
                lows.append(rms)
                if lows.count > Self.slices { lows.removeFirst() }
                sliceLength = 0
            }
            lows[lows.count - 1] = min(lows[lows.count - 1], rms)
            sliceLength += seconds
        }
        let room = room
        if rms >= max(floor * 1.5, min(room * 2.5, Self.surelyVoice), peak * voiceShare) {
            roomUnderVoice = room
            return .voice
        }
        return rms >= max(floor, min(room * 1.6, Self.surelyVoice), peak * 0.02) ? .murmur : .silence
    }

    /// Ce niveau, entendu depuis peu, peut-il être de la parole ? Oui s'il dépasse le bruit de la pièce. Sans pause pour
    /// connaître ce bruit (`quiet`), oui aussi s'il est plus bas que tout ce qu'on entendait sous la voix.
    public func mayBeSpeech(_ rms: Double, over quiet: Double?) -> Bool {
        guard rms >= floor else { return false }
        if let quiet { return rms >= min(quiet * 1.6, Self.surelyVoice) }
        return rms >= min(room * 1.6, Self.surelyVoice) || rms < (roomUnderVoice ?? 0) * 0.7
    }
}

/// Niveau d'un paquet (RMS, de 0 à 1) sans ses grondements : une ventilation, une table qu'on heurte ou un micro au signal
/// décalé masqueraient une voix basse.
public struct LevelMeter: Equatable, Sendable {
    /// Passe-haut du premier ordre à 120 Hz, pour un son à 16 kHz.
    private static let hold = 0.954

    private var input: Double?
    private var output = 0.0

    public init() {}

    /// Les paquets d'une même écoute se suivent : le filtre continue d'un paquet à l'autre.
    public mutating func rms(_ samples: UnsafeBufferPointer<Int16>) -> Double {
        guard !samples.isEmpty else { return 0 }
        var before = input ?? Double(samples[0]), after = output, sum = 0.0
        for sample in samples {
            let value = Double(sample)
            after = value - before + Self.hold * after
            before = value
            sum += after * after
        }
        (input, output) = (before, after)
        return (sum / Double(samples.count)).squareRoot() / 32_768
    }
}
