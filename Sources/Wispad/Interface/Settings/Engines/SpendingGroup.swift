import SwiftUI
import WispadCore

/// Ce que les fournisseurs ont coûté sur 30 jours, et le crédit qui reste. Rien ne s'affiche quand tout se fait sur le Mac.
struct SpendingGroup: View {
    @Environment(AppModel.self) private var model
    @State private var spending: Spending?

    var body: some View {
        Group {
            if let spending, !spending.lines.isEmpty {
                SettingGroup(String(localized: "Ce que ça coûte"),
                             note: String(localized: "Sur 30 jours, d'après les tarifs publics. La facture du fournisseur fait foi.")) {
                    ForEach(spending.lines) { line in
                        row(line.title, line.detail, MoneyFormat.usd(line.usd))
                    }
                    if spending.lines.count > 1 {
                        row(String(localized: "En tout"), nil, MoneyFormat.usd(spending.total), strong: true)
                    }
                    balances
                }
            }
        }
        .task(id: model.usage.count) {
            let events = model.usage
            spending = await Task.detached { Spending.make(events) }.value
            guard spending?.lines.isEmpty == false else { return }
            await model.refreshBalancesIfStale()
        }
    }

    @ViewBuilder private var balances: some View {
        if let balance = model.deepSeekBalance { row(String(localized: "Crédit chez DeepSeek"), nil, balance) }
        if let billing = model.xaiBilling {
            row(String(localized: "Crédit chez xAI"), billing.daysLeft.map { String(localized: "Environ \($0) jours à ce rythme.") },
                MoneyFormat.price(billing.remainingUSD))
        }
        if let account = model.xaiAccount, account.blocked {
            SettingLine {
                HStack(spacing: 12) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Palette.caution)
                    SettingLabel(title: String(localized: "xAI refuse les dictées"), detail: String(localized: "Crédit épuisé ou plafond atteint."))
                    Spacer()
                    Link("Recharger", destination: account.billingURL).buttonStyle(.quiet)
                }
            }
        }
    }

    private func row(_ title: String, _ detail: String?, _ amount: String, strong: Bool = false) -> some View {
        SettingRow(title, detail) {
            Text(amount).font(.system(size: 13.5, weight: strong ? .semibold : .regular)).monospacedDigit()
        }
    }
}

/// Dépense par service : la voix et la relecture, chez chaque fournisseur.
struct Spending: Equatable, Sendable {
    struct Line: Identifiable, Equatable, Sendable {
        var isVoice: Bool
        var provider: String
        var usd: Double
        var seconds: Double
        var calls: Int
        var id: String { "\(isVoice)-\(provider)" }

        var title: String {
            isVoice ? String(localized: "Voix, \(provider)") : String(localized: "Relecture, \(provider)")
        }

        var detail: String {
            isVoice ? String(localized: "\(Duration.seconds(seconds).formatted(.units(allowed: [.hours, .minutes], width: .wide, maximumUnitCount: 2))) de parole")
                : String(localized: "\(calls) dictées relues")
        }
    }

    var lines: [Line]
    var total: Double { lines.reduce(0) { $0 + $1.usd } }

    static func make(_ events: [UsageEvent], now: Date = Date()) -> Spending {
        let start = now.addingTimeInterval(-30 * 86_400)
        var lines: [String: Line] = [:]
        for event in events where event.createdAt >= start && event.createdAt <= now {
            guard let usd = event.costUSD, usd > 0 else { continue }
            var line = Line(isVoice: event.api.isAudio, provider: event.api.provider, usd: 0, seconds: 0, calls: 0)
            line = lines[line.id] ?? line
            line.usd += usd
            // La réécoute transcrit la même parole une seconde fois : elle coûte, mais ne compte pas deux fois.
            if event.api == .xaiStreaming || event.api == .openAIStreaming { line.seconds += event.audioSeconds }
            line.calls += 1
            lines[line.id] = line
        }
        return Spending(lines: lines.values.sorted { $0.usd == $1.usd ? $0.id < $1.id : $0.usd > $1.usd })
    }
}
