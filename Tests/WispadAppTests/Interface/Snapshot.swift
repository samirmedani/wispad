import AppKit
import SwiftUI
@testable import WispadApp
@testable import WispadCore

/// Images des écrans, hors écran : aucune fenêtre n'est montrée. Écrites dans `WISPAD_APERCU=<dossier>`, sinon seulement
/// rendues (un écran qui ne se dessine plus fait échouer son test).
@MainActor
enum Snapshot {
    static var folder: URL? {
        ProcessInfo.processInfo.environment["WISPAD_APERCU"].map { URL(fileURLWithPath: $0) }
    }

    /// Les mêmes écrans en anglais, avec des dictées anglaises : scripts/screens.sh en.
    static let isEnglish = ProcessInfo.processInfo.environment["WISPAD_APERCU_LANGUE"] == "en"

    @discardableResult
    static func render<Content: View>(_ name: String, size: CGSize, dark: Bool = false, scale: CGFloat = 2, settle: TimeInterval = 0,
                                      @ViewBuilder _ content: () -> Content) -> NSBitmapImageRep? {
        let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let host = NSHostingView(rootView: content().frame(width: size.width, height: size.height).environment(\.colorScheme, dark ? .dark : .light))
        host.frame = CGRect(origin: .zero, size: size)
        // Fenêtre jamais affichée : elle donne seulement au contenu une hiérarchie, une échelle et une apparence.
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: true)
        window.appearance = appearance
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        if settle > 0 { RunLoop.main.run(until: Date().addingTimeInterval(settle)) }
        host.layoutSubtreeIfNeeded()
        let image = capture(host, size: size, scale: scale)
        if let image { save(image, name) }
        window.contentView = nil
        return image
    }

    static func capture(_ view: NSView, size: CGSize, scale: CGFloat = 2) -> NSBitmapImageRep? {
        guard let image = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale), pixelsHigh: Int(size.height * scale),
                                           bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                           colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        image.size = size
        view.cacheDisplay(in: view.bounds, to: image)
        return image
    }

    private static func save(_ image: NSBitmapImageRep, _ name: String) {
        guard let folder else { return }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? image.representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent(name + ".png"))
    }

    /// Sans dossier où écrire, l'écran est seulement dessiné une fois : l'attente et l'autre apparence ne serviraient qu'à
    /// l'œil, et le fil principal pris si longtemps ferait échouer les tests qui comptent le temps.
    static var appearances: [Bool] { folder == nil ? [false] : [false, true] }

    /// Comme `render`, en laissant d'abord vivre l'écran : tâches, lectures de fichiers et animations finies.
    @discardableResult
    static func settled<Content: View>(_ name: String, size: CGSize, dark: Bool = false, after pause: Duration = .milliseconds(700),
                                       @ViewBuilder _ content: () -> Content) async -> NSBitmapImageRep? {
        let host = NSHostingView(rootView: content().frame(width: size.width, height: size.height).environment(\.colorScheme, dark ? .dark : .light))
        host.frame = CGRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: true)
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        // La file principale tourne pendant l'attente : les tâches de l'écran avancent.
        let end = ContinuousClock.now + (folder == nil ? .milliseconds(30) : pause)
        while ContinuousClock.now < end {
            try? await Task.sleep(for: .milliseconds(30))
            host.layoutSubtreeIfNeeded()
        }
        let image = capture(host, size: size)
        if let image { save(image, name) }
        window.contentView = nil
        return image
    }

    /// Une app vide, sur un dossier temporaire : ni clé, ni micro, ni réglages réels.
    static func model(_ settings: AppSettings = existing, keys: [String: String] = [:], permissions: PermissionReading? = nil,
                      voice: @escaping @MainActor (URL) -> VoiceEngine = { FakeVoice.engine(in: $0) },
                      reading: @escaping () -> any AudioRecording = { EndAudio() }) throws -> AppModel {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("wispad-apercu-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var dependencies = AppDependencies()
        dependencies.copyText = { _ in }
        dependencies.loadKey = { keys[$0] }
        dependencies.keyStore = .file
        dependencies.makeVoice = { url in MainActor.assumeIsolated { voice(url) } }
        dependencies.makeReadingCapture = reading
        dependencies.saveKey = { _, _ in true }
        dependencies.refreshKeys = { true }
        if let permissions { dependencies.permissions = { permissions } }
        let model = try AppModel(supportDirectory: folder, settings: settings, dependencies: dependencies)
        if permissions != nil { model.refreshPermissions() }
        return model
    }

    static var existing: AppSettings {
        var settings = AppSettings()
        settings.onboardingCompleted = true
        return settings
    }
}
