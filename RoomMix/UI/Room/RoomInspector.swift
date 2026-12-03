import SwiftUI

/// Инспектор окна "Комната": выбранный источник (высота, "Фон", препятствие) и помещение.
/// То же доступно на канвасе (колесо мыши, контекстное меню), здесь - явно.
struct RoomInspector: View {
    let store: AppAudioStore
    let selection: String?

    var body: some View {
        @Bindable var store = store
        Form {
            Section("Источник") {
                SourceSection(store: store, selection: selection)
            }
            Section("Помещение") {
                Picker("Помещение", selection: $store.roomPreset) {
                    ForEach(RoomPreset.allCases) { preset in Text(preset.title).tag(preset) }
                }
                .labelsHidden()
                .help("Помещение: реверберация и дальность «Фона»")
            }
            .disabled(!store.isHeadphones)
        }
        .formStyle(.grouped)
    }
}

private struct SourceSection: View {
    let store: AppAudioStore
    let selection: String?

    var body: some View {
        if let source = store.sources.first(where: { $0.id == selection }),
           let channel = store.channel(for: source) {
            LabeledContent {
                Text(source.name).lineLimit(1)
            } label: {
                Image(nsImage: AppIconCache.shared.icon(for: source))
                    .resizable()
                    .frame(width: 20, height: 20)
                    .accessibilityHidden(true)
            }
            if channel.prefersRoom {
                RoomSourceControls(store: store, channel: channel)
                    .disabled(!store.isHeadphones)
            } else {
                Button("Поместить в комнату") { store.setRoom(true, for: channel) }
                    .disabled(!store.isHeadphones)
            }
        } else {
            Text("Выберите источник в списке или на плане комнаты")
                .foregroundStyle(.secondary)
        }
    }
}

private struct RoomSourceControls: View {
    let store: AppAudioStore
    let channel: MixerChannel

    var body: some View {
        let height = channel.position?.y ?? 0
        Stepper(value: Binding(
            get: { height },
            set: { newValue in
                guard var position = channel.position else { return }
                let steps = newValue > height ? 1 : -1
                position.y = RoomGeometry.height(height, steppedBy: steps)
                channel.position = position
            }
        ), in: RoomGeometry.minHeight...RoomGeometry.maxHeight, step: RoomGeometry.heightStep) {
            LabeledContent("Высота", value: Self.heightLabel(height))
        }
        .help("Ниже / выше уровня ушей. На плане - колесо мыши над иконкой.")

        Toggle("Фон", isOn: Binding(get: { channel.isBackground }, set: { store.setBackground($0, for: channel) }))
            .help("Источник уходит назад-вбок за критическое расстояние, приглушаются верха и пики")

        Picker("Препятствие", selection: Binding(get: { channel.barrier }, set: { channel.barrier = $0 })) {
            Text("Нет").tag(AcousticsModel.Barrier.none)
            Text("Предмет").tag(AcousticsModel.Barrier.object)
            Text("За стеной").tag(AcousticsModel.Barrier.wall)
        }

        Button("Вернуть в микшер") { store.setRoom(false, for: channel) }
    }

    private static func heightLabel(_ y: Float) -> String {
        y == 0 ? "на уровне ушей" : String(format: "%+.2g м", y)
    }
}
