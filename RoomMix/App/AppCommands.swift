import AppKit
import SwiftUI

/// Что нужно главному меню. Создаётся вместе с `AppDelegate` (SwiftUI строит меню раньше
/// `applicationDidFinishLaunching`), остальное получает после запуска. Пока `store` нет (хост тестов,
/// режим снимков), пункты «Комнаты» неактивны.
@MainActor
@Observable
final class AppCommandModel {
    var store: AppAudioStore?
    var loginItem: LoginItem?
    @ObservationIgnored var roomWindow: RoomWindowController?
}

/// Главное меню. Видно только пока RoomMix - обычное приложение (открыто окно «Комната», `AppPresence`):
/// RoomMix (О программе, автозапуск, Скрыть, Выйти), Правка (системная - для поля названия сцены),
/// Комната, Окно. Файл, Вид и Справка не нужны: всё, что в них было бы, - системные пустышки.
struct RoomMixCommands: Commands {
    let model: AppCommandModel

    var body: some Commands {
        // Вместо «Настройки… ⌘,», который открыл бы пустое окно сцены `Settings`.
        CommandGroup(replacing: .appSettings) { LoginItemMenuItem(model: model) }
        CommandGroup(replacing: .systemServices) {}

        CommandGroup(replacing: .newItem) {}
        CommandGroup(replacing: .saveItem) {}
        CommandGroup(replacing: .importExport) {}
        CommandGroup(replacing: .printItem) {}
        CommandGroup(replacing: .toolbar) {}
        CommandGroup(replacing: .sidebar) {}
        CommandGroup(replacing: .help) {}

        CommandMenu("Комната") { RoomMenuItems(model: model) }
    }
}

/// «Открывать при входе» - как в `SettingsMenu` поповера.
private struct LoginItemMenuItem: View {
    let model: AppCommandModel

    var body: some View {
        if let loginItem = model.loginItem {
            Toggle("Открывать при входе", isOn: Binding(get: { loginItem.isEnabled }, set: { loginItem.setEnabled($0) }))
                .disabled(!loginItem.isInstalled && !loginItem.isEnabled)
        }
    }
}

private struct RoomMenuItems: View {
    let model: AppCommandModel

    var body: some View {
        let store = model.store
        let tracker = store?.headTracker
        Button("Сбросить положение головы") { tracker?.recenter() }
            .keyboardShortcut("0")
            .disabled(tracker?.isConnected != true)
        Toggle("Поверх других окон", isOn: Binding(
            get: { store?.roomWindowOnTop ?? false },
            set: { store?.roomWindowOnTop = $0 }
        ))
        .disabled(store == nil)
        Divider()
        Button("Сохранить сцену…") { model.roomWindow?.requestSaveScene() }
            .disabled(store?.roomSources.isEmpty ?? true)
    }
}

/// Убирает из главного меню пустые меню, которые SwiftUI оставляет, даже когда все их группы заменены
/// пустыми: «Вид» (в нём только разделители - AppKit дописал бы туда «Во весь экран») и «Справка» (справки нет).
/// Правило структурное, а не по названиям: меню без единой своей команды.
@MainActor
enum MainMenuTrimmer {
    private static var observer: (any NSObjectProtocol)?

    /// Подрезать сейчас и после каждого обновления меню SwiftUI'ем.
    static func install() {
        trim()
        guard observer == nil, let menu = NSApp.mainMenu else { return }
        observer = NotificationCenter.default.addObserver(
            forName: NSMenu.didAddItemNotification, object: menu, queue: .main
        ) { _ in
            MainActor.assumeIsolated { trim() }
        }
    }

    static func trim() {
        guard let menu = NSApp.mainMenu else { return }
        for item in menu.items.dropFirst() where item.submenu.map(isEmpty) ?? false {
            menu.removeItem(item)
        }
    }

    private static func isEmpty(_ submenu: NSMenu) -> Bool {
        submenu.items.allSatisfy(\.isSeparatorItem)
    }
}
