import SwiftUI

/// Боковая панель окна "Комната": источники (те же строки, что в поповере), выбранный источник, помещение.
/// Выбор общий с канвасом: клик по строке подсвечивает иконку на плане и наоборот.
struct RoomPanel: View {
    let store: AppAudioStore
    @Binding var selection: String?

    static let width: CGFloat = 260

    var body: some View {
        // Без `List(selection:)`: системная заливка выделения - цвет акцента, тот же, что у ползунка громкости,
        // и ползунок в выделенной строке пропадал. Выделение рисует `SourceRowSelection`.
        List {
            Section("Источники") {
                SourcesSection(store: store, selection: $selection)
            }
            if let source = store.sources.first(where: { $0.id == selection }),
               let channel = store.channel(for: source) {
                Section("Выбранный источник") {
                    SelectedSourceSection(store: store, source: source, channel: channel)
                }
            }
            Section("Помещение") {
                RoomSection(store: store)
                    .disabled(!store.isHeadphones)
            }
        }
        .listStyle(.sidebar)
        .animation(.default, value: store.sources.map(\.id))
    }
}

private struct SourcesSection: View {
    let store: AppAudioStore
    @Binding var selection: String?

    var body: some View {
        if store.sources.isEmpty {
            Text("Нет источников звука. Приложения появятся здесь, когда начнут играть.")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
        ForEach(store.sources) { source in
            if let channel = store.channel(for: source) {
                AppRowView(source: source, channel: channel, isHeadphones: store.isHeadphones, dragsToRoom: store.isHeadphones) {
                    store.setRoom($0, for: channel)
                }
                .modifier(SourceRowSelection(isSelected: selection == source.id) { selection = source.id })
            }
        }
        if !store.isHeadphones, store.sources.contains(where: { store.channel(for: $0)?.prefersRoom == true }) {
            Label("Комната работает только в наушниках - источники играют в стерео", systemImage: "headphones")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}

/// Выделенная строка - мягкая подложка и рамка акцента: ползунок и проценты остаются видны.
private struct SourceRowSelection: ViewModifier {
    let isSelected: Bool
    let select: () -> Void

    func body(content: Content) -> some View {
        content
            .padding(.vertical, 6)
            .padding(.horizontal, 8)
            .background {
                if isSelected {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.accentColor.opacity(0.15))
                        .overlay {
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(Color.accentColor.opacity(0.6), lineWidth: 1)
                        }
                }
            }
            .contentShape(.rect)
            // Клик по ползунку или кнопке тоже выделяет строку - это та же строка, вреда нет.
            .simultaneousGesture(TapGesture().onEnded(select))
            .listRowInsets(EdgeInsets(top: 2, leading: 0, bottom: 2, trailing: 0))
            .accessibilityAddTraits(isSelected ? .isSelected : [])
            .accessibilityAction(named: "Выбрать", select)
    }
}

private struct SelectedSourceSection: View {
    let store: AppAudioStore
    let source: AudioSource
    let channel: MixerChannel

    var body: some View {
        if channel.prefersRoom, store.isHeadphones {
            RoomSourceControls(store: store, channel: channel)
        } else {
            Button("Поместить в комнату") { store.setRoom(true, for: channel) }
                .disabled(!store.isHeadphones)
                .help(store.isHeadphones ? "Поставить источник на план" : "Комната доступна только в наушниках")
        }
        Button("Громкость 100 %") { channel.volume = 1 }
            .disabled(MixerChannel.isUnity(channel.volume))
    }
}

private struct RoomSourceControls: View {
    let store: AppAudioStore
    let channel: MixerChannel

    var body: some View {
        let position = channel.position ?? .front
        LabeledContent("Где") {
            Text("\(RoomGeometry.distanceLabel(position)) · \(RoomGeometry.directionLabel(position))")
                .monospacedDigit()
        }
        LabeledContent("Высота") {
            HStack(spacing: 4) {
                Text(RoomGeometry.heightLabel(position.y))
                    .monospacedDigit()
                Stepper("Высота", value: Binding(
                    get: { position.y },
                    set: { newValue in
                        guard var next = channel.position else { return }
                        next.y = RoomGeometry.height(position.y, steppedBy: newValue > position.y ? 1 : -1)
                        channel.position = next
                    }
                ), in: RoomGeometry.minHeight...RoomGeometry.maxHeight, step: RoomGeometry.heightStep)
                .labelsHidden()
            }
        }
        .help("Ниже / выше уровня ушей. На плане - колесо мыши над иконкой.")

        Toggle("Фон", isOn: Binding(get: { channel.isBackground }, set: { store.setBackground($0, for: channel) }))
            .help("Источник уходит назад-вбок за критическое расстояние, приглушаются верха и пики")

        VStack(alignment: .leading, spacing: 4) {
            Text("Препятствие")
            // Узкая панель: малые сегменты и короткие подписи, иначе "За стеной" вылезает за окно.
            Picker("Препятствие", selection: Binding(get: { channel.barrier }, set: { channel.barrier = $0 })) {
                Text("Нет").tag(AcousticsModel.Barrier.none)
                Text("Предмет").tag(AcousticsModel.Barrier.object)
                Text("Стена").tag(AcousticsModel.Barrier.wall)
            }
            .pickerStyle(.segmented)
            .controlSize(.small)
            .labelsHidden()
            .fixedSize() // по левому краю, как кнопки ниже: на macOS сегменты не растягиваются, а центруются
            .help("Предмет глушит только прямой звук, стена - и прямой, и отражения")
        }

        Button("Вернуть в микшер") { store.setRoom(false, for: channel) }
    }
}

/// Помещение: стартовые пресеты и ползунки. Движение - живьём и плавно, заводской reverb и полка хвоста - по отпусканию.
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

        RoomSlider(title: "Размер", value: room.size, help: "Объём помещения: 20…5000 м³") {
            store.adjustRoom(RoomAcoustics(size: $0, echo: store.room.echo))
        } onBegin: { store.beginRoomEdit() } onEnd: { store.commitRoom() }

        RoomSlider(title: "Эхо", value: room.echo, help: "Отражение стен: 0 - ватно, 1 - гулко") {
            store.adjustRoom(RoomAcoustics(size: store.room.size, echo: $0))
        } onBegin: { store.beginRoomEdit() } onEnd: { store.commitRoom() }

        Group {
            LabeledContent("Объём", value: room.volumeText)
                .help("Объём помещения")
            LabeledContent("Реверберация", value: room.rt60Text)
                .help("Время, за которое эхо затухает на 60 дБ (RT60)")
            LabeledContent("Прямой звук громче эха", value: room.directSoundText)
                .help("Критическое расстояние: дальше источник звучит больше отражениями, чем напрямую")
        }
        .font(.callout)
        .monospacedDigit()
        .foregroundStyle(.secondary)
    }
}

private struct RoomSlider: View {
    let title: String
    let value: Float
    let help: String
    let onChange: @MainActor @Sendable (Float) -> Void
    let onBegin: @MainActor @Sendable () -> Void
    let onEnd: @MainActor @Sendable () -> Void

    var body: some View {
        LabeledContent(title) {
            Slider(value: Binding(get: { value }, set: onChange), in: 0...1, onEditingChanged: { editing in
                if editing { onBegin() } else { onEnd() }
            })
            .labelsHidden()
            .accessibilityLabel(title)
        }
        .help(help)
    }
}
