import SwiftUI

/// Icône d'une app ou, si elle n'est plus sur ce Mac, sa première lettre.
struct AppBadge: View {
    @Environment(\.colorScheme) private var scheme
    var name: String?
    var bundleID: String?
    var size: CGFloat = 18

    var body: some View {
        if let icon = AppIcons.icon(bundleID: bundleID, size: size, dark: scheme == .dark) {
            Image(nsImage: icon).resizable().interpolation(.high).frame(width: size, height: size)
        } else {
            RoundedRectangle(cornerRadius: size * 0.26, style: .continuous)
                .fill(.primary.opacity(0.09))
                .overlay { Text(name?.prefix(1).uppercased() ?? "?").font(.system(size: size * 0.52, weight: .bold)).foregroundStyle(.secondary) }
                .frame(width: size * 0.86, height: size * 0.86)
                .frame(width: size, height: size)
        }
    }
}
