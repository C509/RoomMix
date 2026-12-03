import AppKit
import SwiftUI

/// Окно "Комната" - центр управления: микшер слева, план комнаты в центре, инспектор справа,
/// привязка сцены, центрирование головы и сцены - в toolbar окна.
struct RoomWindowView: View {
    let store: AppAudioStore
    /// Выставить уровень окна ("поверх других окон"); сам флаг хранит `store`.
    let applyOnTop: (Bool) -> Void

    /// Выделенный источник (bundle ID) - общий для списка, плана и инспектора. Только UI, не сохраняется.
    @State private var selection: String?
    @State private var showsInspector = true

    var body: some View {
        NavigationSplitView {
            MixerSidebar(store: store, selection: $selection)
        } detail: {
            RoomDetail(store: store, selection: $selection)
        }
        .inspector(isPresented: $showsInspector) {
            RoomInspector(store: store, selection: selection)
                .inspectorColumnWidth(min: 220, ideal: 260, max: 340)
        }
        .toolbar { toolbarContent }
        .navigationTitle("Комната")
        .onChange(of: store.sources.map(\.id)) { _, ids in
            // Источник замолчал и пропал из списка - снимаем выделение.
            if let selection, !ids.contains(selection) { self.selection = nil }
        }
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        @Bindable var store = store
        let tracker = store.headTracker
        ToolbarItemGroup {
            Picker("Сцена", selection: $store.sceneAnchor) {
                Label("К экрану", systemImage: "display").tag(SceneAnchor.screen)
                Label("К голове", systemImage: "person.crop.circle").tag(SceneAnchor.head)
            }
            .pickerStyle(.segmented)
            .disabled(!tracker.isConnected)
            .help(tracker.isConnected
                ? "Привязка сцены: к экрану (голова поворачивается внутри комнаты) или к голове"
                : "Привязка сцены - нужны наушники с датчиками головы (AirPods, Beats)")

            Button("Сбросить положение монитора", systemImage: "scope") { tracker.recenter() }
                .disabled(!canRecenter)
                .help(recenterHelp)
        }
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
            Button("Инспектор", systemImage: "sidebar.trailing") { showsInspector.toggle() }
                .help(showsInspector ? "Скрыть инспектор" : "Показать инспектор")
        }
    }

    private var canRecenter: Bool {
        store.isHeadphones && store.headTracker.isConnected && store.sceneAnchor == .screen
    }

    private var recenterHelp: String {
        if !store.headTracker.isConnected { return "Сбросить положение монитора - нужны наушники с датчиками головы" }
        if store.sceneAnchor != .screen { return "Сбросить положение монитора - только когда сцена привязана к экрану" }
        return "Сбросить положение монитора: текущее направление головы - на экран"
    }
}

/// План комнаты или подсказка, почему его нет.
private struct RoomDetail: View {
    let store: AppAudioStore
    @Binding var selection: String?

    var body: some View {
        if !store.isHeadphones {
            ContentUnavailableView(
                "Нужны наушники",
                systemImage: "headphones",
                description: Text("Комната работает только в наушниках. Источники сейчас играют в стерео, микшер слева работает.")
            )
        } else {
            RoomCanvas(store: store, selectedID: selection) { selection = $0 }
                .overlay(alignment: .bottom) {
                    if store.roomSources.isEmpty {
                        Text("Включите \(Image(systemName: "circle.dotted.circle")) у приложения в списке слева, чтобы поместить его в комнату")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .padding()
                    }
                }
                .padding()
        }
    }
}
