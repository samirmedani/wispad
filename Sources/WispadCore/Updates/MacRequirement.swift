import Foundation

/// Version de macOS, telle que l'écrit `LSMinimumSystemVersion` (« 14.0 ») : un à trois nombres.
public struct MacOSVersion: Comparable, Hashable, Sendable, CustomStringConvertible {
    public let major: Int
    public let minor: Int
    public let patch: Int

    public init(major: Int, minor: Int = 0, patch: Int = 0) {
        self.major = major
        self.minor = minor
        self.patch = patch
    }

    public init(_ version: OperatingSystemVersion) {
        self.init(major: version.majorVersion, minor: version.minorVersion, patch: version.patchVersion)
    }

    public init?(_ text: String) {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        let numbers = parts.compactMap { part in
            part.allSatisfy { $0.isASCII && $0.isNumber } ? Int(part) : nil
        }
        guard (1...3).contains(parts.count), numbers.count == parts.count else { return nil }
        self.init(major: numbers[0], minor: numbers.count > 1 ? numbers[1] : 0, patch: numbers.count > 2 ? numbers[2] : 0)
    }

    /// Comme on la dit : « 15 », « 15.2 », « 15.2.1 », sans zéro à la fin.
    public var description: String {
        if patch > 0 { return "\(major).\(minor).\(patch)" }
        return minor > 0 ? "\(major).\(minor)" : String(major)
    }

    public static func < (lhs: MacOSVersion, rhs: MacOSVersion) -> Bool {
        (lhs.major, lhs.minor, lhs.patch) < (rhs.major, rhs.minor, rhs.patch)
    }
}

/// Processeur d'un Mac, sous le nom que lui donne `lipo -archs`.
public enum MacProcessor: String, CaseIterable, Sendable {
    case appleSilicon = "arm64"
    case intel = "x86_64"
}

/// Ce qu'une version de Wispad demande au Mac. Rien d'annoncé : la version est proposée, et le contrôle se fait sur
/// l'app téléchargée, avant de la copier.
public struct MacRequirement: Equatable, Sendable {
    public var system: MacOSVersion?
    public var processors: Set<MacProcessor>

    public init(system: MacOSVersion? = nil, processors: Set<MacProcessor> = []) {
        self.system = system
        self.processors = processors
    }

    /// Étiquette que `scripts/release.sh` donne au disque sur GitHub : « Wispad.dmg (macOS 14.0 ou plus récent, arm64
    /// et x86_64) ». L'étiquette, pas les notes : les versions qui ne la connaissent pas ne la montrent nulle part.
    public init(label: String?) {
        let text = label ?? ""
        let named = text.range(of: #"macOS \d+(\.\d+){0,2}"#, options: .regularExpression)
        self.init(system: named.flatMap { MacOSVersion(String(text[$0].dropFirst("macOS ".count))) },
                  processors: Set(MacProcessor.allCases.filter { text.contains($0.rawValue) }))
    }
}

/// Ce qui empêche un Mac d'ouvrir une version.
public enum MacObstacle: Equatable, Sendable {
    /// macOS trop ancien : celui qu'il faut.
    case system(MacOSVersion)
    case processor
}

/// Mac qui fait tourner Wispad.
public struct HostMac: Equatable, Sendable {
    public var system: MacOSVersion
    public var processor: MacProcessor

    public init(system: MacOSVersion, processor: MacProcessor) {
        self.system = system
        self.processor = processor
    }

    /// Processeur lu dans le matériel : sous Rosetta, un processus se croit sur un Mac Intel.
    public static let current: HostMac = {
        var silicon: Int32 = 0
        var size = MemoryLayout<Int32>.size
        let known = sysctlbyname("hw.optional.arm64", &silicon, &size, nil, 0) == 0
        return HostMac(system: MacOSVersion(ProcessInfo.processInfo.operatingSystemVersion),
                       processor: known && silicon == 1 ? .appleSilicon : .intel)
    }()

    /// Nil si ce Mac sait ouvrir l'app. Le processeur d'abord : lui ne se met pas à jour.
    public func obstacle(to requirement: MacRequirement) -> MacObstacle? {
        if !requirement.processors.isEmpty, !requirement.processors.contains(processor) { return .processor }
        if let needed = requirement.system, needed > system { return .system(needed) }
        return nil
    }
}
