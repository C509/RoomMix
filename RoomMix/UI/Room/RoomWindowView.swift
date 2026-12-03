import AppKit
import SwiftUI

/// Окно "Комната" - центр управления: квадратный план комнаты слева, боковая панель справа
/// (источники, выбранный источник, помещение); сброс положения головы и привязка - в toolbar над планом,
/// сцены и "поверх окон" - в toolbar над панелью.
///
/// Панель - `.inspector`, а не своя колонка в `HStack`: toolbar знает о границе колонок (системный разделитель
/// до верха окна) и кладёт кнопки, объявленные в панели, над панелью. Со своей колонкой кнопки toolbar
/// раскладывались по всей ширине и пересекали линию раздела.
struct RoomWindowView: View {
    let store: AppAudioStore
    /// Выставить уровень окна ("поверх других окон"); сам флаг хранит `store`.
    let applyOnTop: (Bool) -> Void

    /// Выделенный источник (bundle ID) - общий для панели и плана. Только UI, не сохраняется.
    @State private var selection: String?
    /// Источник выбрали на плане - панель докручивает до его настроек.
    @State private var revealToken = 0

    init(store: AppAudioStore, initialSelection: String? = nil, applyOnTop: @escaping (Bool) -> Void) {
        self.store = store
        self.applyOnTop = applyOnTop
        _selection = State(initialValue: initialSelection)
    }

    var body: some View {
        RoomDetail(store: store, selection: $selection) { revealToken += 1 }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .toolbar { roomToolbar }
            .inspector(isPresented: .constant(true)) {
                RoomPanel(store: store, selection: $selection, revealToken: revealToken)
                    .inspectorColumnWidth(min: RoomPanel.width, ideal: RoomPanel.width, max: RoomPanel.width)
                    .toolbar { panelToolbar }
            }
            .frame(minWidth: RoomWindowController.minimumSize.width, minHeight: RoomWindowController.minimumSize.height)
        // Заголовок - в меню "Окно", Mission Control и VoiceOver, но не в toolbar: над квадратным планом мало места,
        // и в виде "значок и текст" (или у минимального окна) привязка уходила в ».
        .navigationTitle("Комната")
        .toolbar(removing: .title)
        .onChange(of: store.sources.map(\.id)) { _, ids in
            // Источник замолчал и пропал из списка - снимаем выделение.
            if let selection, !ids.contains(selection) { self.selection = nil }
        }
    }

    /// Над планом: то, что касается головы слушателя.
    @ToolbarContentBuilder
    private var roomToolbar: some ToolbarContent {
        @Bindable var store = store
        let tracker = store.headTracker
        ToolbarItemGroup {
            // ⌘0 ловит `RoomWindowController` (шорткат кнопки toolbar окна без главного меню не надёжен).
            Button("Сбросить положение головы", systemImage: "scope") { tracker.recenter() }
                .disabled(!tracker.isConnected)
                .help(tracker.isConnected
                    ? "Сбросить положение головы (⌘0): куда вы смотрите сейчас - это направление на экран"
                    : "Сбросить положение головы - нужны наушники с датчиками головы (AirPods, Beats)")

            Picker("Привязка", selection: $store.sceneAnchor) {
                Label("К экрану", systemImage: "display").tag(SceneAnchor.screen)
                Label("К голове", systemImage: "person.crop.circle").tag(SceneAnchor.head)
            }
            .pickerStyle(.segmented)
            .disabled(!tracker.isConnected)
            .help(tracker.isConnected
                ? "Привязка сцены: к экрану (голова поворачивается внутри комнаты) или к голове"
                : "Привязка сцены - нужны наушники с датчиками головы (AirPods, Beats)")
        }
    }

    /// Над панелью: сцены и окно.
    @ToolbarContentBuilder
    private var panelToolbar: some ToolbarContent {
        ToolbarItemGroup {
            SceneMenu(store: store)
            Toggle("Поверх других окон", systemImage: "pin", isOn: Binding(
                get: { store.roomWindowOnTop },
                set: { onTop in
                    store.roomWindowOnTop = onTop
                    applyOnTop(onTop)
                }
            ))
            .help("Держать окно поверх других окон")
        }
    }
}

/// План комнаты (всегда квадратный) или подсказка, почему его нет.
private struct RoomDetail: View {
    let store: AppAudioStore
    @Binding var selection: String?
    /// Источник выбрали или поставили на плане.
    let onPick: () -> Void

    var body: some View {
        if !store.isHeadphones {
            ContentUnavailableView(
                "Нужны наушники",
                systemImage: "headphones",
                description: Text("Комната работает только в наушниках. Источники сейчас играют в стерео, панель справа работает.")
            )
        } else {
            RoomCanvas(store: store, selectedID: selection, onSelect: { pick($0) }, onDrop: drop)
                .aspectRatio(1, contentMode: .fit)
                // Свой отступ у плана уже есть (`RoomCanvas.margin`) - снаружи только чуть-чуть.
                .padding(4)
        }
    }

    /// Строку из панели отпустили на плане: источник - в комнату, в эту точку, и выделяется.
    private func drop(_ id: String, at position: RoomPosition) -> Bool {
        guard let source = store.sources.first(where: { $0.id == id }), let channel = store.channel(for: source) else {
            return false
        }
        store.setRoom(true, for: channel, at: position)
        pick(id)
        return true
    }

    private func pick(_ id: String) {
        guard selection != id else { return }
        selection = id
        onPick()
    }
}
