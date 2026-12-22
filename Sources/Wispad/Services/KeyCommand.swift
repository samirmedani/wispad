import CryptoKit
import Foundation
import WispadCore

/// Commande qui lit les clés à la place du fichier de l'app : un outil (`get NOM`, `put NOM`), ou une ligne de shell.
struct KeyCommand: Equatable, Sendable {
    enum Kind: String, Sendable { case tool, remote }
    var kind: Kind
    /// Chemin de l'outil, ou ligne de commande.
    var text: String

    var fingerprint: String {
        SHA256.hash(data: Data("\(kind.rawValue)\n\(text)".utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

/// Commandes que la personne a acceptées. Elles se règlent dans les préférences, que tout programme de son compte peut
/// changer ; or un programme lancé par Wispad profite de ses autorisations (micro, accessibilité). Une commande apparue ou
/// modifiée hors de l'app attend donc un accord dans Moteurs.
///
/// Limite : un programme écrit contre Wispad pourrait réécrire aussi ce fichier. Seul le Trousseau l'en empêcherait, et
/// Wispad ne s'en sert pas.
struct KeyCommandApprovals: Sendable {
    var file: URL

    static let standard = KeyCommandApprovals(
        file: ((try? AppPaths.supportDirectory()) ?? FileManager.default.temporaryDirectory).appendingPathComponent("key-command.json")
    )

    func accepts(_ command: KeyCommand) -> Bool { accepted()[command.kind.rawValue] == command.fingerprint }

    /// Faux si l'accord n'a pas pu être gardé.
    @discardableResult
    func accept(_ commands: KeyCommand...) -> Bool { save(accepted().merging(entries(commands)) { $1 }) }

    /// Première version qui demande un accord : la commande déjà en place a été choisie avant lui, elle reste acceptée sans
    /// question. Une installation neuve n'en a pas. Sans effet aux lancements suivants.
    func adopt(_ commands: [KeyCommand], existingInstall: Bool) {
        guard !FileManager.default.fileExists(atPath: file.path) else { return }
        save(existingInstall ? entries(commands) : [:])
    }

    private func entries(_ commands: [KeyCommand]) -> [String: String] {
        Dictionary(commands.map { ($0.kind.rawValue, $0.fingerprint) }) { $1 }
    }

    /// Fichier illisible : rien n'est accepté, l'accord est redemandé.
    private func accepted() -> [String: String] {
        (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode([String: String].self, from: $0) } ?? [:]
    }

    @discardableResult
    private func save(_ entries: [String: String]) -> Bool { APIKeys.LocalFile.save(entries, to: file) }
}
