import AppKit
import SwiftUI

/// Окно "Комната": вид сверху, слушатель в центре, источники перетаскиваются мышью.
struct RoomWindowView: View {
    static let side: CGFloat = 480

    let store: AppAudioStore

    var body: some View {
        Group {
            if !store.isHeadphones {
                ContentUnavailableView(
                    "Нужны наушники",
                    systemImage: "headphones",
                    description: Text("Комната работает только в наушниках. Источники сейчас играют в стерео.")
                )
            } else {
                RoomCanvas(store: store)
                    .overlay(alignment: .topLeading) {
                        @Bindable var store = store
                        HStack(spacing: 8) {
                            Picker("Помещение", selection: $store.roomPreset) {
                                ForEach(RoomPreset.allCases) { preset in Text(preset.title).tag(preset) }
                            }
                            .labelsHidden()
                            .pickerStyle(.menu)
                            .fixedSize()
                            .help("Помещение: реверберация и дальность «Фона»")
                            SceneMenu(store: store)
                        }
                        .padding(8)
                    }
                    .overlay(alignment: .topTrailing) {
                        if store.headTracker.isConnected {
                            @Bindable var store = store
                            Picker("Сцена", selection: $store.sceneAnchor) {
                                Image(systemName: "display").help("Сцена привязана к экрану").tag(SceneAnchor.screen)
                                Image(systemName: "person.crop.circle").help("Сцена поворачивается с головой").tag(SceneAnchor.head)
                            }
                            .labelsHidden()
                            .pickerStyle(.segmented)
                            .fixedSize()
                            .help("Привязка сцены: к экрану или к голове")
                            .padding(8)
                        }
                    }
                    .overlay(alignment: .bottom) {
                        if store.roomSources.isEmpty {
                            Text("Включите \(Image(systemName: "circle.dotted.circle")) у приложения в меню, чтобы поместить его в комнату")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                                .padding()
                        }
                    }
            }
        }
        .frame(width: Self.side, height: Self.side)
    }
}
