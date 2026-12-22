import SwiftUI
import WispadCore

/// L'image à partager : un nombre, une ligne, le nom de Wispad. Rien de ce qui a été dicté n'y figure.
struct ShareCard: View {
    static let size = CGSize(width: 1_200, height: 630)
    var words: Int
    var saved: Double
    var values: [Double]

    var body: some View {
        ZStack(alignment: .topLeading) {
            Palette.voiceField
            ShareThread(values: values)
                .fill(.white)
                .frame(height: 230)
                .frame(maxHeight: .infinity, alignment: .bottom)
                .padding(.bottom, 116)
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline, spacing: 22) {
                    Text(words.formatted(.number.locale(appLocale))).font(.display(132, .heavy)).tracking(-4)
                    Text("mots").font(.display(52, .bold))
                }
                Text(saved >= 60 ? String(localized: "écrits à la voix, \(SavedTime.text(saved)) de moins qu'au clavier") : String(localized: "écrits à la voix"))
                    .font(.system(size: 32, weight: .medium))
                    .opacity(0.86)
            }
            .padding(.leading, 72)
            .padding(.top, 58)
            HStack(spacing: 16) {
                WispSymbol().fill(.white).frame(width: 52, height: 42)
                Text(verbatim: "wispad").font(.display(34, .heavy))
                Spacer()
                Text("Dictée vocale libre et gratuite pour Mac").font(.system(size: 24, weight: .medium)).opacity(0.86)
            }
            .padding(.horizontal, 72)
            .frame(maxHeight: .infinity, alignment: .bottom)
            .padding(.bottom, 48)
        }
        .foregroundStyle(.white)
        .frame(width: Self.size.width, height: Self.size.height)
        .clipped()
    }

    @MainActor func image() -> NSImage? {
        let renderer = ImageRenderer(content: self)
        renderer.scale = 2
        renderer.isOpaque = true
        return renderer.nsImage
    }
}

/// La courbe de la période, d'un bord à l'autre de l'image.
private struct ShareThread: Shape {
    var values: [Double]

    func path(in rect: CGRect) -> Path {
        let points = values.enumerated().map { ThreadChart.Point(id: $0.offset, value: $0.element, tick: "", detail: "") }
        guard points.count > 1 else { return Path() }
        return ThreadChart.stroke(points: points, in: CGSize(width: rect.width + 16, height: rect.height), weight: 5).path
            .offsetBy(dx: rect.minX - 8, dy: rect.minY)
    }
}

struct ShareStatistics: View {
    var stats: VoiceStatistics
    var typingWPM: Double

    var body: some View {
        IconButton("square.and.arrow.up", String(localized: "Partager ces chiffres en image"), size: 30) {
            let card = ShareCard(words: stats.words, saved: stats.savedSeconds(typingWordsPerMinute: typingWPM), values: stats.buckets.map { Double($0.words) })
            guard let image = card.image(), let window = NSApp.keyWindow, let view = window.contentView else { return }
            let place = view.convert(window.mouseLocationOutsideOfEventStream, from: nil)
            NSSharingServicePicker(items: [image]).show(relativeTo: CGRect(origin: place, size: CGSize(width: 1, height: 1)), of: view, preferredEdge: .minY)
        }
    }
}
