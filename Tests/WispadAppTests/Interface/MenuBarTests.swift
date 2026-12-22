import AppKit
import AVFoundation
import Testing
@testable import WispadApp
@testable import WispadCore

@MainActor
struct MenuBarTests {
    @Test func theGlyphFollowsTheVoice() {
        let now = Date()
        func glyph(_ phase: DictationPhase, delivered: TimeInterval? = nil, attention: Bool = false) -> StatusGlyph {
            StatusGlyph(phase: phase, deliveredAt: delivered.map { now.addingTimeInterval(-$0) }, needsAttention: attention, now: now)
        }
        #expect(glyph(.idle) == .idle && glyph(.starting) == .working && glyph(.finishing) == .working)
        #expect(glyph(.listening(.pushToTalk)) == .listening && glyph(.failure("Problème")) == .attention)
        #expect(glyph(.idle, attention: true) == .attention)
        // « Texte écrit » s'efface tout seul ; une horloge reculée ne le fige pas.
        #expect(glyph(.idle, delivered: 0.4, attention: true) == .delivered)
        #expect(glyph(.idle, delivered: StatusGlyph.deliveredDuration + 0.1) == .idle && glyph(.idle, delivered: -5) == .idle)
        // Pendant la dictée, l'écoute prime sur la dictée d'avant.
        #expect(glyph(.listening(.toggle), delivered: 0.2) == .listening)
    }

    /// Le symbole se voit sur une barre claire comme sur une barre sombre, dans tous ses états.
    @Test func theGlyphIsVisibleOnEveryMenuBar() throws {
        for glyph in [StatusGlyph.idle, .listening, .working, .delivered, .attention] {
            #expect(glyph.image.size == NSSize(width: 21, height: 18) && !glyph.spoken.isEmpty)
            guard !glyph.image.isTemplate else { continue }
            for dark in [false, true] {
                let ink = try luminance(of: glyph.image, dark: dark), bar = dark ? 0.02 : 0.88
                let contrast = (max(ink, bar) + 0.05) / (min(ink, bar) + 0.05)
                #expect(contrast >= 3, "\(glyph) \(dark) \(contrast)")
            }
        }
    }

    @Test func theMenuOffersWhatHelpsNow() throws {
        let model = try Snapshot.model()
        model.microphoneStatus = .authorized
        func titles() -> [String] { StatusMenu.items(model: model, target: nil).map(\.title) }
        #expect(titles().contains("Dicter") && titles().contains("Copier la dernière dictée") && titles().last == "Quitter Wispad")
        #expect(StatusMenu.items(model: model, target: nil).first { $0.title == "Copier la dernière dictée" }?.isEnabled == false)
        // Aucun séparateur en tête, en queue ni en double.
        let items = StatusMenu.items(model: model, target: nil)
        #expect(!items[0].isSeparatorItem && !zip(items, items.dropFirst()).contains { $0.isSeparatorItem && $1.isSeparatorItem })
    }

    @Test func theMenuCopiesAndChoosesWithoutAWindow() throws {
        let model = try Demo.model(days: 1)
        let items = StatusMenu.items(model: model, target: nil)
        let copy = try #require(items.first { $0.title == "Copier la dernière dictée" })
        #expect(copy.isEnabled)
        let languages = try #require(items.first { $0.title == "Langue" }?.submenu)
        #expect(languages.items.count == DictationLanguage.allCases.count)
        #expect(languages.items.filter { $0.state == .on }.map { $0.representedObject as? String } == [model.settings.language.rawValue])
        // Un micro choisi puis débranché reste coché : il reviendra avec l'appareil.
        model.settings.microphoneUID = "micro-debranche"
        let microphones = try #require(StatusMenu.items(model: model, target: nil).first { $0.title == "Micro" }?.submenu)
        #expect(microphones.items.map(\.state) == [.off, .on])
        // Dictées floutées : le menu ne montre pas la dernière non plus.
        model.settings.blurRecentDictations = true
        if #available(macOS 14.4, *) {
            #expect(StatusMenu.items(model: model, target: nil).first { $0.title == "Copier la dernière dictée" }?.subtitle == nil)
        }
    }

    @Test func oneObstacleAtATimeInTheOrderToFixThem() throws {
        func first(_ microphone: AVAuthorizationStatus, _ keyboard: KeyboardPermissions, limited: Bool = false, voice: VoiceObstacle?,
                   known: Bool = true) -> DictationObstacle? {
            .first(permissionsKnown: known, microphone: microphone, keyboard: keyboard, limited: limited, voice: voice)
        }
        #expect(first(.denied, KeyboardPermissions(), voice: .noKey) == .microphone)
        #expect(first(.authorized, KeyboardPermissions(), voice: .noKey) == .control)
        #expect(first(.authorized, KeyboardPermissions(access: .someApps), voice: .noKey) == .control)
        #expect(first(.authorized, KeyboardPermissions(access: .everywhere, listenRefused: true), voice: .noKey) == .shortcut)
        #expect(first(.authorized, .all, voice: .noKey) == .voice(.noKey))
        #expect(first(.authorized, .all, voice: nil) == nil)
        // Autorisations pas encore lues au lancement : aucune fausse alerte.
        #expect(first(.notDetermined, KeyboardPermissions(), voice: nil, known: false) == nil)
        #expect(DictationObstacle.control.pane == .permissions && DictationObstacle.voice(.noKey).pane == .engines)
        // Le modèle finit d'arriver : on le dit, sans alarmer.
        #expect(!DictationObstacle.voice(.arriving(share: 0.4)).needsYou && !DictationObstacle.voice(.stopped(.interrupted)).needsYou)
        #expect(DictationObstacle.voice(.stopped(.notEnoughSpace(1))).needsYou && DictationObstacle.voice(.noKey).needsYou)
    }

    /// Dicter sans l'accès aux autres apps est un choix : le menu ne le rappelle pas chaque jour.
    @Test func livingWithoutTheOtherAppsIsNotAnObstacle() {
        func first(_ keyboard: KeyboardPermissions, voice: VoiceObstacle? = nil) -> DictationObstacle? {
            .first(permissionsKnown: true, microphone: .authorized, keyboard: keyboard, limited: true, voice: voice)
        }
        #expect(first(KeyboardPermissions()) == nil && first(KeyboardPermissions(access: .someApps)) == nil)
        #expect(first(KeyboardPermissions(), voice: .noKey) == .voice(.noKey))
    }

    /// Luminance moyenne de ce qui est dessiné dans cette apparence.
    private func luminance(of image: NSImage, dark: Bool) throws -> Double {
        let rep = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 42, pixelsHigh: 36, bitsPerSample: 8, samplesPerPixel: 4,
                                                hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        rep.size = image.size
        try #require(NSAppearance(named: dark ? .darkAqua : .aqua)).performAsCurrentDrawingAppearance {
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
            image.draw(in: NSRect(origin: .zero, size: image.size))
            NSGraphicsContext.restoreGraphicsState()
        }
        var total = 0.0, count = 0.0
        for x in 0..<42 {
            for y in 0..<36 {
                guard let color = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB), color.alphaComponent > 0.8 else { continue }
                let light = [color.redComponent, color.greenComponent, color.blueComponent].map { $0 <= 0.04045 ? $0 / 12.92 : pow(($0 + 0.055) / 1.055, 2.4) }
                total += 0.2126 * light[0] + 0.7152 * light[1] + 0.0722 * light[2]
                count += 1
            }
        }
        return total / max(1, count)
    }
}
