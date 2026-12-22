import Foundation
import WispadCore

/// Clés API : lecture, vérification, ajout, coupure.
extension AppModel {
    /// Attente maximale des clés par une dictée : un coffre qui ne répond plus ne retient jamais le raccourci.
    static let keyRefreshSeconds = 10.0

    /// Attente des clés par une dictée lancée pendant leur toute première lecture (lancement, relance après une
    /// mise à jour) : le micro écoute déjà, la dictée part dès qu'elles arrivent. Couvre tous les essais du coffre.
    static let firstKeysSeconds = 40.0

    /// Les clés du coffre n'ont encore jamais été lues et leur lecture est en cours : la clé n'est pas absente,
    /// elle arrive. La dictée ouvre le micro sans l'attendre.
    var keysArriving: Bool {
        settings.voiceSource == .online && dependencies.keyStore == .vault && keysLoadedAt == nil && keyRefresh != nil
            && (apiKey() ?? "").isEmpty
    }

    /// Relit les clés (fichier de l'app, ou coffre de secrets s'il est configuré).
    func refreshKeys() async {
        await startKeyRefresh().value
    }

    /// Relecture des clés, notée en cours dès son lancement et oubliée à sa fin.
    func startKeyRefresh() -> Task<Void, Never> {
        let token = UUID()
        let task = Task { @MainActor in
            keysReachable = await dependencies.refreshKeys()
            keyCommandToConfirm = dependencies.keyCommandToConfirm()
            keysLoadedAt = Date()
            if keyRefresh?.token == token { keyRefresh = nil }
        }
        keyRefresh = (token, task)
        return task
    }

    /// Nom d'une clé dans le coffre de secrets.
    func keyLocation(for account: String) -> String {
        APIKeys.Vault.names(for: account).first ?? account
    }

    /// Enregistre une clé et rafraîchit l'interface. Faux si l'enregistrement échoue.
    @discardableResult
    func storeKey(_ account: String, _ secret: String) async -> Bool {
        let value = secret.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, await dependencies.saveKey(account, value) else { return false }
        keysLoadedAt = Date()
        forgetHealth(account)
        return true
    }

    /// Clé changée, rallumée ou revérifiée : ses anciens échecs ne disent plus rien.
    private func forgetHealth(_ account: String) {
        if let api = CleanupProvider.of(account: account)?.api { health.clear(ServiceHealth.correction(api)) }
        if let provider = ProviderID(rawValue: account) { health.clear(ServiceHealth.voice(provider)) }
    }

    /// Supprime une clé de ce Mac (le coffre se gère avec son propre outil).
    @discardableResult
    func deleteKey(_ account: String) async -> Bool {
        guard dependencies.keyStore.allowsDeletion, await dependencies.deleteKey(account) else { return false }
        keysLoadedAt = Date()
        return true
    }

    /// Clé utilisable : enregistrée et pas coupée dans Moteurs.
    func hasKey(account: String) -> Bool {
        key(account) != nil
    }

    func hasKey(_ provider: ProviderID) -> Bool {
        hasKey(account: provider.rawValue)
    }

    /// Clé enregistrée, coupée ou non (liste des clés de Moteurs).
    func hasStoredKey(account: String) -> Bool {
        storedKey(account) != nil
    }

    /// Seule porte vers une clé à utiliser : une clé coupée dans Moteurs y est absente.
    func key(_ account: String) -> String? {
        guard isKeyEnabled(account) else { return nil }
        return storedKey(account)
    }

    /// Clé enregistrée, même coupée : pour l'afficher masquée ou la revérifier, jamais pour un appel.
    func storedKey(_ account: String) -> String? {
        // Le modèle local n'a pas de clé : son adresse en tient lieu, et elle vit dans les réglages.
        if account == CleanupModel.localAccount {
            return TextCleaner.localBase(settings.localModelURL) == nil ? nil : settings.localModelURL
        }
        _ = keysLoadedAt
        guard let value = dependencies.loadKey(account), !value.isEmpty else { return nil }
        return value
    }

