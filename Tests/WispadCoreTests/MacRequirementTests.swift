import Foundation
import Testing
@testable import WispadCore

struct MacRequirementTests {
    private let sonoma = HostMac(system: MacOSVersion(major: 14, minor: 6), processor: .appleSilicon)
    private let intel = HostMac(system: MacOSVersion(major: 26), processor: .intel)

    @Test func readsTheVersionsWrittenByXcode() {
        #expect(MacOSVersion("14.0") == MacOSVersion(major: 14))
        #expect(MacOSVersion("15") == MacOSVersion(major: 15))
        #expect(MacOSVersion("26.0.1") == MacOSVersion(major: 26, minor: 0, patch: 1))
        for text in ["", "quinze", "15.", ".5", "15.x", "15.2.1.4", "-15", "１５"] {
            #expect(MacOSVersion(text) == nil, "« \(text) » devrait être refusé")
        }
        #expect(MacOSVersion(major: 14, minor: 10) > MacOSVersion(major: 14, minor: 9, patch: 5))
        #expect(MacOSVersion(major: 26) > MacOSVersion(major: 15, minor: 7))
        #expect(["14.0", "15.2", "15.2.1", "26.0.1"].compactMap { MacOSVersion($0)?.description } == ["14", "15.2", "15.2.1", "26.0.1"])
    }

    @Test func readsTheLabelPublishedWithTheDiskImage() {
        let label = "Wispad.dmg (macOS 14.0 ou plus récent, arm64 et x86_64)"
        #expect(MacRequirement(label: label) == MacRequirement(system: MacOSVersion(major: 14), processors: [.appleSilicon, .intel]))
        #expect(MacRequirement(label: "Wispad.dmg (macOS 27.1 ou plus récent, arm64)")
                == MacRequirement(system: MacOSVersion(major: 27, minor: 1), processors: [.appleSilicon]))
        // Releases d'avant l'étiquette, ou étiquette écrite à la main : rien d'annoncé.
        for other in [nil, "", "Disque d'installation"] {
            #expect(MacRequirement(label: other) == MacRequirement())
        }
    }

    @Test func aMacOpensOnlyWhatItsSystemAndProcessorAllow() {
        #expect(sonoma.obstacle(to: MacRequirement(system: MacOSVersion(major: 14), processors: [.appleSilicon])) == nil)
        #expect(sonoma.obstacle(to: MacRequirement(system: MacOSVersion(major: 14, minor: 6))) == nil)
        #expect(sonoma.obstacle(to: MacRequirement(system: MacOSVersion(major: 15))) == .system(MacOSVersion(major: 15)))
        #expect(intel.obstacle(to: MacRequirement(system: MacOSVersion(major: 14), processors: [.appleSilicon])) == .processor)
        // Les deux à la fois : macOS se met à jour, pas le processeur.
        #expect(intel.obstacle(to: MacRequirement(system: MacOSVersion(major: 27), processors: [.appleSilicon])) == .processor)
        #expect(sonoma.obstacle(to: MacRequirement()) == nil)
    }

    @Test func thisMacIsReadFromTheSystem() {
        #expect(HostMac.current.system >= MacOSVersion(major: 14))
        #if arch(arm64)
        #expect(HostMac.current.processor == .appleSilicon)
        #endif
    }
}
