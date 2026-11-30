import SwiftUI

/// Тонкая полоска уровня (0...1, уже в дБ-шкале и с затуханием).
struct LevelMeterView: View {
    let level: Float
    let isMuted: Bool

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(.quaternary)
                Capsule()
                    .fill(isMuted ? AnyShapeStyle(.secondary) : AnyShapeStyle(.tint))
                    .frame(width: proxy.size.width * CGFloat(level))
            }
        }
        .frame(height: 3)
        .accessibilityHidden(true)
    }
}
