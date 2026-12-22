import AppKit
import SwiftUI
import WispadCore

/// Les gestes à faire, qui restent sous les yeux pendant que Réglages Système recouvre Wispad. Ne prend jamais le clavier.
@MainActor
final class GuidePanel {
    static let shared = GuidePanel()
    private var panel: NSPanel?
    private var watch: Task<Void, Never>?

    /// - Parameter isDone: lu chaque seconde hors du fil principal ; vrai, l'aide-mémoire se retire.
    func show(_ steps: [LocalizedStringKey], isDone: @escaping @Sendable () -> Bool) {
        close()
        let panel = Self.make(GuideCard(steps: steps) { [weak self] in self?.close() })
        self.panel = panel
        panel.orderFrontRegardless()
        watch = Task { [weak self] in
            var opened = false
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                let settings = !NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.systempreferences").isEmpty
                opened = opened || settings
                // Accordé, ou Réglages Système quitté : plus rien à expliquer.
                if await Task.detached(operation: isDone).value || (opened && !settings) { break }
            }
            if !Task.isCancelled { self?.close() }
        }
    }

    func close() {
        watch?.cancel()
        watch = nil
        panel?.orderOut(nil)
        panel = nil
    }

    /// En bas à droite : Réglages Système s'ouvre au centre, et ses boutons y restent libres.
    static func frame(of size: CGSize, in screen: CGRect) -> CGRect {
        CGRect(x: screen.maxX - size.width - 16, y: screen.minY + 16, width: size.width, height: size.height)
    }

    private static func make(_ card: GuideCard) -> NSPanel {
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        let host = NSHostingView(rootView: card)
        panel.contentView = host
        panel.setFrame(frame(of: host.fittingSize, in: (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame ?? .zero), display: false)
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.backgroundColor = .clear
        panel.isOpaque = false
        // La carte porte son ombre : celle de macOS s'ajouterait en liseré autour d'elle.
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.isMovableByWindowBackground = true
        return panel
    }
}

struct GuideCard: View {
    var steps: [LocalizedStringKey]
    var close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                WispSymbol().frame(width: 19, height: 15).foregroundStyle(Palette.voice).accessibilityHidden(true)
                Text("Dans Réglages Système").font(.display(14, .semibold)).foregroundStyle(Palette.title)
                Spacer()
                Button("Fermer", systemImage: "xmark", action: close)
                    .labelStyle(.iconOnly)
                    .buttonStyle(.plain)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            GuideSteps(steps: steps)
        }
        .padding(18)
        .frame(width: 316)
        .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Palette.sheet))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Palette.hairline))
        .shadow(color: .black.opacity(0.18), radius: 14, y: 5)
        .padding(20)
    }
}
