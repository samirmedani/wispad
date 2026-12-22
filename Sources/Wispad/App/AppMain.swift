import AppKit
import WispadCore
import SwiftUI

@main
enum WispadMain {
    static func main() {
        // Essai de release.sh : arrivé ici, le moteur de voix embarqué s'est chargé. Rien ne s'ouvre.
        if CommandLine.arguments.contains("--version") {
            print(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")
            return
        }
        if let found = LanguageDataLoader.answer(CommandLine.arguments) { return print(found) }
        // Lancé depuis la copie de secours d'une mise à jour, par la veille : se remettre en place, sans rien ouvrir.
        if let status = UpdateTrial.run(CommandLine.arguments) { exit(status) }
        #if DEBUG
        // Aperçus, démos, sondes et autotests : jamais dans la version Release.
        if DevTools.handle(CommandLine.arguments) { return }
        #endif
        if CommandLine.arguments.contains("--check-permissions") {
            MainActor.assumeIsolated {
                print("microphone=\(PermissionCenter.microphoneStatus().rawValue)")
                let keyboard = PermissionCenter.keyboardPermissions()
                print("control=\(keyboard.access.rawValue)")
                print("listenRefused=\(keyboard.listenRefused)")
            }
            return
        }
        CrashWatch.start()
        // Lu avant toute demande : macOS garde jusqu'à la relance sa réponse du lancement (`PermissionCenter`).
        _ = PermissionCenter.controlledAtLaunch
        // Avant toute requête : rien de ce qui passe par le réseau ne doit rester sur le disque.
        Network.forgetTraces(bundleIDs: [AppIdentity.bundleID] + AppIdentity.formerBundleIDs)
        MainActor.assumeIsolated {
            let delegate = AppDelegate()
            let app = NSApplication.shared
            app.delegate = delegate
            withExtendedLifetime(delegate) {
                app.run()
            }
        }
    }
}
