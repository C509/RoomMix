import SwiftUI

/// Боковая панель окна "Комната": источники (те же строки, что в поповере), выбранный источник, помещение.
/// Выбор общий с канвасом: клик по строке подсвечивает иконку на плане и наоборот; выбор на плане
/// прокручивает панель к "Выбранному источнику".
///
/// Типографика одна на панель и поповер: заголовки - системные заголовки `Section`, подписи строк - `.body`,
/// значения - моноширинные цифры вторичным цветом (`ValueRow`), пояснения - `.callout` вторичным цветом.
struct RoomPanel: View {
    let store: AppAudioStore
    @Binding var selection: String?
    /// Меняется, когда источник выбрали на плане: панель докручивает до его настроек.
    var revealToken = 0

    /// 280, а не 260: в строку должны помещаться regular-сегменты «Нет / Предмет / Стена» (`Metrics.controlSize`).
    static let width: CGFloat = 280
    /// Последняя строка "Выбранного источника": `scrollTo` по самой `Section` в `List` не работает.
    static let selectedSectionID = "selected"

    var body: some View {
        ScrollViewReader { proxy in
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
            // Прокрученные строки уходят под стеклянный toolbar мягко, без резкого края.
            .scrollEdgeEffectStyle(.soft, for: .top)
            .environment(\.defaultMinListRowHeight, Metrics.rowMinHeight)
            .animation(.default, value: store.sources.map(\.id))
            .onChange(of: revealToken) { reveal(proxy) }
            .onAppear { if selection != nil { reveal(proxy) } }
        }
    }

    /// Секция появляется в том же обновлении, а `List` раскладывает её позже - прокручиваем чуть погодя.
    private func reveal(_ proxy: ScrollViewProxy) {
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(50))
            withAnimation(.smooth) { proxy.scrollTo(Self.selectedSectionID, anchor: .bottom) }
        }
    }
}

/// Подпись слева (`.body`), значение справа - моноширинные цифры, вторичный цвет.
struct ValueRow: View {
    let title: String
    let value: String

    var body: some View {
        LabeledContent(title) {
            Text(value)
                .monospacedDigit()
                .foregroundStyle(.secondary)
        }
    }
}

private struct SourcesSection: View {
    let store: AppAudioStore
    @Binding var selection: String?

    var body: some View {
        if store.sources.isEmpty {
            Text("Нет источников звука. Приложения появятся здесь, когда начнут играть.")
                .font(.callout)
                .lineLimit(3)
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
            // Sidebar-список ограничивает текст строки одной линией - явный `lineLimit`, иначе обрезается.
            HStack(alignment: .firstTextBaseline, spacing: Spacing.s) {
                Image(systemName: "headphones")
                Text("Комната работает только в наушниках - источники играют в стерео")
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .font(.callout)
            .foregroundStyle(.secondary)
        }
    }
}

/// Выделенная строка - мягкая подложка и рамка акцента: ползунок и проценты остаются видны.
/// Поля `Spacing.s` со всех сторон - от иконки, процента и индикатора уровня до обводки одно расстояние.
private struct SourceRowSelection: ViewModifier {
    let isSelected: Bool
    let select: () -> Void

    func body(content: Content) -> some View {
        content
            .padding(Spacing.s)
            .background {
                if isSelected {
                    RoundedRectangle(cornerRadius: Metrics.cornerRadius, style: .continuous)
                        .fill(Color.accentColor.opacity(0.15))
                        .overlay {
                            RoundedRectangle(cornerRadius: Metrics.cornerRadius, style: .continuous)
                                .strokeBorder(Color.accentColor.opacity(0.6), lineWidth: 1)
                        }
                }
            }
            .contentShape(.rect)
            // Клик по ползунку или кнопке тоже выделяет строку - это та же строка, вреда нет.
            .simultaneousGesture(TapGesture().onEnded(select))
            // Строки вплотную: между содержимым соседних строк и так 2 × `Spacing.s` полей.
            .listRowInsets(EdgeInsets())
            .accessibilityAddTraits(isSelected ? .isSelected : [])
            .accessibilityAction(named: "Выбрать", select)
    }
}

private struct SelectedSourceSection: View {
    let store: AppAudioStore
    let source: AudioSource
    let channel: MixerChannel

