import AppKit
import os

/// Запуск приложения: звук, status item, окно комнаты, хоткей, сигналы.
///
/// Под юнит-тестами приложение - только хост для тест-бандла: ничего не перехватываем,
/// не трогаем `state.json`, не регистрируем хоткей.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var store: AppAudioStore?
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
        let roomWindow = RoomWindowController(store: store)
        let statusBar = StatusBarController(store: store, loginItem: LoginItem()) { roomWindow.show() }
        self.store = store
        self.roomWindow = roomWindow
        self.statusBar = statusBar
        signals = TerminationSignals()
        let combo = GlobalHotKey.openPopover
        do {
            hotKey = try GlobalHotKey(keyCode: combo.keyCode, modifiers: combo.modifiers) { statusBar.togglePopover() }
        } catch {
            Self.log.error("hot key: \(String(describing: error), privacy: .public)")
        }
    }
}
