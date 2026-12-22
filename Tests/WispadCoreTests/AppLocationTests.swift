import Foundation
import Testing
@testable import WispadCore

extension AppLocation {
    /// Emplacement d'essai : compte administrateur, sauf mention contraire.
    init(_ path: String, writable: Bool = true, readOnlyVolume: Bool = false, administrator: Bool = true) {
        self.init(app: URL(fileURLWithPath: path), applications: URL(fileURLWithPath: "/Applications"),
                  userApplications: URL(fileURLWithPath: "/Comptes/camille/Applications"), onReadOnlyVolume: readOnlyVolume,
                  isWritable: writable, canUseApplications: administrator)
    }
}

struct AppLocationTests {
    private let mac = URL(fileURLWithPath: "/Applications"), account = URL(fileURLWithPath: "/Comptes/camille/Applications")

    @Test func inApplicationsThereIsNothingToMove() {
        for (path, place) in [("/Applications/Wispad.app", AppLocation.Place.applications),
                              ("/Applications/Outils/Wispad 2.app", .applications),
                              ("/Comptes/camille/Applications/Wispad.app", .userApplications)] {
            let location = AppLocation(path)
            #expect(location.place == place && location.isReplaceable && location.destination == nil, "\(path)")
        }
    }

    /// Image disque et copie protégée : jamais remplaçables, même quand macOS les dit modifiables.
    @Test func protectedCopiesMustBeMoved() {
        let disk = AppLocation("/Volumes/Wispad/Wispad.app", readOnlyVolume: true)
        #expect(disk.place == .diskImage && !disk.isReplaceable && disk.destination == mac)
        let translocated = AppLocation("/private/var/folders/ab/T/AppTranslocation/1A2B/d/Wispad.app", readOnlyVolume: true)
        #expect(translocated.place == .translocated && !translocated.isReplaceable && translocated.destination == mac)
    }

    @Test func downloadsWorkButAreNotAPlaceToStay() {
        let location = AppLocation("/Comptes/camille/Downloads/Wispad.app")
        #expect(location.place == .elsewhere && location.isReplaceable && location.destination == mac)
        // « Applications » ailleurs, ou un dossier au nom voisin : pas le dossier Applications.
        #expect(AppLocation("/Volumes/Externe/Applications/Wispad.app").place == .elsewhere)
        #expect(AppLocation("/Applications (ancien)/Wispad.app").place == .elsewhere)
    }

    /// Compte standard : le dossier Applications du Mac demanderait un mot de passe, celui du compte non.
    @Test func aStandardAccountUsesItsOwnFolder() {
        #expect(AppLocation("/Volumes/Wispad/Wispad.app", readOnlyVolume: true, administrator: false).destination == account)
        let installedByAnother = AppLocation("/Applications/Wispad.app", writable: false, administrator: false)
        #expect(installedByAnother.place == .applications && !installedByAnother.isReplaceable)
        #expect(installedByAnother.destination == account)
        // Déjà dans son dossier, non modifiable : aucun meilleur endroit.
        #expect(AppLocation("/Comptes/camille/Applications/Wispad.app", writable: false).destination == nil)
    }

    /// Exécutable seul (compilation locale) : rien à ranger.
    @Test func aBareExecutableStaysWhereItIs() {
        let location = AppLocation("/Comptes/camille/wispad/.build/debug/Wispad")
        #expect(!location.isReplaceable && location.destination == nil)
    }
}
