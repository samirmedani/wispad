import Foundation

public enum InsertionStatus: String, Sendable, Codable {
    case transcriptionFailed = "transcription_failed"
    case pending
    case pasteSent = "paste_sent"
    case inserted
    case failed
    case refusedSecure = "refused_secure"
    /// Collage parti dans le vide : aucun champ de texte n'avait le focus.
    case noTarget = "no_target"
    case cancelled

    /// Le texte est parti dans un champ : inséré et confirmé, ou ⌘V envoyé sans confirmation possible.
    /// Une dictée comme « Coller la dernière dictée » se termine alors de la même façon.
    public var delivered: Bool {
        self == .inserted || self == .pasteSent
    }
}

public enum InsertionRoute: Equatable, Sendable {
    /// Collage dans l'app cible, comme un Cmd+V de l'utilisateur. Le texte reste dans l'historique.
    case paste
    case refuseSecure
    case keepOnly
}

public enum InsertionPlanner {
    /// Le collage ne dépend pas d'un champ visible via l'accessibilité : les apps Electron
    /// (Claude, Slack, VS Code…) n'en exposent souvent aucun, surtout au premier usage.
    public static func route(isSecureField: Bool, secureInputActive: Bool, accessibilityTrusted: Bool) -> InsertionRoute {
        if isSecureField || secureInputActive { return .refuseSecure }
        if !accessibilityTrusted { return .keepOnly }
        return .paste
    }
}

public enum InsertionCheck {
    /// Comparer l'édition complète au curseur couvre aussi une sélection remplacée dont le début ne change pas.
    /// Les transformations typographiques de l'éditeur ne sont pas des échecs d'insertion.
    public static func matchesReplacement(before: String?, selection: NSRange?, after: String?, inserted: String) -> Bool {
        guard let before, let selection, let after,
              selection.location >= 0, selection.length >= 0,
              selection.location <= (before as NSString).length,
              selection.length <= (before as NSString).length - selection.location else { return false }
        let expected = (before as NSString).replacingCharacters(in: selection, with: inserted)
        if expected == after { return true }
        // Pour un texte composé uniquement de ponctuation, seule l'égalité exacte ci-dessus fait foi.
        return !normalize(inserted).isEmpty && normalize(expected) == normalize(after)
    }

    /// Vrai seulement si la valeur du champ a changé et contient une fois de plus le début du texte collé.
    /// Seuls les lettres et les chiffres comptent : les éditeurs riches (Claude, ChatGPT dans Chrome) réécrivent
    /// espaces, apostrophes, tirets de liste et retours à la ligne.
    public static func confirms(before: String?, after: String?, inserted text: String) -> Bool {
        guard let after, after != before else { return false }
        let probe = String(normalize(text).prefix(40))
        guard !probe.isEmpty else { return false }
        return occurrences(of: probe, in: normalize(after)) > occurrences(of: probe, in: normalize(before ?? ""))
    }

    /// Repli quand `AXValue` reste vide ou figé dans un éditeur riche (Electron, contenteditable) alors que le texte
    /// juste avant le curseur (`AXStringForRange`, 32 caractères au plus) se met à jour : vrai si cet extrait a changé
    /// et se termine par la fin du texte collé (typographie normalisée).
    public static func confirmsBeforeCursor(before: String?, after: String?, inserted text: String) -> Bool {
        guard let after, after != before else { return false }
        let normalizedInserted = normalize(text)
        guard !normalizedInserted.isEmpty else { return false }
        let probe = String(normalizedInserted.suffix(24))
        let normalizedAfter = normalize(after)
        guard normalizedAfter.hasSuffix(probe) else { return false }
        let normalizedBefore = normalize(before ?? "")
        return normalizedAfter != normalizedBefore
    }

    private static func normalize(_ value: String) -> String {
        String(value.lowercased().filter { $0.isLetter || $0.isNumber })
    }

    private static func occurrences(of probe: String, in text: String) -> Int {
        var count = 0
        var searchRange = text.startIndex..<text.endIndex
        while let found = text.range(of: probe, range: searchRange) {
            count += 1
            searchRange = found.upperBound..<text.endIndex
        }
        return count
    }
}

/// Nature de l'élément qui a le focus au moment du collage, lue dans l'arbre d'accessibilité.
public enum FocusedFieldKind: Equatable, Sendable {
    /// Champ où l'on écrit : rôle de texte ou curseur de texte exposé.
    case text
    /// Élément où l'on n'écrit sûrement pas (liste, bouton, menu… ou rien de lisible dans le Finder).
    case notText
    /// Impossible de conclure : rien de lisible, ou un conteneur (groupe, fenêtre, zone web, canevas) qui peut
    /// cacher un éditeur. Les apps Electron, les terminaux GPU et les éditeurs dessinés en sont souvent là.
    case unknown
}

