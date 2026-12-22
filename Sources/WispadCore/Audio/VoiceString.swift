import Foundation

/// La corde de la bulle : la voix la secoue par la gauche et l'onde court jusqu'au curseur.
///
/// Un son grave et ample dessine une grande vague, un « s » une ride serrée, un silence une ligne droite. Purement
/// visuel : seuls les niveaux par bande y entrent, jamais le son.
public struct VoiceString: Sendable {
    public struct Point: Equatable, Sendable {
        /// Écart à la ligne de repos, de −1 à 1.
        public var offset: Double
        /// Force de la voix à cet endroit, de 0 à 1 : le trait enfle avec elle.
        public var swell: Double
        public static let rest = Point(offset: 0, swell: 0)

        public init(offset: Double, swell: Double) {
            self.offset = offset
            self.swell = swell
        }
    }

    /// Durée gardée, plus longue que la course de l'onde dans la bulle.
    public static let memory = 1.2
    static let step = 1.0 / 120
    private static let count = Int((memory / step).rounded())

    private var points = [Point](repeating: .rest, count: Self.count)
    private var head = 0
    private var owed = 0.0
    private var level = 0.0
    private var pace = 7.0
    private var phase = 0.0

    public init() {}

    /// Fait avancer la corde. `bands` : niveaux 0…1, du grave à l'aigu ; vide : silence.
    public mutating func advance(by elapsed: Double, bands: [Float]) {
        let target = Self.strength(of: bands)
        let wanted = 6.5 + 13 * Self.brightness(of: bands)
        owed = min(owed + max(0, elapsed), Self.memory)
        while owed >= Self.step {
            owed -= Self.step
            // Montée vive (une syllabe se voit aussitôt), retombée souple.
            level += (target - level) * (1 - exp(-Self.step / (target > level ? 0.022 : 0.11)))
            if level < 0.004, target == 0 { level = 0 }
            pace += (wanted - pace) * (1 - exp(-Self.step / 0.05))
            phase = (phase + pace * Self.step).truncatingRemainder(dividingBy: 1)
            head = (head + 1) % Self.count
            points[head] = Point(offset: level * sin(2 * .pi * phase), swell: level)
        }
    }

    /// Ce que la corde montre là où l'onde est passée il y a `age` secondes.
    public func point(age: Double) -> Point {
        let position = max(0, age) / Self.step
        guard position < Double(Self.count - 1) else { return .rest }
        let index = Int(position), part = position - Double(index)
        let near = points[(head - index + Self.count) % Self.count]
        let far = points[(head - index - 1 + Self.count) % Self.count]
        return Point(offset: near.offset + (far.offset - near.offset) * part, swell: near.swell + (far.swell - near.swell) * part)
    }

    /// Plus aucune onde nulle part : rien à redessiner.
    public var isStill: Bool { level == 0 && points.allSatisfy { $0.swell == 0 } }

    /// Force d'ensemble : la bande la plus forte compte le plus, les autres l'épaississent. Un bruit de fond reste plat.
    static func strength(of bands: [Float]) -> Double {
        guard let peak = bands.max(), peak > 0 else { return 0 }
        let mean = bands.reduce(0, +) / Float(bands.count)
        let raw = Double(0.7 * peak + 0.3 * mean)
        return min(1, max(0, (raw - 0.06) / 0.8))
    }

    /// 0 : tout est dans les graves (voyelle) ; 1 : tout est dans les aigus (« s », « ch »).
    static func brightness(of bands: [Float]) -> Double {
        let total = bands.reduce(0, +)
        guard total > 0.01, bands.count > 1 else { return 0 }
        let weighted = bands.enumerated().reduce(Float(0)) { $0 + Float($1.offset) * $1.element }
        return min(1, max(0, (Double(weighted / total) / Double(bands.count - 1) - 0.3) / 0.6))
    }
}
