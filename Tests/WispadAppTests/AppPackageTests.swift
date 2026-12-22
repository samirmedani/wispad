import Foundation
import Testing

/// Ce que Xcode met dans Wispad.app, lu dans project.yml et le catalogue d'images.
struct AppPackageTests {
    private static let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    private static let catalog = "Sources/Wispad/Assets.xcassets"

    private func text(_ path: String) throws -> String {
        try String(contentsOf: Self.root.appendingPathComponent(path), encoding: .utf8)
    }

    private func exists(_ path: String) -> Bool {
        FileManager.default.fileExists(atPath: Self.root.appendingPathComponent(path).path)
    }

    /// Xcode tire de l'icône d'Icon Composer les images de macOS 14 et 15. Un ancien jeu d'images du même nom à côté
    /// finirait par montrer l'ancien logo à certains Mac.
    @Test func theIconHasOneSource() throws {
        #expect(try text("project.yml").contains("ASSETCATALOG_COMPILER_APPICON_NAME: AppIcon\n"))
        #expect(exists("Sources/Wispad/AppIcon.icon/icon.json"))
        #expect(!exists("\(Self.catalog)/AppIcon.appiconset"))
    }

    /// Couleur des contrôles de macOS : les deux vermillons de la marque, écrits par design/marque.py.
    @Test func theAccentColorIsTheBrandVermilion() throws {
        #expect(try text("project.yml").contains("ASSETCATALOG_COMPILER_GLOBAL_ACCENT_COLOR_NAME: AccentColor\n"))
        struct ColorSet: Decodable {
            struct Entry: Decodable {
                struct Appearance: Decodable { let value: String }
                struct Tone: Decodable { let components: [String: String] }
                let appearances: [Appearance]?
                let color: Tone
                var hex: String { ["red", "green", "blue"].map { (color.components[$0] ?? "").dropFirst(2) }.joined() }
            }
            let colors: [Entry]
        }
        let set = try JSONDecoder().decode(ColorSet.self, from: Data(text("\(Self.catalog)/AccentColor.colorset/Contents.json").utf8))
        let light = try #require(set.colors.first { $0.appearances == nil }).hex
        let dark = try #require(set.colors.first { $0.appearances?.first?.value == "dark" }).hex
        #expect(light == "F0381B")
        #expect(dark == "FF4A28")
        let brand = try #require(text("design/marque.py").firstMatch(of: /V,N,E,P='(#.{6})','(#.{6})','(#.{6})','(#.{6})'/))
        #expect(brand.1 == "#\(light)" && brand.2 == "#\(dark)")
        // Les graphiques du README portent les mêmes couleurs.
        let metrics = try text("scripts/download-stats.py")
        for color in [brand.1, brand.2, brand.3, brand.4] { #expect(metrics.contains(color.lowercased()), "\(color)") }
    }

    /// Construite sans compte Apple, l'app doit pouvoir charger le moteur de voix embarqué : sous le runtime renforcé,
    /// macOS le refuse à une app sans équipe, et elle s'arrête avant de s'ouvrir. Le réglage se choisit donc avec la
    /// signature, jamais dans project.yml, qui l'emporterait.
    @Test func aLocallySignedAppCanLoadItsEngine() throws {
        #expect(try text("Signing.xcconfig").contains("\nCODE_SIGN_IDENTITY = -\n"))
        #expect(try text("Signing.xcconfig").contains("\nENABLE_HARDENED_RUNTIME = NO\n"))
        #expect(try !text("project.yml").contains("ENABLE_HARDENED_RUNTIME"))
    }

    /// `get-task-allow` ouvre la mémoire de l'app, clés API comprises, à tout programme du même compte.
    @Test func theReleaseBuildCannotBeDebugged() throws {
        let release = try #require(text("project.yml").components(separatedBy: "\n        Release:\n").last)
        #expect(release.contains("CODE_SIGN_INJECT_BASE_ENTITLEMENTS: NO\n"))
        #expect(try !text("Sources/Wispad/Wispad.entitlements").contains("get-task-allow"))
    }

    /// Un Mac en allemand prend la langue par défaut, l'anglais : un Mac en français a donc besoin de sa propre table, que
    /// Xcode n'écrit pas pour la langue du code.
    @Test func frenchMacsReadFrenchAndTheOthersEnglish() throws {
        let info = try #require(NSDictionary(contentsOf: Self.root.appendingPathComponent("Sources/Wispad/Info.plist")))
        #expect(info["CFBundleDevelopmentRegion"] as? String == "en")
        // Sans ce réglage, Xcode écrit la langue du code à la place de celle d'Info.plist.
        #expect(try text("project.yml").contains("DEVELOPMENT_LANGUAGE: en\n"))
        #expect(try text("project.yml").contains("scripts/french-strings.py"))

        let resources = FileManager.default.temporaryDirectory.appendingPathComponent("wispad-langues-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: resources) }
        let catalogs = ["Localizable", "InfoPlist"]
        let process = Process()
        process.executableURL = Self.root.appendingPathComponent("scripts/french-strings.py")
        process.arguments = catalogs.map { Self.root.appendingPathComponent("Sources/Wispad/\($0).xcstrings").path } + [resources.path]
        try process.run()
        process.waitUntilExit()
        #expect(process.terminationStatus == 0)
        struct Catalog: Decodable {
            struct Entry: Decodable {}
            let strings: [String: Entry]
        }
        for name in catalogs {
            let catalog = try JSONDecoder().decode(Catalog.self, from: Data(text("Sources/Wispad/\(name).xcstrings").utf8))
            let table = try #require(NSDictionary(contentsOf: resources.appendingPathComponent("fr.lproj/\(name).strings")) as? [String: String])
            #expect(Set(table.keys) == Set(catalog.strings.keys))
            if name == "InfoPlist" {
                #expect(table["NSMicrophoneUsageDescription"] == info["NSMicrophoneUsageDescription"] as? String)
            }
        }
    }

    /// MIT et Apache demandent leur texte avec chaque copie. Un moteur ou un modèle de voix changé dans le code oblige à
    /// relire ses licences ici.
    @Test func theNoticesFollowTheEngineAndTheModels() throws {
        let notices = try text("THIRD-PARTY-NOTICES.md")
        #expect(try text("project.yml").contains("- path: THIRD-PARTY-NOTICES.md\n        buildPhase: resources\n"))
        #expect(try notices.contains(text("LICENSE").trimmingCharacters(in: .whitespacesAndNewlines)))
        let engine = try #require(text("Package.swift").firstMatch(of: /transcribe\.cpp\/releases\/download\/(v[0-9.]+)\//)).1
        #expect(notices.contains("| \(engine) (`"), "moteur de voix \(engine)")
        let models = try text("Sources/LocalVoice/VoiceModel.swift")
        let pins = models.matches(of: /revision: "([0-9a-f]{40})"/).map(\.1) + models.matches(of: /file: "([^"\\]+\.gguf)"/).map(\.1)
        #expect(pins.count == 4)
        for pin in pins { #expect(notices.contains("`\(pin)`"), "modèle de voix \(pin)") }
    }

    /// Une image que plus aucun écran ne montre alourdit l'app, et reste une marque ou un dessin à créditer.
    @Test func everyImageIsShownSomewhere() throws {
        let entries = try FileManager.default.contentsOfDirectory(atPath: Self.root.appendingPathComponent(Self.catalog).path)
        let images = entries.filter { $0.hasSuffix(".imageset") }.map { String($0.dropLast(".imageset".count)) }
        guard !images.isEmpty else { return }
        let sources = FileManager.default.enumerator(at: Self.root.appendingPathComponent("Sources/Wispad"), includingPropertiesForKeys: nil)
        let code = (sources?.compactMap { $0 as? URL } ?? []).filter { $0.pathExtension == "swift" }
            .compactMap { try? String(contentsOf: $0, encoding: .utf8) }.joined(separator: "\n")
        for image in images {
            // Nom écrit en toutes lettres, ou symbole produit par Xcode (`.logoExemple`).
            let symbol = "." + image.prefix(1).lowercased() + image.dropFirst()
            #expect(code.contains("\"\(image)\"") || code.contains(symbol), "\(image) n'est montrée nulle part")
        }
    }
}