public enum FocusedField {
    static let textRoles: Set<String> = ["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField"]
    /// Rôles qui ne reçoivent jamais de texte collé. Pas de tableau ni de cellule (tableurs), pas de groupe (éditeurs
    /// dessinés, champs web) : dans le doute, le collage reste « envoyé ». Une fenêtre lue comme telle, si : c'est ce
    /// qu'une app native annonce quand aucun champ n'a le focus (mesuré le 6 novembre 2026 ; ⌘V partait dans le vide,
    /// et le clic suivant dans un champ ne recevait rien). Une app Electron illisible, elle, n'annonce rien.
    static let nonTextRoles: Set<String> = [
        "AXList", "AXOutline", "AXBrowser", "AXButton", "AXImage", "AXLink", "AXMenu", "AXMenuBar", "AXMenuItem",
        "AXMenuBarItem", "AXMenuButton", "AXCheckBox", "AXRadioButton", "AXPopUpButton", "AXSlider", "AXTabGroup",
        "AXToolbar", "AXDisclosureTriangle", "AXIncrementor", "AXColorWell", "AXDockItem", "AXWindow",
    ]
    /// Apps sans saisie de texte hors de leurs champs (renommer, rechercher) : le bureau et les fenêtres du Finder.
    static let textlessApps: Set<String> = ["com.apple.finder"]
    /// Page web elle-même (Chrome, apps Electron), hors de tout champ. Chrome lui prête un curseur de texte même quand
    /// rien n'y est modifiable (mesuré le 5 novembre 2026) : ce curseur seul ne fait pas un champ.
    public static let pageRole = "AXWebArea"

    /// `role` : nil quand aucun élément n'a le focus (ou qu'il n'a pas pu être lu).
    /// `editable` : l'élément se déclare modifiable (valeur modifiable ou ancêtre modifiable) ; lu seulement quand
    /// `needsEditableCheck` le demande. Une page lisible qui annonce un curseur sans être modifiable n'est pas un champ :
    /// on n'y écrit pas. Pareil pour un lien, un bouton ou une liste de la page auquel Chrome prête un curseur.
    /// Une page sans curseur reste indécise : son arbre d'accessibilité n'est peut-être pas encore ouvert.
    /// `web` : élément d'une page web (`isWebContainer`).
    public static func kind(role: String?, subrole: String? = nil, hasTextCursor: Bool, editable: Bool = false,
                            web: Bool = false, bundleID: String?) -> FocusedFieldKind {
        if role == pageRole, !editable { return hasTextCursor ? .notText : .unknown }
        if hasTextCursor, let role, nonTextRoles.contains(role), !editable { return .notText }
        if isWebContainer(role: role, subrole: subrole, hasTextCursor: hasTextCursor, editable: editable, web: web) {
            return .unknown
        }
        if hasTextCursor { return .text }
        if let role, textRoles.contains(role) { return .text }
        if let subrole, textRoles.contains(subrole) { return .text }
        if let bundleID, textlessApps.contains(bundleID) { return .notText }
        guard let role else { return .unknown }
        return nonTextRoles.contains(role) ? .notText : .unknown
    }

    /// Le curseur seul ne suffit pas à juger l'élément : la page elle-même, ou tout ce qui n'a pas un rôle de texte
    /// (lien, bouton, liste, conversation) et annonce un curseur, parce que Chrome en prête un à chaque élément de la
    /// page (lien cliqué sur X le 17 novembre 2026, conversation de T3 Code le 16 décembre 2026). Il faut alors lire
    /// s'il se déclare modifiable.
    public static func needsEditableCheck(role: String?, hasTextCursor: Bool) -> Bool {
        guard let role else { return false }
        return role == pageRole || (hasTextCursor && !textRoles.contains(role))
    }

    /// Conteneur d'une page web (conversation, message, panneau) qui annonce un curseur sans être modifiable. Mesuré le
    /// 16 décembre 2026 : dans T3 Code et dans Chrome, chaque élément de la page en annonce un. Ce n'est pas un champ,
    /// mais la page peut encore traiter le collage elle-même (tableur, éditeur dessiné, message redirigé) : la nature
    /// reste indécise, le champ probable est cherché avec une preuve forte, et sans lui ⌘V part comme avant.
    /// Les apps natives ne sont pas concernées : un éditeur dessiné par l'app y annonce un curseur à bon droit.
    public static func isWebContainer(role: String?, subrole: String? = nil, hasTextCursor: Bool, editable: Bool,
                                      web: Bool) -> Bool {
        guard web, hasTextCursor, !editable, let role, role != pageRole, !textRoles.contains(role),
              !nonTextRoles.contains(role) else { return false }
        return subrole.map { !textRoles.contains($0) } ?? true
    }

    /// Faut-il lire si l'élément appartient à une page web ? Seulement hors des rôles de texte : un champ reste un champ.
    public static func needsWebCheck(role: String?) -> Bool {
        guard let role else { return false }
        return !textRoles.contains(role)
    }

    /// Focus dans une page web (Chrome, apps Electron) mais hors de tout champ : la page elle-même, ou un lien, un
    /// bouton, une liste, une conversation de la page. La page peut encore prendre ⌘V et l'envoyer vers sa zone de
    /// message (beaucoup d'apps de discussion le font) : ⌘V y part, et s'il n'est jamais lu, le texte attend un champ.
    /// Mesuré le 16 décembre 2026 : deux dictées dans T3 Code et Chrome finissaient en « Clique dans un champ » en
    /// 2 ms, sans qu'aucun ⌘V soit envoyé.
    public static func isWebPageFocus(role: String?, subrole: String? = nil, editable: Bool, web: Bool) -> Bool {
        guard let role, !editable, !textRoles.contains(role) else { return false }
        if let subrole, textRoles.contains(subrole) { return false }
        return role == pageRole || web
    }

    /// Une lecture inchangée peut être un instantané AX en retard : elle ne prouve pas l'échec d'un envoi.
    /// Sans preuve d'insertion, conserver le statut incertain et l'accès au texte.
    public static func status(confirmed: Bool, kinds: [FocusedFieldKind]) -> InsertionStatus {
        if confirmed { return .inserted }
        if kinds.contains(.notText), !kinds.contains(.text) { return .noTarget }
        return .pasteSent
    }
}
