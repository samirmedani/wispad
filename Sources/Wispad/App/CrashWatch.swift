import Foundation
import WispadCore

/// Relance après un plantage. Une petite veille, lancée au tout début de la version publiée, attend la fin de ce
/// Wispad. Si macOS écrit alors un rapport de plantage de Wispad, elle le relance en arrière-plan avec « --recovered ».
/// Une fermeture normale, une fermeture forcée ou une mise à jour n'écrivent pas de rapport : rien n'est relancé.
/// Deux plantages en moins de deux minutes : la seconde relance n'a pas lieu, pour ne jamais boucler.
///
/// Nouvelle version à l'essai (`UpdateTrial`) : toute fin qui n'est pas une fermeture normale, même forcée (une app
/// figée ne se ferme pas autrement), remet l'ancienne version en place au lieu de relancer celle-ci.
enum CrashWatch {
    /// Tuyau maintenu ouvert tant que Wispad tourne : dès que le processus se termine ou plante, le noyau ferme le
    /// bout d'écriture et la veille se réveille instantanément, sans aucun réveil CPU ni fork périodique. Une fermeture
    /// normale y écrit un mot (`noteQuit`) : tout autre silence est une fin inattendue.
    nonisolated(unsafe) private static var holdPipe: Pipe?
    private static let cleanEnd = "propre"

    /// Un rapport plus récent que le témoin `.veille` date de ce lancement. Il reste dans le dossier de Wispad : dans le
    /// dossier temporaire, macOS l'effaçait au bout de trois jours, et un plantage ne relançait plus rien. Sans témoin
    /// (disque plein), seul l'essai d'une nouvelle version se surveille encore.
    static let script = UpdateTrial.restoreFunction + """

        pid=$1; app=$2; guard=$3; backup=$4
        stamp=$(/usr/bin/dirname "$guard")/.veille
        : > "$stamp" || [ -d "$backup" ] || exit 0
        end=$(/bin/cat 2>/dev/null)
        while /bin/kill -0 "$pid" 2>/dev/null; do /bin/sleep 0.2; done
        reports="$HOME/Library/Logs/DiagnosticReports"
        uid=$(/usr/bin/id -u)
        running() { /usr/bin/pgrep -u "$uid" -x Wispad >/dev/null; }
        i=0
        if [ "$end" = \(cleanEnd) ]; then i=20; fi
        if [ "$i" -eq 0 ] && [ -d "$backup" ] && ! running && restore; then i=20; fi
        while [ "$i" -lt 20 ]; do
          if /usr/bin/find "$reports" -maxdepth 1 -name 'Wispad-*.ips' -newer "$stamp" 2>/dev/null | /usr/bin/grep -q .; then
            if [ -f "$guard" ] && /usr/bin/find "$guard" -mmin -2 2>/dev/null | /usr/bin/grep -q .; then break; fi
            if ! running; then
              : > "$guard"
              /usr/bin/open -g "$app" --args --background --recovered
            fi
            break
          fi
          /bin/sleep 1
          i=$((i + 1))
        done
        """

    /// Arguments de la veille pour ce Wispad : son processus, son app, le témoin de la dernière relance, la copie de
    /// secours d'une mise à jour à l'essai.
    static func arguments(pid: Int32, app: URL, guardFile: URL) -> [String] {
        ["-c", script, "wispad-veille", String(pid), app.path, guardFile.path, UpdateInstallRules.backupURL(for: app).path]
    }

    /// Lancement de la version publiée seulement : un build de développement ou un aperçu ne se relance jamais seul.
    static func shouldWatch(arguments: [String], kind: BuildKind) -> Bool {
        let tools = ["--offscreen", "--status-diagnostic", "--window-context-probe"]
        return kind == .release && !arguments.contains(where: tools.contains)
    }

    /// Avant tout le reste du lancement : une version qui plante en démarrant est relancée, ou retirée si elle est à
    /// l'essai.
    static func start() {
        guard holdPipe == nil,
              shouldWatch(arguments: CommandLine.arguments, kind: BuildKind(info: Bundle.main.infoDictionary)) else { return }
        // Dossier de Wispad illisible : c'est justement un cas où il faut veiller.
        let folder = (try? AppPaths.supportDirectory()) ?? FileManager.default.temporaryDirectory
        let pipe = Pipe()
        let writing = pipe.fileHandleForWriting.fileDescriptor
        // Empêche le bout d'écriture d'être hérité par des sous-processus (ex. coffre de clés),
        // ce qui maintiendrait la veille bloquée même après un plantage de Wispad.
        _ = fcntl(writing, F_SETFD, FD_CLOEXEC)
        // Veille tuée : y écrire ne doit pas arrêter Wispad.
        _ = fcntl(writing, F_SETNOSIGPIPE, 1)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = arguments(pid: ProcessInfo.processInfo.processIdentifier, app: Bundle.main.bundleURL,
                                      guardFile: folder.appendingPathComponent(".relance-apres-plantage"))
        process.standardInput = pipe.fileHandleForReading
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return }
        try? pipe.fileHandleForReading.close()
        holdPipe = pipe
        if UpdateTrial.isOpen() { UpdateTrial.sign() }
    }

    /// Fermeture voulue (menu, mise à jour, fin de session) : la veille s'arrête sans rien relancer ni remettre.
    static func noteQuit() {
        guard let descriptor = holdPipe?.fileHandleForWriting.fileDescriptor else { return }
        _ = cleanEnd.withCString { write(descriptor, $0, strlen($0)) }
    }

    /// Nouvelle version à l'essai qui ne peut pas démarrer (base illisible) : elle s'arrête sans se dire fermée, et la
    /// veille remet l'ancienne. Rend la main hors d'un essai.
    static func giveUpTrial() {
        if holdPipe != nil, UpdateTrial.isOpen() { exit(1) }
    }
}
