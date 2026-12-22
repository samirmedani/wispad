import LocalVoice
import SwiftUI

/// Proposé une fois à qui dictait déjà en ligne : garder sa voix sur ce Mac. Une fois accepté, dit où en est le modèle.
struct VoiceOffer: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if model.settings.voiceMovesHere {
            tinted {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Ta voix s'installe sur ce Mac").font(.system(size: 13, weight: .semibold))
                    VoiceModelStatus()
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        } else if model.offersVoiceHere {
            tinted {
                HStack(spacing: 14) {
                    WispSymbol().fill(Palette.voice).frame(width: 25, height: 20).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Ta voix peut maintenant rester sur ce Mac").font(.system(size: 13, weight: .semibold))
                        Text("Gratuit, sans connexion : elle n'est plus envoyée à \(model.settings.provider.displayName). Il faut \(model.chosenVoiceModel.size) sur ton disque.")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 12)
                    Button("Plus tard") { answer { model.declineVoiceHere() } }.buttonStyle(.quiet)
                    Button("Passer sur ce Mac") { answer { model.chooseVoiceSource(.mac) } }.buttonStyle(InkButtonStyle(compact: true))
                }
            }
        }
    }

    private func answer(_ choose: () -> Void) {
        withAnimation(reduceMotion ? Motion.fade : Motion.settle, choose)
    }

    private func tinted(@ViewBuilder _ content: () -> some View) -> some View {
        content()
            .padding(.leading, 16)
            .padding(.trailing, 12)
            .padding(.vertical, 12)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Palette.voice.opacity(0.08)))
    }
}
