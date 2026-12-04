#if DEBUG
import AppKit
import SwiftUI

/// Снимки окна для проверки внешнего вида без звука (только Debug, `make snapshots`).
///
/// `RoomMix -snapshot <сценарий> -appearance light|dark -snapshotDir <папка>`: фейковые источники без tap'ов,
/// `AppAudioStore.start()` не вызывается, `state.json` и сохранённый кадр окна не трогаются. Окно открывается
/// сразу; когда раскладка готова, приложение пишет номер окна в `<папка>/window-id` (для `screencapture -l`)
/// и ждёт, пока скрипт его завершит. Отрисовка самим окном (`cacheDisplay`) не годится: инспектор и материалы
/// выходят пустыми.
enum SnapshotScenario: String, CaseIterable, Sendable {
    /// Комната с источниками, выделен источник в комнате.
    case room
    /// Никого в комнате - подсказка на плане.
    case empty
    /// Без наушников - заглушка вместо плана.
    case noHeadphones
    /// Toolbar «значок и текст».
    case iconAndText
    /// Минимальный размер окна.
    case minimum
    /// Содержимое поповера.
    case popover
    /// Выделен источник в микшере («Заметки»): рамка выделения строки и короткий «Выбранный источник» в кадре.
    case mixerSource
}

struct SnapshotOptions: Sendable {
    let scenario: SnapshotScenario
    let isDark: Bool
    let directory: URL

    /// `nil` - обычный запуск.
    static func parse(_ arguments: [String]) -> SnapshotOptions? {
        func value(_ key: String) -> String? {
            guard let index = arguments.firstIndex(of: key), index + 1 < arguments.count else { return nil }
            return arguments[index + 1]
        }
        guard let name = value("-snapshot"), let scenario = SnapshotScenario(rawValue: name) else { return nil }
        let directory = value("-snapshotDir").map { URL(filePath: $0, directoryHint: .isDirectory) }
            ?? FileManager.default.temporaryDirectory.appending(path: "roommix-snapshots", directoryHint: .isDirectory)
        return SnapshotOptions(scenario: scenario, isDark: value("-appearance") == "dark", directory: directory)
    }

    var fileName: String { "\(scenario.rawValue)-\(isDark ? "dark" : "light")" }
}

@MainActor
final class SnapshotRunner {
    private let options: SnapshotOptions
    private let store: AppAudioStore
    private var roomWindow: RoomWindowController?
    private var popoverWindow: NSWindow?

    init(options: SnapshotOptions) {
        self.options = options
        let file = FileManager.default.temporaryDirectory
            .appending(path: "roommix-snapshot-\(UUID().uuidString)", directoryHint: .isDirectory)
            .appending(path: "state.json")
        store = AppAudioStore(persistence: PersistenceStore(url: file))
    }

    func run() {
        NSApp.appearance = NSAppearance(named: options.isDark ? .darkAqua : .aqua)
        let scenario = options.scenario
        store.loadSnapshotFixture(
            Self.fixture(inRoom: scenario != .empty),
            headphones: scenario != .noHeadphones,
            headYaw: scenario == .noHeadphones ? nil : -18
        )
        let window: NSWindow
        if scenario == .popover {
            window = makePopoverWindow()
        } else {
            let controller = RoomWindowController(
                store: store,
                snapshot: .init(
                    selection: Self.selection(for: scenario),
                    size: scenario == .minimum ? RoomWindowController.minimumSize : RoomWindowController.defaultSize,
                    iconAndText: scenario == .iconAndText
                )
            )
            controller.show()
            roomWindow = controller
            guard let shown = controller.snapshotWindow else { return }
            window = shown
        }
        // Раскладка, иконки и материалы успевают нарисоваться. Toolbar SwiftUI ставит в окно не сразу -
        // его вид меняем, когда он появился (и без сохранения настроек toolbar в defaults).
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(400))
            if let toolbar = window.toolbar {
                toolbar.autosavesConfiguration = false
                if scenario == .iconAndText { toolbar.displayMode = .iconAndLabel }
            }
            try? await Task.sleep(for: .milliseconds(600))
            self.capture(window)
        }
    }

    private func capture(_ window: NSWindow) {
        let directory = options.directory
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try "\(window.windowNumber)".write(
                to: directory.appending(path: "window-id"), atomically: true, encoding: .utf8
            )
        } catch {
            NSApp.terminate(nil)
        }
    }

    private func makePopoverWindow() -> NSWindow {
        let content = MixerPopoverView(store: store, loginItem: LoginItem()) {}
        let host = NSHostingController(rootView: content)
        host.sizingOptions = [.preferredContentSize]
        // Без отступа под заголовок окна-заглушки: в настоящем поповере заголовка нет.
        host.safeAreaRegions = []
        let window = NSWindow(contentViewController: host)
        window.styleMask = [.titled, .fullSizeContentView]
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isReleasedWhenClosed = false
        window.center()
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        popoverWindow = window
        return window
    }

    private static func selection(for scenario: SnapshotScenario) -> String? {
        switch scenario {
        case .empty, .noHeadphones: nil
        case .mixerSource: "com.apple.Notes"
        default: "com.apple.Safari"
        }
    }

    /// Пять источников с иконками системных приложений: в комнате (выделенный, на высоте, «Фон», заглушённый)
    /// и один в микшере.
    private static func fixture(inRoom: Bool) -> [SnapshotSource] {
        func place(_ distance: Float, _ azimuth: Float, height: Float = 0) -> RoomPosition? {
            guard inRoom else { return nil }
            let p = AcousticsModel.position(distance: distance, azimuthDegrees: azimuth)
            return RoomPosition(x: p.x, y: height, z: p.z)
        }
        return [
            SnapshotSource(
                id: "com.apple.Safari", name: "Safari", path: "/Applications/Safari.app",
                position: place(2, 25), level: 0.72
            ),
            SnapshotSource(
                id: "com.apple.Music", name: "Музыка", path: "/System/Applications/Music.app", volume: 0.8,
                position: place(3, 120), isBackground: inRoom, level: 0.45
            ),
            SnapshotSource(
                id: "com.apple.FaceTime", name: "FaceTime", path: "/System/Applications/FaceTime.app", volume: 1.25,
                position: place(1.2, -40, height: 1), barrier: .object, level: 0.58
            ),
            SnapshotSource(
                id: "com.apple.podcasts", name: "Подкасты", path: "/System/Applications/Podcasts.app",
                isMuted: true, position: place(4.5, -140)
            ),
            SnapshotSource(
                id: "com.apple.Notes", name: "Заметки", path: "/System/Applications/Notes.app", volume: 0.6,
                level: 0.2
            ),
        ]
    }
}
#endif
