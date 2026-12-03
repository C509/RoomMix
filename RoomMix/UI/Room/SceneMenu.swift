import SwiftUI

/// Открыт ли диалог названия новой сцены. Общий для кнопки «Сцены» в toolbar и пункта главного меню
/// «Комната > Сохранить сцену…» (`RoomWindowController.requestSaveScene`).
@MainActor
@Observable
final class SceneNaming {
    var isPresented = false

    func begin() { isPresented = true }
}

/// Сцены комнаты: сохранить текущую расстановку, загрузить или удалить сохранённую.
struct SceneMenu: View {
    let store: AppAudioStore
    let naming: SceneNaming

    var body: some View {
        Menu {
            Button("Сохранить как…") { naming.begin() }
                .disabled(store.roomSources.isEmpty)
            if !store.scenes.isEmpty {
                Divider()
                ForEach(store.scenes) { scene in
                    Button(scene.menuTitle) { store.loadScene(scene) }
                }
                Divider()
                Menu("Удалить") {
                    ForEach(store.scenes) { scene in
                        Button(scene.menuTitle, role: .destructive) { store.deleteScene(scene) }
                    }
                }
            }
        } label: {
            // Подпись нужна toolbar'у в режиме "значок и текст"; стиль меню выбирает сам toolbar.
            Label("Сцены", systemImage: "square.stack.3d.up")
        }
        .help("Сцены: сохранить или загрузить расстановку")
        .accessibilityLabel("Сцены")
    }
}

/// Диалог «Сохранить сцену». Висит на корне окна, а не на кнопке «Сцены»: кнопка может уйти в » toolbar'а
/// или быть убрана настройкой toolbar'а, а пункт меню должен открыть диалог всегда.
struct SceneNamingAlert: ViewModifier {
    let store: AppAudioStore
    @Bindable var naming: SceneNaming

    @State private var name = ""

    func body(content: Content) -> some View {
        content
            .alert("Сохранить сцену", isPresented: $naming.isPresented) {
                TextField("Название", text: $name)
                Button("Сохранить") { store.saveScene(named: name) }
                    .disabled(normalized.isEmpty)
                Button("Отмена", role: .cancel) {}
            } message: {
                Text(store.scenes.contains { $0.name == normalized }
                    ? "Сцена с таким названием будет заменена."
                    : "Помещение и места источников в комнате.")
            }
            .onChange(of: naming.isPresented) { _, shown in
                if shown { name = "" }
            }
            // Вставленный многострочный или длинный текст - в одну строку и не длиннее лимита.
            .onChange(of: name) { _, typed in
                let edited = RoomScene.editingName(typed)
                if edited != typed { name = edited }
            }
    }

    private var normalized: String { RoomScene.normalizedName(name) }
}
