import AppKit
import SwiftUI
import Testing
@testable import WispadApp
@testable import WispadCore

@MainActor
@Suite(.serialized) struct BubbleSnapshotTests {
    private func string(speaking seconds: Double, silence: Double = 0) -> VoiceString {
        var string = VoiceString()
        for frame in 0..<Int(seconds * 60) {
            string.advance(by: 1.0 / 60, bands: SimulatedVoice.bands(at: Double(frame) / 60))
        }
        string.advance(by: silence, bands: [])
        return string
    }

    @Test func theLineIsDrawnInEveryState() {
        let states: [(String, VoiceString, VoiceThread.Tone, CGFloat?, CGFloat)] = [
            ("silence", VoiceString(), .voice, nil, 1), ("micro qui s'ouvre", VoiceString(), .opening, nil, 1),
            ("voix 1", string(speaking: 0.55), .voice, nil, 1), ("voix 2", string(speaking: 1.0), .voice, nil, 1),
            ("voix 3", string(speaking: 1.7), .voice, nil, 1), ("voix 4", string(speaking: 2.3), .voice, nil, 1),
            ("relais", string(speaking: 1.2), .caution, nil, 1), ("écrit 30 %", string(speaking: 1.0), .voice, 0.3, 0.3),
            ("écrit 80 %", string(speaking: 1.0), .voice, 0.8, 0), ("écrit", string(speaking: 1.0), .voice, 1, 0),
        ]
        let image = Snapshot.render("bulle-trait", size: CGSize(width: 760, height: 460)) {
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(240)), count: 3), spacing: 26) {
                ForEach(states.indices, id: \.self) { index in
                    VStack(spacing: 8) {
                        VoiceThread(string: states[index].1, tone: states[index].2, written: states[index].3, liveliness: states[index].4)
                            .frame(width: 148, height: 38)
                            .modifier(BubbleSurface(cornerRadius: 19))
                        Text(states[index].0).font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(white: 0.93))
        }
        #expect(image != nil)
    }

    @Test func everyMessageFits() throws {
        let model = try Snapshot.model()
        let coordinator = model.coordinator
        func shot(_ name: String, _ mode: OverlayMode, dark: Bool = false) {
            model.overlay.state.mode = mode
            let image = Snapshot.render("bulle-" + name, size: CGSize(width: 480, height: 230), dark: dark) {
                BubbleContent(mode: mode)
                    .environment(model)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(dark ? Color(white: 0.2) : Color(white: 0.92))
            }
            #expect(image != nil)
        }
        shot("mains-libres", .handsFree)
        shot("maintien", .listening)
        shot("finition", .finishing)
        shot("note", .notice("Collé"))
        shot("note-longue", .notice("Le presse-papiers a été rendu après le collage, comme avant la dictée"))
        shot("mise-a-jour", .update("Wispad 1.0.1 est prêt"))
        shot("erreur", .failure("Le microphone ne répond pas"))
        coordinator.failureText = "On se retrouve demain à neuf heures devant la gare, avec les billets et le petit-déjeuner pour tout le monde."
        coordinator.failureDetail = "Aucun champ de texte n'était actif."
        shot("texte-pret", .failure("Texte prêt"))
        shot("texte-pret-sombre", .failure("Texte prêt"), dark: true)
    }

    @Test func theSymbolIsDrawnAtEverySize() {
        let image = Snapshot.render("symbole", size: CGSize(width: 640, height: 220)) {
            HStack(spacing: 30) {
                WispSymbol().fill(Palette.voice).frame(width: 160, height: 130)
                WispSymbol(progress: 0.55).fill(Palette.voice).frame(width: 160, height: 130)
                WispSymbol().fill(.primary).frame(width: 32, height: 26)
                ForEach([StatusGlyph.idle, .listening, .working, .delivered, .attention], id: \.self) { Image(nsImage: $0.image) }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Palette.paper)
        }
        #expect(image != nil)
        #expect(StatusGlyph.idle.image.isTemplate && !StatusGlyph.listening.image.isTemplate)
        #expect(!WispSymbol(progress: 0).path(in: CGRect(x: 0, y: 0, width: 80, height: 60)).isEmpty)
    }
}
