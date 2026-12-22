import CoreAudio
import Foundation
import Testing
@testable import WispadApp
@testable import WispadCore

/// Coupure du son sur des sorties simulées : le vrai son du Mac n'est ni lu ni touché.
@MainActor
struct OutputMuterTests {
    /// Une sortie branchée ou non, avec ou sans interrupteur de coupure.
    private final class Speaker {
        let id: AudioDeviceID
        var connected = true
        var refuses = false
        var hasSwitch: Bool
        var muted = false
        var volume: Float = 0.6

        init(_ id: AudioDeviceID, hasSwitch: Bool = true) {
            self.id = id
            self.hasSwitch = hasSwitch
        }

        var answers: Bool { connected && !refuses }
    }

    private final class Fixture {
        var speakers: [Speaker]
        let suite = "wispad-son-" + UUID().uuidString
        let defaults: UserDefaults

        init(_ speakers: Speaker...) throws {
            self.speakers = speakers
            defaults = try #require(UserDefaults(suiteName: suite))
        }

        /// Un Wispad qui vient d'être lancé : rien en mémoire, seulement ses préférences.
        @MainActor func launch() -> OutputMuter {
            var output = OutputDevices()
            func find(_ id: AudioDeviceID) -> Speaker? { speakers.first { $0.id == id && $0.answers } }
            output.current = { self.speakers.first { $0.connected }?.id }
            output.uid = { "sortie-\($0)" }
            output.device = { uid in self.speakers.first { "sortie-\($0.id)" == uid && $0.connected }?.id }
            output.isHeadphones = { _ in false }
            output.isMuted = { find($0)?.muted }
            output.setMuted = { id, on in
                guard let speaker = find(id), speaker.hasSwitch else { return false }
                speaker.muted = on
                return true
            }
            output.volume = { find($0)?.volume }
            output.setVolume = { id, volume in
                guard let speaker = find(id) else { return false }
                speaker.volume = volume
                return true
            }
            return OutputMuter(output: output, defaults: defaults)
        }

        func dispose() { defaults.removePersistentDomain(forName: suite) }
    }

    @Test(arguments: [true, false]) func theSoundIsCutThenRestored(hasSwitch: Bool) throws {
        let speaker = Speaker(1, hasSwitch: hasSwitch)
        let f = try Fixture(speaker); defer { f.dispose() }
        let muter = f.launch()
        muter.mute(enabled: true, mode: .always)
        #expect(hasSwitch ? speaker.muted : speaker.volume == 0)
        muter.restore()
        #expect(!speaker.muted && speaker.volume == 0.6)
        // Plus rien à rétablir : un volume choisi ensuite n'est pas défait au prochain lancement.
        speaker.volume = 0.2
        f.launch().restore()
        #expect(speaker.volume == 0.2)
    }

    /// Casque débranché en pleine dictée, ou CoreAudio qui refuse : la note reste, et le son revient plus tard.
    @Test(arguments: [true, false]) func aFailedRestoreIsTriedAgain(unplugged: Bool) throws {
        let headset = Speaker(1)
        let builtIn = Speaker(2)
        let f = try Fixture(headset, builtIn); defer { f.dispose() }
        let muter = f.launch()
        muter.mute(enabled: true, mode: .always)
        if unplugged { headset.connected = false } else { headset.refuses = true }
        muter.restore()
        #expect(headset.muted)
        // La dictée suivante coupe et rétablit sa propre sortie sans oublier la première.
        if unplugged {
            muter.mute(enabled: true, mode: .always)
            #expect(builtIn.muted)
            muter.restore()
            #expect(!builtIn.muted)
        }
        headset.connected = true
        headset.refuses = false
        f.launch().restore()
        #expect(!headset.muted)
    }

    /// Note laissée par une version précédente, fermée en pleine dictée.
    @Test func aNoteFromAnOlderVersionIsStillRead() throws {
        let speaker = Speaker(1, hasSwitch: false)
        speaker.volume = 0
        let f = try Fixture(speaker); defer { f.dispose() }
        f.defaults.set(["uid": "sortie-1", "volume": Float(0.5)] as [String: Any], forKey: "wispad.output.muted")
        f.launch().restore()
        #expect(speaker.volume == 0.5)
    }
}
