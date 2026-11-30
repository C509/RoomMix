import AppKit
import SwiftUI

/// Окно "Комната": вид сверху, слушатель в центре, источники перетаскиваются мышью.
struct RoomWindowView: View {
    static let windowID = "room"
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
        .containerBackground(.regularMaterial, for: .window)
    }
}
