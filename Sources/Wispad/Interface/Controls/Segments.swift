import SwiftUI

/// Choix court entre deux et cinq options, posé sur le papier : le choix actif est en encre pleine.
struct Segments<Value: Hashable>: View {
    @Binding var selection: Value
    var options: [Value]
    var title: (Value) -> String
    @Namespace private var space
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options, id: \.self) { option in
                let isOn = option == selection
                Button {
                    withAnimation(reduceMotion ? nil : Motion.quick) { selection = option }
                } label: {
                    Text(title(option))
                        .font(.system(size: 12, weight: isOn ? .semibold : .medium))
                        .foregroundStyle(isOn ? (scheme == .dark ? Palette.ink : .white) : .primary.opacity(0.66))
                        .lineLimit(1)
                        .fixedSize()
                        .padding(.horizontal, 12)
                        .frame(height: 26)
                        .background {
                            if isOn {
                                Capsule().fill(scheme == .dark ? .white : Palette.ink).matchedGeometryEffect(id: "choix", in: space)
                            }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isOn ? .isSelected : [])
            }
        }
        .padding(2)
        .background(Capsule().fill(.primary.opacity(0.06)))
    }
}
