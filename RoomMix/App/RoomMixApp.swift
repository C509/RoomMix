import SwiftUI

/// Вся работа - в `AppDelegate` (status item, поповер, окно комнаты). Сцена SwiftUI нужна формально и ради
/// главного меню (`RoomMixCommands`): его видно, пока открыто окно «Комната» и RoomMix в Dock (`AppPresence`).
/// Окна у пустой сцены `Settings` никто не открывает: пункт «Настройки…» заменён.
@main
struct RoomMixApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        Settings { EmptyView() }
            .commands { RoomMixCommands(model: appDelegate.commands) }
    }
}
