import Foundation
import WispadCore

/// Autorisations de macOS, lues hors du fil principal, et ouverture à la connexion.
extension AppModel {
    func setLaunchAtLogin(_ enabled: Bool) {
        do {
            try dependencies.setLaunchAtLogin(enabled)
            noteLaunchAtLogin()
            saveSettings()
        } catch {
            noteLaunchAtLogin()
            statusBanner = String(localized: "Ouverture à la connexion refusée.")
        }
    }

    /// État réel relu juste après un changement : plus récent que toute lecture encore en route, qui ne le remplacera
    /// pas.
    private func noteLaunchAtLogin() {
        let serial = startPermissionRead()
        let enabled = dependencies.launchAtLogin()
        if permissionOrder.accepts(serial, for: .launchAtLogin) { settings.launchAtLogin = enabled }
    }

    /// Numéro d'une lecture d'autorisation qui part (`PermissionReadOrder`), ici ou à l'accueil.
    func startPermissionRead() -> Int {
        permissionOrder.start()
    }

    /// Relecture sur place : au lancement, quand l'écoute du clavier perd une autorisation, et juste après une action
    /// (Autoriser, export du diagnostic) dont l'écran ou le rapport dépend aussitôt. Seule une valeur qui change touche
    /// à l'interface.
    func refreshPermissions() {
        let serial = startPermissionRead()
        apply(dependencies.permissions(), read: serial)
    }

    /// Retour dans Wispad, fenêtre ou Réglages qui s'ouvrent : les mêmes lectures, faites hors du fil principal (la
    /// plupart interrogent macOS, une dizaine de millisecondes chacune), puis appliquées. Rien ne fige la fenêtre qui
    /// revient au premier plan ni l'écran qui s'ouvre. Jamais deux à la fois : demandées pendant une lecture, elles sont
    /// faites ensemble par une seule relecture, partie après elles.
    func refreshPermissionsInBackground() {
        guard !readingPermissions else {
            permissionsRereadRequested = true
            return
        }
        readingPermissions = true
        let serial = startPermissionRead()
        let read = dependencies.permissionsOffMain
        Task { [weak self] in
            let reading = await read()
            guard let self else { return }
            self.readingPermissions = false
            self.apply(reading, read: serial)
            if self.permissionsRereadRequested {
                self.permissionsRereadRequested = false
                self.refreshPermissionsInBackground()
            }
        }
    }

    /// Autorisations données par la lecture `serial` (ici ou à l'accueil), retenues seulement si aucune lecture partie
    /// après elle ne les a déjà données.
    func applyTrust(_ keyboard: KeyboardPermissions, read serial: Int) {
        if permissionOrder.accepts(serial, for: .keyboard), keyboardPermissions != keyboard { keyboardPermissions = keyboard }
        if keyboard.access == .everywhere, settings.limitedMode {
            settings.limitedMode = false
            saveSettings()
        }
    }

    private func apply(_ reading: PermissionReading, read serial: Int) {
        if !permissionsKnown { permissionsKnown = true }
        if permissionOrder.accepts(serial, for: .microphone), microphoneStatus != reading.microphone {
            microphoneStatus = reading.microphone
        }
        applyTrust(reading.keyboard, read: serial)
        if permissionOrder.accepts(serial, for: .launchAtLogin), settings.launchAtLogin != reading.launchAtLogin {
            settings.launchAtLogin = reading.launchAtLogin
        }
    }

    var controlAccess: ControlAccess { keyboardPermissions.access }
}