    func isKeyEnabled(_ account: String) -> Bool {
        !settings.disabledKeys.contains(account)
    }

    /// Coupe ou rallume une clé. Coupée, elle reste enregistrée, mais aucun appel ne s'en sert.
    func setKeyEnabled(_ account: String, _ enabled: Bool) {
        guard isKeyEnabled(account) != enabled else { return }
        if enabled { settings.disabledKeys.remove(account) } else { settings.disabledKeys.insert(account) }
        saveSettings()
        guard enabled else { return }
        forgetHealth(account)
        settleRelays()
    }

    /// « xai-••••3f9a » : jamais la clé elle-même.
    func maskedKey(_ account: String) -> String {
        storedKey(account).map(APIKeyFormat.masked) ?? ""
    }

    func apiKey() -> String? {
        key(settings.provider.rawValue)
    }

    func hasAnyKey() -> Bool {
        ProviderID.allCases.contains { hasKey($0) }
    }

    /// Adresse gratuite qui confirme qu'une clé est acceptée ; nil si le compte n'en a pas.
    static func validationURL(for account: String) -> URL? {
        switch account {
        case APIKeys.xaiManagement: return URL(string: "https://management-api.x.ai/auth/management-keys/validation")
        default: return CleanupProvider.of(account: account)?.keyCheckURL
        }
    }

    /// Demande gratuite qui dit si le fournisseur accepte cette clé. Un compte sans adresse de vérification
    /// est accepté tel quel.
    private func check(_ key: String, account: String) async -> KeyCheck {
        guard let url = Self.validationURL(for: account) else { return .valid }
        var request = URLRequest(url: url)
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        AnthropicAPI.prepare(&request)
        request.timeoutInterval = 15
        do {
            return KeyCheck.from(httpStatus: try await dependencies.validateKey(request))
        } catch {
            return .offline
        }
    }

    /// Clé vérifiée mais pas enregistrée : une source distante se lit seulement, la clé s'ajoute avec son outil.
    private func saveFailure(_ account: String) -> String {
        if usesRemoteKeySource {
            return String(localized: "Ta source de clés se lit seulement : ajoute \(keyLocation(for: account)) dans ton gestionnaire, puis recharge.")
        }
        return String(localized: "Impossible d'enregistrer la clé \(dependencies.keyStore.place).")
    }

    /// Clés lues sur un serveur ou dans un gestionnaire de secrets choisi dans Moteurs (lecture seule).
    var usesRemoteKeySource: Bool {
        _ = keysLoadedAt
        return dependencies.keyStore == .vault && !APIKeys.Vault.canWrite && APIKeys.Vault.remoteCommand() != nil
    }

    /// Change la source des clés (« nil » : fichier de ce Mac), puis relit toutes les clés.
    func setRemoteKeySource(_ command: String?) async {
        let defaults = UserDefaults.standard
        if let command {
            KeyCommandApprovals.standard.accept(KeyCommand(kind: .remote, text: command))
            defaults.set("remote", forKey: "wispad.keystore")
            defaults.set(command, forKey: "wispad.remoteCommand")
        } else {
            defaults.removeObject(forKey: "wispad.keystore")
        }
        await rereadKeys()
    }

    /// « Autoriser » : la commande montrée, et elle seule, peut lire les clés.
    func acceptKeyCommand(_ command: KeyCommand) async {
        guard KeyCommandApprovals.standard.accept(command) else {
            keysMessage = String(localized: "Ton accord n'a pas pu être enregistré sur ce Mac.")
            return
        }
        await rereadKeys()
    }

    /// « Garder mes clés sur ce Mac » : la commande est oubliée, sans avoir été lancée.
    func refuseKeyCommand() async {
        let defaults = UserDefaults.standard
        ["wispad.keystore", "wispad.secretCommand", "wispad.remoteCommand"].forEach { defaults.removeObject(forKey: $0) }
        // Indiquée par une variable d'environnement, elle ne s'efface pas d'ici.
        if KeyStoreKind.detect() == .vault { defaults.set("file", forKey: "wispad.keystore") }
        await rereadKeys()
    }

