import Observation
import os
import ServiceManagement

/// "Открывать при входе" через `SMAppService.mainApp`: регистрируется путь текущего .app.
/// Поэтому включать имеет смысл только у копии в "Программах" (`make install`), а не у сборки в `build/`,
/// которую следующий `make clean` удалит.
@MainActor
@Observable
final class LoginItem {
    private(set) var isEnabled = false
    /// Пользователь должен разрешить вход в Системных настройках.
    private(set) var needsApproval = false
    /// Приложение запущено из /Applications или ~/Applications.
    let isInstalled = LoginItem.isInApplicationsFolder(Bundle.main.bundleURL)

    private static let log = Logger(subsystem: "com.local.roommix", category: "LoginItem")

    init() { refresh() }

    func refresh() {
        let status = SMAppService.mainApp.status
        isEnabled = status == .enabled || status == .requiresApproval
        needsApproval = status == .requiresApproval
    }

    /// Путь .app лежит прямо в папке "Программы" (системной или пользователя).
    nonisolated static func isInApplicationsFolder(_ bundleURL: URL, home: URL = FileManager.default.homeDirectoryForCurrentUser) -> Bool {
        let parent = bundleURL.standardizedFileURL.deletingLastPathComponent().path
        let folders = ["/Applications", home.appending(path: "Applications").standardizedFileURL.path]
        return folders.contains(parent)
    }

    func setEnabled(_ enabled: Bool) {
        // Выключить можно всегда (например, старую регистрацию), включить - только установленную копию.
        guard !enabled || isInstalled else { return }
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            Self.log.error("login item \(enabled): \(String(describing: error), privacy: .public)")
        }
        refresh()
        if needsApproval { SMAppService.openSystemSettingsLoginItems() }
    }
}