    var body: some View {
        let inRoom = channel.prefersRoom && store.isHeadphones
        if inRoom {
            RoomSourceControls(store: store, channel: channel)
        }
        // Обе кнопки - одна строка списка: расстояние между ними задаёт `Spacing.s`, а не `List`.
        PanelBlock {
            if inRoom {
                Button("Вернуть в микшер") { store.setRoom(false, for: channel) }
            } else {
                Button("Поместить в комнату") { store.setRoom(true, for: channel) }
                    .disabled(!store.isHeadphones)
                    .help(store.isHeadphones ? "Поставить источник на план" : "Комната доступна только в наушниках")
            }
            Button("Громкость 100 %") { channel.volume = 1 }
                .disabled(MixerChannel.isUnity(channel.volume))
        }
        .id(RoomPanel.selectedSectionID)
    }
}

/// Блок контролов панели на всю ширину строки: кнопки и сегменты одного размера (`Metrics.controlSize`),
/// друг под другом через `Spacing.s`. Правый край у всех блоков панели один. Своих полей сверху и снизу нет:
/// между строками `List` сам даёт те же `Spacing.s`, и соседние блоки отстоят друг от друга так же, как кнопки внутри.
struct PanelBlock<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s) {
            content
        }
        .controlSize(Metrics.controlSize)
        .buttonSizing(.flexible)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct RoomSourceControls: View {
    let store: AppAudioStore
    let channel: MixerChannel

    var body: some View {
        let position = channel.position ?? .front
        ValueRow(title: "Где", value: "\(RoomGeometry.distanceLabel(position)) · \(RoomGeometry.directionLabel(position))")
        LabeledContent("Высота") {
            HStack(spacing: Spacing.s) {
                Text(RoomGeometry.heightLabel(position.y))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                Stepper("Высота", value: Binding(
                    get: { position.y },
                    set: { newValue in
                        guard var next = channel.position else { return }
                        next.y = RoomGeometry.height(position.y, steppedBy: newValue > position.y ? 1 : -1)
                        channel.position = next
                    }
                ), in: RoomGeometry.minHeight...RoomGeometry.maxHeight, step: RoomGeometry.heightStep)
                .labelsHidden()
                .accessibilityLabel("Высота")
                .accessibilityValue(RoomGeometry.heightLabel(position.y))
            }
        }
        .help("Ниже / выше уровня ушей. На плане - колесо мыши над иконкой.")

        // Подпись слева, переключатель справа - как у остальных строк.
        LabeledContent("Фон") {
            Toggle("Фон", isOn: Binding(get: { channel.isBackground }, set: { store.setBackground($0, for: channel) }))
                .toggleStyle(.switch)
                .controlSize(Metrics.switchSize)
                .labelsHidden()
        }
        .help("Источник уходит назад-вбок за критическое расстояние, приглушаются верха и пики")

        // Подпись над сегментами: рядом с ней три сегмента в узкую панель не помещаются.
        PanelBlock {
            Text("Препятствие")
            Picker("Препятствие", selection: Binding(get: { channel.barrier }, set: { channel.barrier = $0 })) {
                Text("Нет").tag(AcousticsModel.Barrier.none)
                Text("Предмет").tag(AcousticsModel.Barrier.object)
                Text("Стена").tag(AcousticsModel.Barrier.wall)
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            .help("Предмет глушит только прямой звук, стена - и прямой, и отражения")
            .accessibilityLabel("Препятствие")
        }
    }
}

/// Помещение: стартовые пресеты и ползунки. Движение - живьём и плавно, заводской reverb и полка хвоста - по отпусканию.
private struct RoomSection: View {
    let store: AppAudioStore

    var body: some View {
        let room = store.room
        // Без подписи слева: длинное название ("Открытое пространство") вытесняло её в "...".
        Menu(RoomPreset(matching: room)?.title ?? "Своё") {
            ForEach(RoomPreset.menuOrder) { preset in
                Button(preset.title) { store.selectRoom(preset.acoustics) }
            }
        }
        .accessibilityLabel("Пресет помещения")
        .help("Пресет - стартовая точка для ползунков")

        RoomSlider(title: "Размер", value: room.size, help: "Объём помещения: 20…5000 м³") {
            store.adjustRoom(RoomAcoustics(size: $0, echo: store.room.echo))
        } onBegin: { store.beginRoomEdit() } onEnd: { store.commitRoom() }

        RoomSlider(title: "Эхо", value: room.echo, help: "Отражение стен: 0 - ватно, 1 - гулко") {
            store.adjustRoom(RoomAcoustics(size: store.room.size, echo: $0))
        } onBegin: { store.beginRoomEdit() } onEnd: { store.commitRoom() }

        ValueRow(title: "Объём", value: room.volumeText)
            .help("Объём помещения")
        ValueRow(title: "Реверберация", value: room.rt60Text)
            .help("Время, за которое эхо затухает на 60 дБ (RT60)")
        ValueRow(title: "Прямой звук громче эха", value: room.directSoundText)
            .help("Критическое расстояние: дальше источник звучит больше отражениями, чем напрямую")
    }
}

private struct RoomSlider: View {
    let title: String
    let value: Float
    let help: String
    let onChange: @MainActor @Sendable (Float) -> Void
    let onBegin: @MainActor @Sendable () -> Void
    let onEnd: @MainActor @Sendable () -> Void

    /// Ширина подписи: ползунки "Размер" и "Эхо" начинаются с одной линии.
    private static let labelWidth: CGFloat = 64

    var body: some View {
        HStack(spacing: Spacing.s) {
            Text(title)
                .frame(width: Self.labelWidth, alignment: .leading)
            Slider(value: Binding(get: { value }, set: onChange), in: 0...1, onEditingChanged: { editing in
                if editing { onBegin() } else { onEnd() }
            })
            .labelsHidden()
            .accessibilityLabel(title)
        }
        .help(help)
    }
}
