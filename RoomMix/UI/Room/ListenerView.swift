import SwiftUI

/// Слушатель в центре комнаты. С датчиками головы - стрелка направления взгляда
/// (вверх = экран), двойной клик делает текущее направление "вперёд".
struct ListenerView: View {
    let store: AppAudioStore

    var body: some View {
        let tracker = store.headTracker
        if tracker.isConnected {
            // "К голове": сцена едет вместе с головой, относительно неё голова всегда смотрит вверх.
            let yaw = store.sceneAnchor == .screen ? tracker.displayYaw : 0
            Image(systemName: "location.north.fill")
                .font(.title2)
                .foregroundStyle(.secondary)
                .rotationEffect(.degrees(yaw))
                .contentShape(.circle)
                .onTapGesture(count: 2) { tracker.recenter() }
                .help("Направление головы · двойной клик - считать его направлением на экран")
                .accessibilityLabel("Вы")
                .accessibilityValue(String(format: "поворот %.0f°", yaw))
                .accessibilityAction(named: "Центрировать") { tracker.recenter() }
        } else {
            Image(systemName: "person.fill")
                .font(.title2)
                .foregroundStyle(.secondary)
                .accessibilityLabel("Вы")
        }
    }
}
