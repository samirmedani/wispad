import SwiftUI

/// Petit mot de confirmation en bas de la fenêtre (« Texte copié »), dans la même laque que la bulle de dictée.
struct Toast: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var shown: String?

    var body: some View {
        ZStack {
            if let shown {
                Text(shown)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)
                    .lineLimit(3)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 11)
                    .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(Palette.ink))
                    .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(.white.opacity(0.12), lineWidth: 1))
                    .shadow(color: .black.opacity(0.22), radius: 18, y: 8)
                    .frame(maxWidth: 440)
                    .padding(.bottom, 22)
                    .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity).combined(with: .scale(scale: 0.94)))
                    .onTapGesture { dismiss() }
                    .accessibilityAddTraits(.isStaticText)
            }
        }
        .animation(reduceMotion ? Motion.fade : Motion.settle, value: shown)
        .task(id: model.statusBanner) {
            guard let banner = model.statusBanner else {
                shown = nil
                return
            }
            shown = banner
            AccessibilityNotification.Announcement(banner).post()
            // Le temps de lire : deux secondes et demie, puis un peu plus pour une phrase longue.
            try? await Task.sleep(for: .seconds(2.5 + Double(min(120, banner.count)) * 0.03))
            guard !Task.isCancelled, model.statusBanner == banner else { return }
            dismiss()
        }
    }

    private func dismiss() {
        shown = nil
        model.statusBanner = nil
    }
}