    private func rereadKeys() async {
        keysReachable = await APIKeys.reconfigure()
        keyCommandToConfirm = dependencies.keyCommandToConfirm()
        keysLoadedAt = Date()
        settleRelays()
    }

    /// Revérifie chez le fournisseur une clé déjà enregistrée (accueil), sans la réécrire.
    func recheckStoredKey(_ account: String) async {
        guard let key = dependencies.loadKey(account), !key.isEmpty, !verifyingKeys.contains(account) else { return }
        verifyingKeys.insert(account)
        defer { verifyingKeys.remove(account) }
        keyChecks[account] = .verifying
        let result = await check(key, account: account)
        // Clé remplacée ou retirée pendant la vérification : ce résultat ne la concerne plus.
        guard dependencies.loadKey(account) == key else {
            keyChecks[account] = nil
            return
        }
        keyChecks[account] = result
        if result == .valid { forgetHealth(account) }
    }

    func removeKey(_ account: String) async {
        let removed = await deleteKey(account)
        if removed {
            keyChecks[account] = nil
            if settings.disabledKeys.remove(account) != nil { saveSettings() }
        }
        keysMessage = removed ? String(localized: "Clé \(APIKeys.title(account)) supprimée de ce Mac.") : String(localized: "Impossible de retirer la clé.")
    }

    /// Comptes à essayer pour cette clé, dans l'ordre. Vide : fournisseur à choisir, ou service non pris en charge.
    func candidateAccounts(for draft: String) -> [String] {
        switch APIKeyFormat.guess(draft) {
        case .account(let account): return [account]
        case .xai: return [ProviderID.xai.rawValue, APIKeys.xaiManagement]
        case .unsupported: return []
        case .unknown: return newKeyAccount.map { [$0] } ?? []
        }
    }

    /// Reconnaît le fournisseur de la clé collée, la vérifie chez lui seul, puis l'enregistre et l'active (elle
    /// remplace l'ancienne clé de ce compte). Une clé xAI refusée comme clé d'API est essayée comme clé de gestion,
    /// toujours chez xAI. Rien n'est enregistré sans vérification réussie, ni si la saisie change entre-temps.
    @discardableResult
    func addKey() async -> Bool {
        let draft = APIKeyFormat.normalize(newKeyDraft)
        guard !draft.isEmpty, !addingKey else { return false }
        if case .unsupported(let service) = APIKeyFormat.guess(draft) {
            keysMessage = String(localized: "Clé \(service) : Wispad ne s'en sert pas.")
            return false
        }
        let candidates = candidateAccounts(for: draft)
        guard let first = candidates.first else {
            keysMessage = String(localized: "Fournisseur non reconnu : choisis-le dans la liste.")
            return false
        }
        addingKey = true
        defer { addingKey = false }
        keysMessage = nil
        func unchanged() -> Bool { APIKeyFormat.normalize(newKeyDraft) == draft }
        var refusal: Int?
        for account in candidates {
            let result = await check(draft, account: account)
            guard unchanged() else { return false }
            switch result {
            case .valid:
                guard await dependencies.saveKey(account, draft) else {
                    keysMessage = saveFailure(account)
                    return false
                }
                keysLoadedAt = Date()
                keyChecks[account] = .valid
                forgetHealth(account)
                if settings.disabledKeys.remove(account) != nil { saveSettings() }
                newKeyDraft = ""
                newKeyAccount = nil
                keysMessage = String(localized: "Clé \(APIKeys.title(account)) ajoutée \(dependencies.keyStore.place).")
                return true
            case .rejected(let status):
                refusal = status
            case .offline:
                keysMessage = String(localized: "Réseau indisponible : clé non vérifiée, non enregistrée.")
                return false
            case .unverified(let status):
                keysMessage = String(localized: "Vérification impossible (HTTP \(status)) : clé non enregistrée.")
                return false
            case .missing, .verifying, .notSaved:
                return false
            }
        }
        keysMessage = String(localized: "Clé refusée par \(APIKeys.provider(first)) (HTTP \(refusal ?? 401)).")
        return false
    }
}
