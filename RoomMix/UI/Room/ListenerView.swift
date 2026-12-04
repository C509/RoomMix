import SwiftUI

/// Слушатель в центре комнаты: голова сверху и мягкий конус взгляда (вверх = экран).
/// С датчиками головы конус поворачивается за головой, двойной клик делает текущее направление "вперёд".
struct ListenerView: View {
    let store: AppAudioStore

    /// Радиус конуса взгляда и его половинный угол.
    private static let coneRadius: CGFloat = 46
    private static let coneHalfAngle: Double = 32
    private static let headSize: CGFloat = 16

    var body: some View {
        let tracker = store.headTracker
        // "К голове": сцена едет вместе с головой, относительно неё голова всегда смотрит вверх.
        let yaw = tracker.isConnected && store.sceneAnchor == .screen ? tracker.displayYaw : 0
        let listener = ZStack {
            ViewCone(halfAngle: .degrees(Self.coneHalfAngle))
                .fill(RadialGradient(
                    colors: [Color.secondary.opacity(0.35), Color.secondary.opacity(0)],
                    center: .center, startRadius: Self.headSize / 2, endRadius: Self.coneRadius
                ))
                .frame(width: Self.coneRadius * 2, height: Self.coneRadius * 2)
                .rotationEffect(.degrees(yaw))
                .animation(.smooth(duration: 0.15), value: yaw)
            Circle()
                .fill(.secondary)
                .frame(width: Self.headSize, height: Self.headSize)
                .overlay { Circle().strokeBorder(.background, lineWidth: 2) }
                .shadow(color: .black.opacity(0.2), radius: 1, y: 1)
        }
        .frame(width: Self.coneRadius * 2, height: Self.coneRadius * 2)

        if tracker.isConnected {
            listener
                // Двойной клик - по голове, не по всему конусу: конус лежит под иконками рядом со слушателем.
                .overlay {
                    Circle()
                        .fill(.clear)
                        .frame(width: Self.headSize + Spacing.m, height: Self.headSize + Spacing.m)
                        .contentShape(.circle)
                        .onTapGesture(count: 2) { tracker.recenter() }
                        .help("Направление головы · двойной клик - считать его направлением на экран")
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Вы")
                .accessibilityValue(yaw == 0
                    ? "смотрите на экран"
                    : "голова повёрнута на \(Int(abs(yaw).rounded()))° \(yaw > 0 ? "вправо" : "влево")")
                .accessibilityAction(named: "Сбросить положение головы") { tracker.recenter() }
        } else {
            listener
                .allowsHitTesting(false)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Вы")
                .accessibilityValue("смотрите на экран")
        }
    }
}

/// Сектор круга из центра, направленный вверх.
private struct ViewCone: Shape {
    let halfAngle: Angle

    func path(in rect: CGRect) -> Path {
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let up = Angle.degrees(-90)
        var path = Path()
        path.move(to: center)
        path.addArc(
            center: center, radius: min(rect.width, rect.height) / 2,
            startAngle: up - halfAngle, endAngle: up + halfAngle, clockwise: false
        )
        path.closeSubpath()
        return path
    }
}
