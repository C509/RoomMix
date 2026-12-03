import AppKit
import SwiftUI

/// Окно "Комната" - центр управления (план комнаты и боковая панель). AppKit-окно, потому что приложение
/// живёт на `NSStatusItem`, а не на сценах SwiftUI (см. `StatusBarController`); toolbar и заголовок
/// SwiftUI-содержимого попадают в окно через `sceneBridgingOptions`.
@MainActor
final class RoomWindowController: NSObject, NSWindowDelegate {
    static let defaultSize = NSSize(width: 780, height: 520)
    static let minimumSize = NSSize(width: 640, height: 460)

    private let store: AppAudioStore
    private var window: NSWindow?
    private var keyMonitor: Any?

    init(store: AppAudioStore) {
        self.store = store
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
        self.snapshot = snapshot
    }

    var snapshotWindow: NSWindow? { window }
    #endif

    func show() {
        let window = window ?? makeWindow()
        self.window = window
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        // Если система отложит активацию, окно всё равно окажется сверху, а не за текущим приложением.
        window.orderFrontRegardless()
        updateMetering()
    }

    // MARK: - NSWindowDelegate

    func windowWillClose(_ notification: Notification) {
        store.setMetering(false, for: .roomWindow)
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

    private func applyOnTop(_ onTop: Bool) {
        window?.level = onTop ? .floating : .normal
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
        window.contentMinSize = Self.minimumSize
        window.delegate = self

        var initialSelection: String?
        #if DEBUG
        initialSelection = snapshot?.selection
        #endif
        let content = RoomWindowView(store: store, initialSelection: initialSelection) { [weak self] onTop in
            self?.applyOnTop(onTop)
        }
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
        window.level = store.roomWindowOnTop ? .floating : .normal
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
        installRecenterShortcut()
        return window
    }

    /// ⌘0 - "Сбросить положение головы", пока окно активно. `.keyboardShortcut` у кнопки SwiftUI-toolbar,
    /// проброшенной через `sceneBridgingOptions`, у приложения без главного меню не гарантирован.
    private func installRecenterShortcut() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            // NSEvent не Sendable - в изолированный контекст передаём только значения.
            let isShortcut = event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command
                && event.charactersIgnoringModifiers == "0"
            let windowNumber = event.windowNumber
            guard isShortcut else { return event }
            let handled = MainActor.assumeIsolated { () -> Bool in
                guard let self, let window = self.window, window.isKeyWindow, window.windowNumber == windowNumber else {
                    return false
                }
                let tracker = self.store.headTracker
                if tracker.isConnected { tracker.recenter() }
                return true
            }
            return handled ? nil : event
        }
    }
}
