import AppKit
import os

/// Запуск приложения: звук, status item, окно комнаты, главное меню, хоткей, сигналы.
///
/// Под юнит-тестами приложение - только хост для тест-бандла: ничего не перехватываем,
/// не трогаем `state.json`, не регистрируем хоткей, не меняем activation policy.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    /// Главное меню (`RoomMixCommands`) строится раньше `applicationDidFinishLaunching`.
    let commands = AppCommandModel()
    private var store: AppAudioStore?
    private var loginItem: LoginItem?
    private var statusBar: StatusBarController?
    private var roomWindow: RoomWindowController?
    private var hotKey: GlobalHotKey?
    private var signals: TerminationSignals?
    #if DEBUG
    private var snapshot: SnapshotRunner?
    #endif

    private static let log = Logger(subsystem: "com.local.roommix", category: "App")

    /// `xcodebuild test` выставляет эту переменную процессу-хосту.
    static var isRunningTests: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard !Self.isRunningTests else {
            Self.log.notice("test host: audio, status item and hot key are disabled")
            return
        }
        #if DEBUG
        // Снимки окна (`make snapshots`): без звука, status item, хоткея и настоящего state.json.
        if let options = SnapshotOptions.parse(CommandLine.arguments) {
            let runner = SnapshotRunner(options: options)
            snapshot = runner
            runner.run()
            return
        }
        #endif
        let store = AppAudioStore()
        store.start()
        let loginItem = LoginItem()
        let roomWindow = RoomWindowController(store: store, presence: AppPresence())
        self.store = store
        self.loginItem = loginItem
        self.roomWindow = roomWindow
        let statusBar = StatusBarController(store: store, loginItem: loginItem) { [weak self] in self?.showRoom() }
        self.statusBar = statusBar
        commands.store = store
        commands.loginItem = loginItem
        commands.roomWindow = roomWindow
        signals = TerminationSignals()
        let combo = GlobalHotKey.openPopover
        do {
            hotKey = try GlobalHotKey(keyCode: combo.keyCode, modifiers: combo.modifiers) { statusBar.togglePopover() }
        } catch {
            Self.log.error("hot key: \(String(describing: error), privacy: .public)")
        }
    }

    /// Клик по иконке в Dock (окно открыто или свёрнуто, или иконка закреплена в Dock) и повторный запуск
    /// из Finder / Spotlight: показать окно «Комната». Поповер не открывается.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        guard roomWindow != nil else { return true }
        showRoom()
        return false
    }

    private func showRoom() {
        // Пункт «Открывать при входе» в главном меню показывает актуальное состояние.
        loginItem?.refresh()
        roomWindow?.show()
    }
}
