import Foundation
import WispadCore

/// Consommation des services en ligne et soldes des comptes.
extension AppModel {
    func reloadUsage() {
        do {
            let stored = try store.usageEvents()
            let storedIDs = Set(stored.map(\.id))
            pendingUsage = pendingUsage.filter { !storedIDs.contains($0.key) }
            usage = (stored + Array(pendingUsage.values)).sorted { $0.createdAt > $1.createdAt }
            usageLoadFailed = false
        } catch {
            usageLoadFailed = true
        }
    }

    func recordUsage(_ event: UsageEvent) {
        // Seul le second essai, sans le réglage de réflexion, a abouti : ce modèle n'en veut pas.
        if event.retryOf != nil, event.succeeded { refusedReasoning.insert(event.model) }
        guard !usage.contains(where: { $0.id == event.id }) || pendingUsage[event.id] != nil else { return }
        let recorded = save(pendingUsage[event.id] ?? event)
        usage.removeAll { $0.id == event.id }
        // Du plus récent au plus ancien, même quand deux dictées se chevauchent (un appel est daté de son début).
        usage.insert(recorded, at: usage.firstIndex { $0.createdAt <= recorded.createdAt } ?? usage.endIndex)
        // La base répond de nouveau : ce qui attendait s'écrit aussi.
        if pendingUsage[event.id] == nil { savePendingUsage() }
    }

    /// Appels comptés mais pas encore écrits (disque plein, base occupée) : réécrits avec l'appel suivant et chaque jour.
    func savePendingUsage() {
        guard !pendingUsage.isEmpty || usageLoadFailed else { return }
        for event in Array(pendingUsage.values) { _ = save(event) }
        reloadUsage()
    }

    /// Écrit un appel, ou le garde en attente. Déjà écrit par un autre chemin : la version de la base reste la référence.
    private func save(_ event: UsageEvent) -> UsageEvent {
        do {
            try store.insertUsage(event)
        } catch {
            guard let stored = (try? store.usageEvents())?.first(where: { $0.id == event.id }) else {
                pendingUsage[event.id] = event
                return event
            }
            pendingUsage.removeValue(forKey: event.id)
            return stored
        }
        pendingUsage.removeValue(forKey: event.id)
        return event
    }

    func refreshBalancesIfStale() async {
        if let loaded = balancesLoadedAt, Date().timeIntervalSince(loaded) < 300,
           keysLoadedAt.map({ $0 <= loaded }) ?? true { return }
        await refreshBalances()
    }

    /// Soldes réels chez les fournisseurs (appels gratuits, jamais journalisés). Une lecture interrompue (écran
    /// quitté entre-temps) ne remplace rien.
    func refreshBalances() async {
        let deepSeekKey = key(CleanupModel.deepSeekAccount) ?? ""
        let xaiKey = key(ProviderID.xai.rawValue) ?? ""
        let deepSeek = deepSeekKey.isEmpty ? nil : await BalanceProbe.deepSeek(key: deepSeekKey)
        let account = xaiKey.isEmpty ? nil : await BalanceProbe.xai(key: xaiKey)
        var billing: XAIBilling?
        if let account, let management = key(APIKeys.xaiManagement) {
            billing = await BalanceProbe.xaiBilling(managementKey: management, teamID: account.teamID)
        }
        guard !Task.isCancelled else { return }
        deepSeekBalance = deepSeek
        xaiAccount = account
        xaiBilling = billing
        balancesLoadedAt = Date()
    }

    /// Coût des services en ligne sur la période des statistiques.
    func onlineCost(span: VoiceStatistics.Span, now: Date = Date(), calendar: Calendar = .current) -> UsageSummary {
        let today = calendar.startOfDay(for: now)
        let start: Date? = switch span {
        case .week: calendar.date(byAdding: .day, value: -6, to: today)
        case .month: calendar.date(byAdding: .day, value: -29, to: today)
        case .year: calendar.date(byAdding: .month, value: -12, to: today)
        case .all: nil
        }
        // Du plus récent au plus ancien : la période est le début de la liste.
        let events = start.map { first in Array(usage.prefix { $0.createdAt >= first }) } ?? usage
        return UsageSummary.make(events: events)
    }
}
