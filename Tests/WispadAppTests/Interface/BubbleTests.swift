import AppKit
import Observation
import SwiftUI
import Testing
@testable import WispadApp
@testable import WispadCore

/// La bulle tient toujours dans la place qu'elle réserve à l'écran, ombre comprise.
@MainActor
@Suite(.serialized) struct BubbleTests {
    private func size(_ mode: OverlayMode, in model: AppModel) throws -> CGSize {
        let renderer = ImageRenderer(content: BubbleContent(mode: mode).environment(model))
        renderer.scale = 2
        return try #require(renderer.nsImage).size
    }

    @Test func theDictationBubbleTakesExactlyItsPlace() throws {
        let model = try Snapshot.model()
        for scale in [AppSettings.bubbleSizeRange.lowerBound, 1, 1.25, AppSettings.bubbleSizeRange.upperBound] {
            model.settings.bubbleSize = scale
            for mode in [OverlayMode.listening, .handsFree, .finishing] {
                let drawn = try size(mode, in: model)
                let reserved = OverlayLayout.contentSize(for: mode, hasReadyText: false, size: scale)
                #expect(abs(drawn.width - reserved.width) <= 1 && abs(drawn.height - reserved.height) <= 1, "\(mode) \(scale)")
            }
        }
    }

    @Test func aMutedMicrophoneFitsInTheHeldBubble() throws {
        let model = try Snapshot.model()
        let label = ImageRenderer(content: Text("Micro coupé").font(.system(size: 12, weight: .semibold)))
        #expect(try #require(label.nsImage).size.width < BubbleMetrics().width - 40)
        #expect(try size(.listening, in: model).width == BubbleMetrics().width)
    }

    @Test func messagesStayWithinTheirPlace() throws {
        let model = try Snapshot.model()
        let messages: [OverlayMode] = [
            .notice("Collé"), .notice("Le service de correction ne répond pas : ton texte est collé tel que tu l'as dit"),
            .learning("« Seedance » ajouté au dictionnaire"), .update("Wispad 10.12.3 est prêt"),
            .failure("Transcription impossible : ta dictée est gardée, tu peux la relancer"),
        ]
        for mode in messages {
            let drawn = try size(mode, in: model)
            let reserved = OverlayLayout.contentSize(for: mode, hasReadyText: false)
            #expect(drawn.width <= reserved.width + 1 && drawn.height <= reserved.height + 1, "\(mode)")
        }
        model.coordinator.failureText = String(repeating: "Un texte assez long pour remplir deux lignes. ", count: 8)
        model.coordinator.failureDetail = "Le champ de saisie a changé pendant la dictée, et l'app n'a pas répondu."
        let card = try size(.failure("Texte prêt"), in: model)
        let place = OverlayLayout.contentSize(for: .failure(""), hasReadyText: true)
        #expect(card.width <= place.width + 1 && card.height <= place.height + 1)
    }

    /// Coupée par le bord du panneau, l'ombre dessinait un rectangle sombre sous la bulle (flou : deux fois son rayon).
    @Test func theShadowFitsInsideThePanel() {
        let shadow = 2 * BubbleSurface.shadowRadius + BubbleSurface.shadowOffset
        #expect(OverlayLayout.bottomMargin >= shadow)
        let largest = OverlayLayout.contentSize(for: .handsFree, hasReadyText: false, size: AppSettings.bubbleSizeRange.upperBound)
        #expect(largest.width + 2 * shadow <= OverlayLayout.panelSize.width)
        let card = OverlayLayout.contentSize(for: .failure(""), hasReadyText: true)
        #expect(card.height + OverlayLayout.bottomMargin + BubbleSurface.shadowRadius <= OverlayLayout.panelSize.height)
    }

    /// La voix redessine la ligne à la cadence de l'écran : elle ne doit rien redessiner d'autre.
    @Test func theVoiceOnlyRedrawsTheLine() throws {
        let coordinator = try Snapshot.model().coordinator
        let others = TestBox(0), line = TestBox(0)
        withObservationTracking { _ = (coordinator.phase, coordinator.relay, coordinator.microphoneMuted) } onChange: { others.update { $0 += 1 } }
        withObservationTracking { _ = coordinator.voiceMeter.string } onChange: { line.update { $0 += 1 } }
        // Silence installé : même la ligne ne se redessine pas.
        coordinator.voiceMeter.advance(by: 0.02, bands: Array(repeating: 0, count: 6))
        #expect(line.value == 0)
        coordinator.voiceMeter.advance(by: 0.02, bands: Array(repeating: 0.6, count: 6))
        #expect(line.value == 1 && others.value == 0)
    }

    @Test func theLineReachesTheCaretAndStaysInside() {
        var string = VoiceString()
        string.advance(by: 1, bands: Array(repeating: 1, count: 6))
        for size in [CGSize(width: 148, height: 38), CGSize(width: 110, height: 38), CGSize(width: 237, height: 61)] {
            let box = VoiceThread.stroke(in: size, string: string).path.boundingRect
            #expect(box.minY >= 1 && box.maxY <= size.height - 1, "\(size) \(box)")
            #expect(box.minX <= 0 && box.maxX < size.width - 8 && box.maxX > size.width - 24)
        }
    }

    @Test func writingMovesForwardThenWaits() {
        let steps = stride(from: 0.0, through: 1.2, by: 0.05).map(BubbleProgress.written)
        #expect(steps.first == 0 && zip(steps, steps.dropFirst()).allSatisfy { $0 <= $1 })
        #expect(stride(from: 1.2, through: 20, by: 0.1).allSatisfy { (0.7...0.95).contains(BubbleProgress.written(after: $0)) })
    }

    @Test func aShownBubbleMorphsAndANewOneIsBornReady() {
        #expect(OverlayController.modeTransaction(appearing: false, reduceMotion: false).animation == BubbleMotion.morph)
        #expect(OverlayController.modeTransaction(appearing: false, reduceMotion: true).animation == Motion.fade)
        #expect(OverlayController.modeTransaction(appearing: true, reduceMotion: false).disablesAnimations)
    }
}
