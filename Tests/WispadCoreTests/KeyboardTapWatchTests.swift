import Testing
@testable import WispadCore

/// Autorisations retirées puis rendues pendant que Wispad tourne : l'écoute du clavier n'est jamais réarmée sans
/// les autorisations de son installation (elle retiendrait les frappes de tout le Mac), elle revient avec elles, et
/// aucune vérification ne tente plus que ce que la surveillance de 3 s permet.
struct KeyboardTapWatchTests {
    private let all = KeyboardPermissions.all
    private let deaf = KeyboardPermissions(access: .everywhere, listenRefused: true)
    private let someApps = KeyboardPermissions(access: .someApps)
    private let none = KeyboardPermissions()

    @Test func theAccessIsNamedFromWhatMacOSAnswers() {
        #expect(ControlAccess(trusted: false, refusedElsewhere: false) == .none)
        #expect(ControlAccess(trusted: false, refusedElsewhere: true) == .none)
        #expect(ControlAccess(trusted: true, refusedElsewhere: false) == .everywhere)
        // macOS 27.3, « Choisir des apps » : « oui » à Wispad, « non » au Dock.
        #expect(ControlAccess(trusted: true, refusedElsewhere: true) == .someApps)
    }

    @Test func cutsByMacOSAreReenabledWhileThePermissionsStay() {
        var watch = KeyboardTapWatch()
        watch.installed(with: all)
        // Lenteur, saisie sécurisée, veille : rien n'a changé côté autorisations.
        #expect(watch.installedTap(enabled: false, permissions: all) == .reenable)
        #expect(watch.installedTap(enabled: true, permissions: all) == .keep)
        #expect(!watch.withdrawn(all))
    }

    @Test func aWithdrawnPermissionIsNeverReenabled() {
        var watch = KeyboardTapWatch()
        watch.installed(with: all)
        for withdrawn in [deaf, someApps, none] {
            // Coupée par macOS ou encore active : retirée dans les deux cas, jamais réarmée.
            #expect(watch.withdrawn(withdrawn))
            #expect(watch.installedTap(enabled: false, permissions: withdrawn) == .remove)
            #expect(watch.installedTap(enabled: true, permissions: withdrawn) == .remove)
        }
    }

    @Test func aRefusalKnownAtTheInstallationChangesNothing() {
        var watch = KeyboardTapWatch()
        // Surveillance de l'entrée déjà refusée au départ : l'écoute reste, et entendra dès qu'elle sera rendue.
        watch.installed(with: deaf)
        #expect(watch.installedTap(enabled: true, permissions: deaf) == .keep)
        #expect(watch.installedTap(enabled: false, permissions: deaf) == .reenable)
        #expect(watch.installedTap(enabled: true, permissions: all) == .keep)
        #expect(watch.installedTap(enabled: true, permissions: none) == .remove)
    }

    @Test func nothingIsTriedBeforeTheWholeAccessIsGiven() {
        let watch = KeyboardTapWatch()
        // macOS refuserait l'écoute, ou en créerait une qui ne reçoit rien.
        #expect(watch.missingTap(none) == .keep)
        #expect(watch.missingTap(someApps) == .keep)
        #expect(watch.missingTap(all) == .install)
        #expect(watch.missingTap(deaf) == .install)
    }

    @Test func aRemovedTapComesBackWhenItsPermissionsDo() {
        var watch = KeyboardTapWatch()
        watch.installed(with: all)
        for withdrawn in [deaf, someApps, none] { #expect(watch.missingTap(withdrawn) == .keep) }
        #expect(watch.missingTap(all) == .install)
    }

    @Test func aLongWithdrawalNeverRearmsNorRetries() {
        var watch = KeyboardTapWatch()
        watch.installed(with: all)
        // Une heure de vérifications toutes les 3 s, accès toujours retiré : ni réarmement ni nouvel essai.
        var decisions: [KeyboardTapWatch.Decision] = []
        for _ in 0..<1_200 {
            decisions.append(watch.installedTap(enabled: false, permissions: none))
            decisions.append(watch.missingTap(none))
        }
        #expect(!decisions.contains(.reenable))
        #expect(!decisions.contains(.install))
        // Une réinstallation réussie devient la nouvelle référence.
        watch.installed(with: deaf)
        #expect(watch.installedTap(enabled: false, permissions: deaf) == .reenable)
    }
}
