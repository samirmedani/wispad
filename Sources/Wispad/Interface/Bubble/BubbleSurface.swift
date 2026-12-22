import SwiftUI

/// Mouvements de la bulle : là dès l'appui, partie dès que le texte est écrit.
enum BubbleMotion {
    static let appear = Animation.spring(response: 0.2, dampingFraction: 0.84)
    static let disappear = Animation.spring(response: 0.22, dampingFraction: 1)
    static let morph = Animation.spring(response: 0.34, dampingFraction: 0.86)
}

/// Laque noire de la bulle : opaque, donc lisible sur tous les fonds et sans calcul de flou, avec un filet de lumière
/// en haut, comme une touche de machine à écrire.
struct BubbleSurface: ViewModifier {
    @Environment(\.colorSchemeContrast) private var contrast
    var cornerRadius: CGFloat

    static let shadowRadius: CGFloat = 14
    static let shadowOffset: CGFloat = 6

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        content
            .clipShape(shape)
            .background {
                shape.fill(LinearGradient(colors: [Color(.displayP3, red: 0.135, green: 0.125, blue: 0.12), Palette.ink],
                                          startPoint: .top, endPoint: .bottom))
                    .shadow(color: .black.opacity(0.34), radius: Self.shadowRadius, y: Self.shadowOffset)
            }
            .overlay {
                shape.strokeBorder(LinearGradient(stops: [
                    .init(color: .white.opacity(contrast == .increased ? 0.6 : 0.26), location: 0),
                    .init(color: .white.opacity(contrast == .increased ? 0.5 : 0.07), location: 0.5),
                    .init(color: .white.opacity(contrast == .increased ? 0.6 : 0.1), location: 1),
                ], startPoint: .top, endPoint: .bottom), lineWidth: 0.75)
                .allowsHitTesting(false)
            }
            .environment(\.colorScheme, .dark)
    }
}

/// La bulle naît du curseur et y retourne : elle s'ouvre depuis un trait vertical.
struct BubbleBirth: ViewModifier, Animatable {
    nonisolated var progress: CGFloat

    nonisolated var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func body(content: Content) -> some View {
        let progress = progress
        content.visualEffect { effect, proxy in
            let caret: CGFloat = 10
            let width = max(proxy.size.width, caret)
            let open = max(0, progress)
            return effect
                .scaleEffect(CGSize(width: caret / width + (1 - caret / width) * open, height: 0.62 + 0.38 * open), anchor: .center)
                .opacity(Double(min(1, open * 2.4)))
        }
    }
}

extension AnyTransition {
    static var bubbleBirth: AnyTransition {
        .modifier(active: BubbleBirth(progress: 0), identity: BubbleBirth(progress: 1))
    }
}

extension EnvironmentValues {
    /// Mouvement réduit de la bulle (réglage de macOS, ou aperçu).
    @Entry var bubbleReduceMotion = false
}
