import SwiftUI

/// Un volet : la même page de papier que le journal, un titre, puis des groupes de lignes.
struct SettingsPage<Content: View>: View {
    var pane: SettingsPane
    var subtitle: String?
    @ViewBuilder var content: Content

    var body: some View {
        Page(width: 600) {
            VStack(alignment: .leading, spacing: 34) {
                PageTitle(title: pane.title, subtitle: subtitle)
                content
            }
        }
    }
}

/// Un groupe de réglages : un titre, et des lignes séparées par un filet.
struct SettingGroup<Content: View>: View {
    var title: String?
    var note: String?
    @ViewBuilder var content: Content

    init(_ title: String? = nil, note: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.note = note
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let title {
                Text(title)
                    .font(.display(15, .semibold))
                    .accessibilityAddTraits(.isHeader)
                    .padding(.bottom, note == nil ? 10 : 3)
            }
            if let note {
                Text(note)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.bottom, 10)
            }
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Une ligne : ce qu'elle règle, ce que ça change, et la commande à droite.
struct SettingRow<Control: View>: View {
    var title: String
    var detail: String?
    @ViewBuilder var control: Control

    init(_ title: String, _ detail: String? = nil, @ViewBuilder control: () -> Control) {
        self.title = title
        self.detail = detail
        self.control = control()
    }

    var body: some View {
        SettingLine {
            HStack(spacing: 20) {
                SettingLabel(title: title, detail: detail).frame(maxWidth: .infinity, alignment: .leading)
                control.labelsHidden().fixedSize()
            }
        }
    }
}

struct SettingToggle: View {
    var title: String
    var detail: String?
    @Binding var isOn: Bool

    init(_ title: String, _ detail: String? = nil, isOn: Binding<Bool>) {
        self.title = title
        self.detail = detail
        _isOn = isOn
    }

    var body: some View {
        SettingLine {
            Toggle(isOn: $isOn) {
                SettingLabel(title: title, detail: detail).frame(maxWidth: .infinity, alignment: .leading)
            }
            .toggleStyle(.switch)
            .controlSize(.small)
        }
    }
}

/// Un choix parmi quelques-uns, chacun avec sa phrase. Ce qui dépend de lui se range dessous, en retrait.
struct SettingChoice: View {
    static let indent: CGFloat = 30
    var title: String
    var detail: String?
    var isOn: Bool
    var choose: () -> Void

    init(_ title: String, _ detail: String? = nil, isOn: Bool, choose: @escaping () -> Void) {
        self.title = title
        self.detail = detail
        self.isOn = isOn
        self.choose = choose
    }

    var body: some View {
        SettingLine {
            Button(action: choose) {
                HStack(alignment: .top, spacing: 14) {
                    Circle()
                        .strokeBorder(isOn ? Palette.voice : .primary.opacity(0.28), lineWidth: isOn ? 5 : 1.5)
                        .frame(width: 16, height: 16)
                        .padding(.top, 1)
                    SettingLabel(title: title, detail: detail).frame(maxWidth: .infinity, alignment: .leading)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .animation(Motion.quick, value: isOn)
            .accessibilityAddTraits(isOn ? .isSelected : [])
        }
    }
}

/// Des réglages de plus, pour qui les cherche.
struct SettingMore: View {
    var title: String
    var show: () -> Void

    init(_ title: String, show: @escaping () -> Void) {
        self.title = title
        self.show = show
    }

    var body: some View {
        SettingLine {
            Button(action: show) {
                HStack(spacing: 6) {
                    Text(title)
                    Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold))
                }
                .font(.system(size: 12.5))
            }
            .buttonStyle(TextLinkStyle(color: .secondary))
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// Curseur avec sa valeur lue en clair. Le réglage n'est enregistré qu'une fois le curseur relâché.
struct SettingSlider: View {
    var title: String
    var detail: String?
    /// La valeur suit le curseur pendant le geste : l'écran montre l'effet en direct. À enregistrer dans `finished`.
    var isLive = false
    @Binding var value: Double
    var range: ClosedRange<Double>
    var step: Double
    var text: (Double) -> String
    var finished: () -> Void = {}
    @State private var draft: Double?
    @State private var isDragging = false

    var body: some View {
        SettingLine {
            HStack(spacing: 20) {
                SettingLabel(title: title, detail: detail).frame(maxWidth: .infinity, alignment: .leading)
                HStack(spacing: 10) {
                    Slider(value: Binding(get: { draft ?? value }, set: { move($0) }), in: range, step: step) { Text(title) } onEditingChanged: { editing in
                        isDragging = editing
                        guard !editing else { return }
                        if let draft { value = draft }
                        draft = nil
                        finished()
                    }
                    .labelsHidden()
                    .controlSize(.small)
                    .frame(width: 150)
                    .accessibilityValue(text(value))
                    Text(text(draft ?? value))
                        .font(.system(size: 12)).monospacedDigit()
                        .foregroundStyle(.secondary)
                        .frame(width: 92, alignment: .trailing)
                }
            }
        }
    }

    private func move(_ new: Double) {
        guard isDragging else {
            // Au clavier ou avec VoiceOver, chaque pas est un choix fini.
            value = new
            return finished()
        }
        if isLive { value = new } else { draft = new }
    }
}

/// Le filet et les marges communes à toutes les lignes.
struct SettingLine<Content: View>: View {
    @ViewBuilder var content: Content
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        VStack(spacing: 0) {
            Hairline()
            content
                .padding(.vertical, 12)
                .opacity(isEnabled ? 1 : 0.45)
        }
    }
}

struct SettingLabel: View {
    var title: String
    var detail: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.system(size: 13.5))
            if let detail {
                Text(detail)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

extension AppModel {
    /// Un réglage enregistré dès qu'il change ; `then` : ce que l'app doit refaire ensuite.
    func setting<Value: Equatable>(_ path: WritableKeyPath<AppSettings, Value>, then: @escaping @MainActor () -> Void = {}) -> Binding<Value> {
        Binding {
            self.settings[keyPath: path]
        } set: { value in
            guard self.settings[keyPath: path] != value else { return }
            self.settings[keyPath: path] = value
            self.saveSettings()
            then()
        }
    }
}
