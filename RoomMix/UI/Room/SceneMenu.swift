import SwiftUI

/// Сцены комнаты: сохранить текущую расстановку, загрузить или удалить сохранённую.
struct SceneMenu: View {
    let store: AppAudioStore

    @State private var isNaming = false
    @State private var name = ""

    var body: some View {
        Menu {
            Button("Сохранить как…") {
                name = ""
                isNaming = true
            }
            .disabled(store.roomSources.isEmpty)
            if !store.scenes.isEmpty {
                Divider()
                ForEach(store.scenes) { scene in
                    Button(scene.name) { store.loadScene(scene) }
                }
                Divider()
                Menu("Удалить") {
                    ForEach(store.scenes) { scene in
                        Button(scene.name, role: .destructive) { store.deleteScene(scene) }
                    }
                }
            }
        } label: {
            // Подпись нужна toolbar'у в режиме "значок и текст"; стиль меню выбирает сам toolbar.
            Label("Сцены", systemImage: "square.stack.3d.up")
        }
        .help("Сцены: сохранить или загрузить расстановку")
        .accessibilityLabel("Сцены")
        .alert("Сохранить сцену", isPresented: $isNaming) {
            TextField("Название", text: $name)
            Button("Сохранить") { store.saveScene(named: name) }
                .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            Button("Отмена", role: .cancel) {}
        } message: {
            Text(store.scenes.contains { $0.name == name.trimmingCharacters(in: .whitespacesAndNewlines) }
                ? "Сцена с таким названием будет заменена."
                : "Помещение и места источников в комнате.")
        }
    }
}
