import AppKit
import SwiftUI

/// Окно "Комната" - центр управления (план комнаты и боковая панель). AppKit-окно, потому что приложение
/// живёт на `NSStatusItem`, а не на сценах SwiftUI (см. `StatusBarController`); toolbar и заголовок
/// SwiftUI-содержимого попадают в окно через `sceneBridgingOptions`.
///
/// Пока окно открыто (в том числе свёрнуто), RoomMix - обычное приложение (`AppPresence`): Dock, ⌘Tab, главное
/// меню. ⌘0, ⌘W, «Поверх других окон» и «Сохранить сцену…» - пункты главного меню (`RoomMixCommands`).
@MainActor
final class RoomWindowController: NSObject, NSWindowDelegate {
    static let defaultSize = NSSize(width: 780, height: 520)
    static let minimumSize = NSSize(width: 640, height: 460)

    private let store: AppAudioStore
    private let presence: AppPresence?
    /// Диалог названия сцены: его открывают и кнопка «Сцены» в toolbar, и пункт меню.
    private let sceneNaming = SceneNaming()
    private var window: NSWindow?
    /// Окно показано и не закрыто (свёрнутое - тоже открыто).
    private var isOpen = false

    /// `presence == nil` - activation policy не меняется.
    init(store: AppAudioStore, presence: AppPresence?) {
        self.store = store
        self.presence = presence
    }

    #if DEBUG
    /// Режим снимков (`SnapshotMode`): выделение, размер окна, вид toolbar. Кадр окна и настройки toolbar
    /// не сохраняются - снимки не меняют то, что видит пользователь.
    struct Snapshot {
        let selection: String?
        let size: NSSize
        let iconAndText: Bool
    }

    private var snapshot: Snapshot?

    init(store: AppAudioStore, snapshot: Snapshot) {
        self.store = store
        presence = nil
        self.snapshot = snapshot
    }

    var snapshotWindow: NSWindow? { window }
    #endif

    func show() {
        // Иконка в Dock и меню - до окна: окно появляется уже у обычного приложения и не теряет фокус.
        presence?.enter()
        let window: NSWindow
        if let existing = self.window {
            window = existing
        } else {
            window = makeWindow()
            self.window = window
            observeOnTop()
        }
        isOpen = true
        if window.isMiniaturized { window.deminiaturize(nil) }
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        // Если система отложит активацию, окно всё равно окажется сверху, а не за текущим приложением.
        window.orderFrontRegardless()
        updateMetering()
    }

    /// «Сохранить сцену…» из главного меню.
    func requestSaveScene() {
        show()
        sceneNaming.begin()
    }

    // MARK: - NSWindowDelegate

    func windowWillClose(_ notification: Notification) {
        isOpen = false
        store.setMetering(false, for: .roomWindow)
        guard let presence else { return }
        // Снова агент - когда окно уже убрано; если его тут же открыли снова, остаёмся в Dock.
        Task { @MainActor [weak self] in
            guard let self, !isOpen else { return }
            presence.leave()
        }
    }

    func windowDidMiniaturize(_ notification: Notification) { updateMetering() }
    func windowDidDeminiaturize(_ notification: Notification) { updateMetering() }
    func windowDidChangeOcclusionState(_ notification: Notification) { updateMetering() }

    // MARK: - Private

    /// Индикаторы уровня - только пока окно действительно видно.
    private func updateMetering() {
        guard let window else { return }
        let visible = window.isVisible && !window.isMiniaturized && window.occlusionState.contains(.visible)
        store.setMetering(visible, for: .roomWindow)
    }

    /// «Поверх других окон» меняют toolbar и главное меню через `store.roomWindowOnTop`; уровень окна - здесь.
    private func observeOnTop() {
        withObservationTracking {
            window?.level = store.roomWindowOnTop ? .floating : .normal
        } onChange: { [weak self] in
            Task { @MainActor in self?.observeOnTop() }
        }
    }

    private func makeWindow() -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: Self.defaultSize),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = "Комната"
        window.isReleasedWhenClosed = false
        window.toolbarStyle = .unified
        // Окно одно - вкладки не нужны (иначе AppKit дописывает в «Вид» и «Окно» пункты вкладок).
        window.tabbingMode = .disallowed
        window.contentMinSize = Self.minimumSize
        window.delegate = self

        var initialSelection: String?
        #if DEBUG
        initialSelection = snapshot?.selection
        #endif
        let content = RoomWindowView(store: store, sceneNaming: sceneNaming, initialSelection: initialSelection)
        let host = NSHostingController(rootView: content)
        host.sceneBridgingOptions = .all
        // Размер задаёт окно (и autosave), а не идеальный размер SwiftUI-содержимого.
        // Минимум окна берётся из SwiftUI (`.frame(minWidth:minHeight:)` в `RoomWindowView`): `contentMinSize`
        // окна сам по себе не держал - окно сжималось до кнопок светофора. Идеальный размер не навязываем:
        // размер задаёт окно (и autosave).
        host.sizingOptions = [.minSize]
        window.contentViewController = host
        window.contentMinSize = Self.minimumSize
        window.setContentSize(Self.defaultSize)
        window.center()
        #if DEBUG
        if let snapshot {
            window.setContentSize(snapshot.size)
            window.center()
            window.toolbar?.autosavesConfiguration = false
            if snapshot.iconAndText { window.toolbar?.displayMode = .iconAndLabel }
            return window
        }
        #endif
        // Новое имя: кадры прежних компоновок (этап 4, три колонки 8a) не должны восстановиться.
        window.setFrameAutosaveName("RoomWindow")
        return window
    }
}
