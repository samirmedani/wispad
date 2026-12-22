import Foundation

public enum UsageKind: String, Sendable, CaseIterable {
    case development = "développement"
    case email
    case messaging = "messagerie"
    case social = "réseaux sociaux"
    case writing = "rédaction"
    case browser = "navigateur"
    case notes
    case other = "autre"
}

/// À quoi sert l'app où l'on dicte : le ton en dépend. Une app se reconnaît à son nom entier ou à son identifiant, jamais à un
/// bout de mot : « 1Password » n'est pas « Word ».
public enum UsageClassifier {
    /// Dans un navigateur, le titre de la fenêtre donne le site (« … / X », « Boîte de réception - Gmail ») : sa
    /// catégorie remplace « navigateur ». Le titre n'est ni enregistré ni journalisé.
    public static func classify(bundleIdentifier: String?, appName: String?, windowTitle: String? = nil) -> UsageKind {
        let kind = classifyApp(bundleIdentifier: bundleIdentifier, appName: appName)
        guard kind == .browser, let windowTitle else { return kind }
        return site(windowTitle) ?? kind
    }

    // MARK: - Apps

    static func classifyApp(bundleIdentifier: String?, appName: String?) -> UsageKind {
        let name = words(appName ?? "")
        // Le nom d'abord : un site installé comme une app porte l'identifiant de son navigateur.
        if let kind = names[name.joined(separator: " ")] ?? names[bare(name).joined(separator: " ")] { return kind }
        let bundle = (bundleIdentifier ?? "").lowercased()
        return bundles.first { bundle.hasPrefix($0.prefix) }?.kind ?? .other
    }

    /// Nom sans son éditeur ni sa version : « Microsoft Word », « Slack Beta », « iTerm2 ».
    private static func bare(_ name: [String]) -> [String] {
        var name = name
        while name.count > 1, let first = name.first, ["microsoft", "google", "apple", "mozilla"].contains(first) { name.removeFirst() }
        while name.count > 1, let last = name.last,
              ["beta", "alpha", "nightly", "canary", "insiders", "preview", "dev", "desktop", "app", "browser", "web"].contains(last)
                || last.allSatisfy(\.isNumber) { name.removeLast() }
        return name
    }

    private static func words(_ text: String) -> [String] {
        text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }

    private static let names: [String: UsageKind] = table([
        .email: ["mail", "outlook", "spark", "spark mail", "spark desktop", "thunderbird", "mimestream", "superhuman", "airmail", "canary mail",
                 "proton mail", "mailmate", "postbox", "missive", "fastmail", "gmail", "yahoo mail", "zoho mail", "hey"],
        .messaging: ["messages", "whatsapp", "whatsapp business", "telegram", "telegram lite", "discord", "discord ptb", "slack", "signal", "teams",
                     "teams classic", "messenger", "zoom", "zoom us", "skype", "mattermost", "element", "rocket chat", "wechat", "viber", "beeper",
                     "google chat", "facetime", "line", "imessage", "texts", "threema", "wire", "webex"],
        .social: ["x", "twitter", "linkedin", "reddit", "bluesky", "instagram", "facebook", "threads", "tiktok", "mastodon", "ivory", "mona", "ice cubes"],
        .development: ["xcode", "visual studio code", "code", "vscodium", "cursor", "windsurf", "zed", "nova", "sublime text", "sublime merge", "textmate",
                       "bbedit", "coteditor", "emacs", "macvim", "vimr", "neovide", "terminal", "iterm", "iterm2", "warp", "ghostty", "kitty", "alacritty",
                       "wezterm", "hyper", "tabby", "rio", "intellij idea", "pycharm", "webstorm", "phpstorm", "goland", "rubymine", "clion", "rider",
                       "datagrip", "rustrover", "fleet", "android studio", "github", "github desktop", "gitlab", "tower", "sourcetree", "gitkraken",
                       "fork", "postman", "insomnia", "docker", "tableplus", "rstudio", "positron", "eclipse", "claude code", "codex", "opencode", "t3 code",
                       "trae", "kiro", "antigravity", "conductor"],
        .notes: ["notes", "bear", "obsidian", "notion", "craft", "evernote", "onenote", "goodnotes", "notability", "joplin", "logseq", "standard notes",
                 "simplenote", "day one", "journal", "stickies", "roam research", "anytype", "capacities", "upnote", "noteplan", "drafts", "reflect",
                 "things", "things3", "todoist", "ticktick", "omnifocus", "reminders", "freeform", "keep", "google keep", "tana", "heptabase"],
        .writing: ["pages", "word", "ulysses", "typora", "ia writer", "scrivener", "scrivener 3", "textedit", "final draft", "libreoffice", "writer",
                   "openoffice", "onlyoffice", "wps office", "nisus writer pro", "mellel", "byword", "markedit", "google docs", "docs", "google sheets",
                   "google slides", "keynote", "powerpoint", "numbers", "excel", "overleaf", "wordpress", "dropbox paper"],
        .browser: ["safari", "safari technology preview", "chrome", "chrome for testing", "chromium", "firefox", "firefox developer edition", "arc", "dia",
                   "edge", "brave", "brave browser", "orion", "opera", "opera gx", "vivaldi", "zen", "librewolf", "tor browser", "duckduckgo", "comet",
                   "chatgpt atlas", "helium", "sigmaos"],
    ])

