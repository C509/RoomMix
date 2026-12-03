import AppKit
import os

/// Кем RoomMix выглядит в системе. Запускается агентом (`LSUIElement`): только иконка в строке меню.
/// Пока открыто окно «Комната» (в том числе свёрнуто) - обычное приложение: Dock, ⌘Tab, Mission Control,
/// главное меню. После закрытия окна - снова агент, фокус возвращается приложению, которое было активно до нас.
///
/// Создаётся только при обычном запуске: режим снимков и хост юнит-тестов activation policy не меняют.
@MainActor
final class AppPresence {
    /// Последние активированные чужие приложения, новые - в конце.
    private var history: [NSRunningApplication] = []
    private var observer: (any NSObjectProtocol)?

    private static let historyLimit = 8
    private static let log = Logger(subsystem: "com.local.roommix", category: "AppPresence")

    init() {
        if let front = NSWorkspace.shared.frontmostApplication { remember(front) }
        observer = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] notification in
            // Notification не Sendable - в изолированный контекст передаём только приложение.
            guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else {
                return
            }
            MainActor.assumeIsolated { self?.remember(app) }
        }
    }

    isolated deinit {
        if let observer { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
    }

    /// До показа окна: иконка в Dock и главное меню появляются раньше окна - окно не мигает и не теряет фокус.
    func enter() {
        setPolicy(.regular)
        MainMenuTrimmer.install()
    }

    /// После закрытия окна: снова агент. Если RoomMix был активен, фокус - приложению, которое было до него.
    func leave() {
        let wasActive = NSApp.isActive
        setPolicy(.accessory)
        guard wasActive,
              let target = Self.focusTarget(in: history, ownPID: ProcessInfo.processInfo.processIdentifier) else {
            return
        }
        // Кооперативная активация (macOS 14+): сначала уступаем, потом активируем от своего имени.
        NSApp.yieldActivation(to: target)
        if !target.activate(from: .current, options: []) {
            Self.log.notice("focus return to \(target.bundleIdentifier ?? "?", privacy: .public) refused")
        }
    }

    /// Кому вернуть фокус: последнее активированное чужое приложение, которое ещё работает.
    nonisolated static func focusTarget<App: FocusCandidate>(in history: [App], ownPID: pid_t) -> App? {
        history.last { $0.processIdentifier != ownPID && !$0.isTerminated }
    }

    // MARK: - Private

    private func remember(_ app: NSRunningApplication) {
        guard app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return }
        history.removeAll { $0.processIdentifier == app.processIdentifier || $0.isTerminated }
        history.append(app)
        if history.count > Self.historyLimit { history.removeFirst(history.count - Self.historyLimit) }
    }

    private func setPolicy(_ policy: NSApplication.ActivationPolicy) {
        guard NSApp.activationPolicy() != policy else { return }
        if !NSApp.setActivationPolicy(policy) {
            Self.log.error("setActivationPolicy(\(policy.rawValue)) failed")
        }
    }
}

/// Приложение, которому можно вернуть фокус (протокол - ради тестов без настоящих процессов).
protocol FocusCandidate {
    var processIdentifier: pid_t { get }
    var isTerminated: Bool { get }
}

extension NSRunningApplication: FocusCandidate {}
