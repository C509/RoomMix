import AppKit
import Darwin

/// Приложение, которому принадлежит аудио-процесс (после группировки хелперов).
struct AppIdentity: Hashable, Sendable {
    let bundleID: String
    let name: String
    /// Путь к .app - для иконки. nil у процессов без бандла.
    let bundlePath: String?
}

/// Приватная функция libquarantine (реэкспортируется libSystem), заголовка в SDK нет.
/// Возвращает PID процесса, "ответственного" за данный: для WebKit XPC (WebContent, GPU)
/// и хелперов Chromium это браузер. Используем осознанно: сборка только для себя.
@_silgen_name("responsibility_get_pid_responsible_for_pid")
private func responsibility_get_pid_responsible_for_pid(_ pid: pid_t) -> pid_t

/// Определяет владельца процесса: responsible PID -> внешний .app в пути -> bundle ID как есть.
@MainActor
final class ProcessInfoResolver {
    private var cache: [pid_t: AppIdentity] = [:]

    func identity(for process: AudioProcess) -> AppIdentity {
        if let cached = cache[process.pid] { return cached }
        let identity = resolve(process)
        cache[process.pid] = identity
        return identity
    }

    /// Забыть PID, которых больше нет (PID могут переиспользоваться).
    func prune(keeping pids: Set<pid_t>) {
        cache = cache.filter { pids.contains($0.key) }
    }

    // MARK: - Resolution

    private func resolve(_ process: AudioProcess) -> AppIdentity {
        // a) Ответственное приложение - обычное приложение с Dock-иконкой.
        let responsible = responsibility_get_pid_responsible_for_pid(process.pid)
        if responsible > 0, responsible != process.pid,
           let app = NSRunningApplication(processIdentifier: responsible),
           app.activationPolicy == .regular,
           let identity = Self.identity(of: app) {
            return identity
        }

        // b) Самый внешний .app в пути исполняемого файла.
        if let path = Self.executablePath(of: process.pid),
           let appPath = Self.outermostAppBundle(in: path),
           let identity = Self.identity(ofBundleAt: appPath) {
            return identity
        }

        // c) Что сказал Core Audio.
        let bundleID = process.bundleID ?? "pid.\(process.pid)"
        let name = NSRunningApplication(processIdentifier: process.pid)?.localizedName
            ?? bundleID.split(separator: ".").last.map(String.init)
            ?? bundleID
        return AppIdentity(bundleID: bundleID, name: name, bundlePath: nil)
    }

    private static func identity(of app: NSRunningApplication) -> AppIdentity? {
        guard let bundleID = app.bundleIdentifier else { return nil }
        let name = app.localizedName ?? app.bundleURL.map(displayName(ofBundleAt:)) ?? bundleID
        return AppIdentity(bundleID: bundleID, name: name, bundlePath: app.bundleURL?.path)
    }

    private static func identity(ofBundleAt path: String) -> AppIdentity? {
        guard let bundleID = Bundle(path: path)?.bundleIdentifier else { return nil }
        let url = URL(fileURLWithPath: path)
        // Если приложение запущено - берём локализованное имя ("Музыка", а не "Music").
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first
        let name = running?.localizedName ?? displayName(ofBundleAt: url)
        return AppIdentity(bundleID: bundleID, name: name, bundlePath: path)
    }

    private static func displayName(ofBundleAt url: URL) -> String {
        let name = FileManager.default.displayName(atPath: url.path)
        return name.hasSuffix(".app") ? String(name.dropLast(4)) : name
    }

    private static func executablePath(of pid: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        guard length > 0 else { return nil }
        return String(decoding: buffer.prefix(Int(length)).map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    /// Путь к самому внешнему `.app` в пути.
    /// `/Applications/Google Chrome.app/Contents/Frameworks/.../Google Chrome Helper.app/...`
    /// -> `/Applications/Google Chrome.app`. Нет `.app` (WebKit XPC в /System) -> nil.
    nonisolated static func outermostAppBundle(in path: String) -> String? {
        let components = path.split(separator: "/", omittingEmptySubsequences: false)
        guard let index = components.firstIndex(where: { $0.hasSuffix(".app") }) else { return nil }
        let result = components[...index].joined(separator: "/")
        return result.isEmpty ? nil : result
    }
}