    private static func table(_ kinds: [UsageKind: [String]]) -> [String: UsageKind] {
        kinds.reduce(into: [:]) { table, entry in for name in entry.value { table[name] = entry.key } }
    }

    /// Pour une app dont le nom change avec la langue du Mac (« Notes » s'appelle « メモ »), ou d'une famille entière.
    private static let bundles: [(prefix: String, kind: UsageKind)] = [
        ("com.apple.mail", .email), ("com.microsoft.outlook", .email), ("com.readdle.smartemail", .email), ("com.readdle.spark", .email),
        ("com.apple.mobilesms", .messaging), ("com.apple.facetime", .messaging), ("net.whatsapp.", .messaging), ("ru.keepcoder.telegram", .messaging),
        ("com.tdesktop.telegram", .messaging), ("org.telegram.", .messaging), ("com.hnc.discord", .messaging), ("com.tinyspeck.slackmacgap", .messaging),
        ("org.whispersystems.signal", .messaging), ("com.microsoft.teams", .messaging), ("us.zoom.", .messaging), ("com.tencent.xinwechat", .messaging),
        ("jp.naver.line", .messaging), ("maccatalyst.com.atebits.tweetie", .social), ("com.twitter.", .social),
        ("com.apple.dt.", .development), ("com.apple.terminal", .development), ("com.microsoft.vscode", .development), ("com.vscodium", .development),
        ("com.jetbrains.", .development), ("com.google.android.studio", .development), ("com.googlecode.iterm2", .development),
        ("com.todesktop.230313mzl4w4u92", .development), ("com.exafunction.windsurf", .development), ("dev.zed.", .development),
        ("dev.warp.", .development), ("com.mitchellh.ghostty", .development), ("com.sublimetext.", .development), ("com.panic.nova", .development),
        ("com.apple.notes", .notes), ("com.apple.reminders", .notes), ("com.apple.stickies", .notes), ("com.apple.journal", .notes),
        ("com.apple.freeform", .notes), ("net.shinyfrog.bear", .notes), ("md.obsidian", .notes), ("notion.", .notes),
        ("com.apple.iwork.", .writing), ("com.apple.textedit", .writing), ("com.microsoft.word", .writing), ("com.microsoft.excel", .writing),
        ("com.microsoft.powerpoint", .writing), ("org.libreoffice.", .writing),
        ("com.apple.safari", .browser), ("com.google.chrome", .browser), ("org.chromium.", .browser), ("org.mozilla.firefox", .browser),
        ("company.thebrowser.", .browser), ("com.microsoft.edgemac", .browser), ("com.brave.browser", .browser), ("com.kagi.kagimacos", .browser),
        ("com.operasoftware.", .browser), ("com.vivaldi.", .browser), ("app.zen-browser.", .browser),
    ]

    // MARK: - Sites

    /// Catégorie d'un site d'après le titre de la page ; nil pour un site inconnu. Le nom du site y est seul entre deux
    /// séparateurs (« Budget - Google Docs ») : un article qui parle de Slack n'est pas Slack.
    static func site(_ title: String) -> UsageKind? {
        let line = " " + title.lowercased() + " "
        // X ne se reconnaît qu'à ses tournures : « Accueil / X », « Paul sur X : « … » / X ».
        if line.range(of: #"/ x(\s+[-–—|].*)?\s$|\s(on|sur|auf|en|su) x\s?:"#, options: .regularExpression) != nil { return .social }
        let parts = line.replacingOccurrences(of: #"\s[-–—|·•/:]\s|\s?::\s|:\s"#, with: "\n", options: .regularExpression)
            .split(separator: "\n")
            // Messages non lus, au début : « (3) WhatsApp ».
            .map { $0.replacingOccurrences(of: #"^\s*\(\d+\+?\)|[\s\u200B\u200E]+$"#, with: "", options: .regularExpression).trimmingCharacters(in: .whitespaces) }
        for part in parts {
            if let kind = sites[part] ?? openings.first(where: { part.hasPrefix($0.key) })?.value { return kind }
            // Messagerie d'une entreprise chez Google : « Boîte de réception - moi@exemple.fr - Exemple Mail ».
            if part.hasSuffix(" mail") { return .email }
            if part.range(of: #"^r/\w+$"#, options: .regularExpression) != nil { return .social }
        }
        return nil
    }

    private static let sites: [String: UsageKind] = table([
        .email: ["gmail", "outlook", "mail", "webmail", "fastmail", "superhuman", "mail icloud", "roundcube", "proton"],
        .messaging: ["discord", "whatsapp", "whatsapp web", "whatsapp business", "messenger", "telegram", "telegram web", "slack", "microsoft teams",
                     "google chat"],
        .social: ["x", "twitter", "linkedin", "reddit", "bluesky", "instagram", "facebook", "tiktok", "mastodon", "threads"],
        .writing: ["google docs", "google sheets", "google slides", "word", "microsoft word online", "excel", "powerpoint", "dropbox paper", "wordpress"],
        .notes: ["notion", "google keep", "evernote"],
        .development: ["github", "gitlab", "stack overflow", "codepen", "replit"],
    ])

    /// Sites dont le nom est suivi d'une formule : « Instagram photos et vidéos », « Overleaf, éditeur LaTeX en ligne ».
    private static let openings: [String: UsageKind] = [
        "instagram photo": .social, "reddit, ": .social, "roundcube webmail": .email, "overleaf": .writing, "mastodon.": .social,
    ]
}
