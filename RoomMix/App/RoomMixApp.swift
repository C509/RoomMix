import SwiftUI

/// Вся работа - в `AppDelegate` (status item, поповер, окно комнаты). Сцена SwiftUI нужна только
/// формально: у приложения без Dock (`LSUIElement`) окно настроек никто не открывает.
@main
struct RoomMixApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        Settings { EmptyView() }
    }
}
