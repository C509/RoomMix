import SwiftUI

/// Инспектор окна "Комната": выбранный источник (высота, "Фон", препятствие) и помещение.
/// То же доступно на канвасе (колесо мыши, контекстное меню), здесь - явно.
struct RoomInspector: View {
    let store: AppAudioStore
    let selection: String?

    var body: some View {
        Form {
            Section("Источник") {
                SourceSection(store: store, selection: selection)
            }
            Section("Помещение") {
                RoomSection(store: store)
            }
            .disabled(!store.isHeadphones)
        }
        .formStyle(.grouped)
    }
}

/// Помещение ползунками (временный вид до 8c). Движение - живьём и плавно, заводской reverb и полка хвоста - по отпусканию.
private struct RoomSection: View {
    let store: AppAudioStore

    var body: some View {
        let room = store.room
        Menu(RoomPreset(matching: room)?.title ?? "Своё") {
            ForEach(RoomPreset.allCases) { preset in
                Button(preset.title) { store.selectRoom(preset.acoustics) }
            }
        }
        .help("Пресет - стартовая точка для ползунков")

        RoomSlider(
            title: "Размер",
            value: room.size,
            caption: "≈ \(Self.volumeLabel(room.volume)) м³",
            help: "Объём помещения: 20…5000 м³"
        ) { store.adjustRoom(RoomAcoustics(size: $0, echo: store.room.echo)) } onBegin: { store.beginRoomEdit() } onEnd: { store.commitRoom() }

        RoomSlider(
            title: "Эхо",
            value: room.echo,
            caption: String(format: "реверберация %.1f с", room.rt60),
            help: "Отражение стен: 0 - ватно, 1 - гулко"
        ) { store.adjustRoom(RoomAcoustics(size: store.room.size, echo: $0)) } onBegin: { store.beginRoomEdit() } onEnd: { store.commitRoom() }
    }

    /// 30, 300, 5000 - без лишней точности.
    private static func volumeLabel(_ volume: Float) -> String {
        let step: Float = volume < 100 ? 1 : (volume < 1_000 ? 10 : 100)
        return String(Int((volume / step).rounded() * step))
    }
}

private struct RoomSlider: View {
    let title: String
    let value: Float
    let caption: String
    let help: String
    let onChange: @MainActor @Sendable (Float) -> Void
    let onBegin: @MainActor @Sendable () -> Void
    let onEnd: @MainActor @Sendable () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            LabeledContent(title) {
                Text(caption)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            Slider(value: Binding(get: { value }, set: onChange), in: 0...1, onEditingChanged: { editing in
                if editing { onBegin() } else { onEnd() }
            })
            .labelsHidden()
            .accessibilityLabel(title)
            .accessibilityValue(caption)
        }
        .help(help)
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
