import AppKit
import ApplicationServices
import AVFoundation
import Foundation
import WispadCore
import ServiceManagement

enum PermissionCenter {
    static func microphoneStatus() -> AVAuthorizationStatus {
        AVCaptureDevice.authorizationStatus(for: .audio)
    }

    /// Accès au micro accordé, lu sans rien demander.
    static func microphoneAuthorized() -> Bool {
        microphoneStatus() == .authorized
    }

    /// Avant chaque dictée. L'accès est lu sur une file à lui (une question au démon des autorisations de macOS, une
    /// dizaine de millisecondes) : jamais sur un fil de Swift concurrency, et sans attendre une autre lecture
    /// d'autorisation (`PermissionReads`). Démon muet depuis une seconde : le micro s'ouvre quand même, et la dictée saura
    /// bien s'il est refusé. `status` : la lecture de l'accès, remplacée dans les tests.
    static func requestMicrophone(within limit: Double = 1, status: @escaping @Sendable () -> AVAuthorizationStatus = { PermissionCenter.microphoneStatus() }) async -> Bool {
        let reading = Task.detached(priority: .userInitiated) { await BlockingQueue.run(label: "wispad.autorisations.micro", status) }
        guard let current = await DictationCoordinator.value(of: reading, within: limit) else { return true }
        switch current {
        case .authorized:
            return true
        case .denied, .restricted:
            return false
        case .notDetermined:
            return await withCheckedContinuation { continuation in
                AVCaptureDevice.requestAccess(for: .audio) { granted in
                    continuation.resume(returning: granted)
                }
            }
        @unknown default:
            return false
        }
    }

    /// macOS laisse Wispad agir dans au moins une app : gardé en mémoire dans le processus, lu en une microseconde.
    static func controlTrusted() -> Bool { AXIsProcessTrusted() }

    /// Demande l'accès aux autres apps. Jusqu'à macOS 27.2, une fenêtre du système mène à Réglages Système ; ensuite rien ne
    /// s'affiche, mais Wispad apparaît dans « Demande récente », sous le bouton +.
    static func requestControl() {
        _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
    }

    /// Accès donné avant le lancement. Donné pendant que Wispad tourne, il compte tout de suite, mais macOS garde jusqu'à
    /// la relance son ancienne réponse sur la surveillance de l'entrée : elle ne veut alors rien dire.
    static let controlledAtLaunch = controlTrusted()

    /// Accès aux autres apps, lu sans rien demander ni afficher.
    static func controlAccess() -> ControlAccess {
        let trusted = controlTrusted()
        guard trusted, #available(macOS 27.3, *) else { return ControlAccess(trusted: trusted, refusedElsewhere: false) }
        return ControlAccess(trusted: true, refusedElsewhere: dockRefuses())
    }

    /// Depuis macOS 27.3, un accès limité à quelques apps se présente comme un accès complet. Le Dock n'est proposé dans
    /// aucune liste : s'il refuse une question anodine, l'accès est limité. Dock absent ou muet : rien n'est conclu.
    private static func dockRefuses() -> Bool {
        guard let dock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first else { return false }
        let element = AXUIElementCreateApplication(dock.processIdentifier)
        AXUIElementSetMessagingTimeout(element, 0.25)
        var role: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &role) == .apiDisabled
    }

    /// Wispad ne demande jamais la surveillance de l'entrée : l'accès aux apps suffit à son raccourci. Une ancienne version
    /// l'a demandée : un refus donné alors rend l'écoute sourde.
    static func keyboardPermissions() -> KeyboardPermissions {
        KeyboardPermissions(access: controlAccess(), listenRefused: controlledAtLaunch && !CGPreflightListenEventAccess())
    }

    /// Panneau de Réglages Système › Confidentialité et sécurité où se règle cette autorisation.
    static func settingsURL(for kind: PermissionKind) -> URL? {
        URL(string: "x-apple.systempreferences:com.apple.preference.security?\(kind.settingsAnchor)")
    }

    static func openSettings(for kind: PermissionKind) {
        guard let url = settingsURL(for: kind) else { return }
        NSWorkspace.shared.open(url)
    }

    /// Réglages Système › Clavier (réglage « Touche fn/🌐 »).
    static func openKeyboardSettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension") else { return }
        NSWorkspace.shared.open(url)
    }

    /// Action de la touche fn/🌐 choisie dans macOS (0 : ne rien faire) ; nil si jamais réglée.
    static func fnUsage() -> Int? {
        UserDefaults(suiteName: "com.apple.HIToolbox")?.object(forKey: "AppleFnUsageType") as? Int
    }

    /// Quitte et rouvre Wispad (autorisation que macOS n'applique qu'au lancement suivant).
    @MainActor static func relaunch() {
        guard UpdateTools.reopen(Bundle.main.bundleURL) else { return }
        // Comme après une mise à jour : une feuille ou une fenêtre modale fait refuser la fermeture par macOS, et
        // l'aide attendrait sans fin. Wispad s'arrête alors de lui-même, après le rangement habituel.
        Task { @MainActor in
            await UpdateTools.quitForRelaunch()
            UpdateTools.forceQuit()
        }
    }
}

/// Autorisations et ouverture à la connexion, lues ensemble sans rien demander (depuis n'importe quel fil).
struct PermissionReading: Sendable {
    var microphone: AVAuthorizationStatus
    var keyboard: KeyboardPermissions
    var launchAtLogin: Bool

    static func read() -> PermissionReading {
        PermissionReading(microphone: PermissionCenter.microphoneStatus(), keyboard: PermissionCenter.keyboardPermissions(),
                          launchAtLogin: LoginItemController.isEnabled)
    }
}

/// Lectures d'autorisation hors du fil principal. Chacune bloque le temps d'une question au démon des autorisations
/// de macOS (une dizaine de millisecondes, bien plus sur une machine lente) : elles passent sur une file GCD, jamais
/// sur un fil de Swift concurrency, dont quelques-uns servent toute l'app (minuteries de la dictée comprises).
enum PermissionReads {
    private static let queue = BlockingQueue(label: "wispad.autorisations")

    static func offMain<Value: Sendable>(_ read: @escaping @Sendable () -> Value) async -> Value {
        await queue.run(read)
    }
}

/// Ordre des lectures d'autorisation affichées (Réglages, menu, accueil) : chacune prend un
/// numéro à son départ, et chaque valeur garde celui de la lecture qui l'a donnée. Une lecture partie plus tôt ne la
/// remplace jamais, même si sa réponse arrive après : une lecture hors du fil principal qui tarde n'efface pas la
/// relecture faite entre-temps après un clic.
struct PermissionReadOrder {
    enum Value: Hashable {
        case microphone, keyboard, launchAtLogin
    }

    private var started = 0
    private var givenBy: [Value: Int] = [:]

    /// Numéro de la lecture qui part.
    mutating func start() -> Int {
        started += 1
        return started
    }

    /// Vrai si la lecture `serial` est la plus récente à donner `value` : sa valeur est retenue.
    mutating func accepts(_ serial: Int, for value: Value) -> Bool {
        guard serial > givenBy[value, default: 0] else { return false }
        givenBy[value] = serial
        return true
    }
}

enum LoginItemController {
    static var isEnabled: Bool {
        SMAppService.mainApp.status == .enabled
    }

    static func setEnabled(_ enabled: Bool) throws {
        if enabled {
            if SMAppService.mainApp.status != .enabled {
                try SMAppService.mainApp.register()
            }
        } else if SMAppService.mainApp.status != .notRegistered {
            try SMAppService.mainApp.unregister()
        }
    }
}
