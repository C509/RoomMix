import AppKit
import SwiftUI

/// Окно "Комната" - центр управления (микшер, план комнаты, инспектор). AppKit-окно, потому что приложение
/// живёт на `NSStatusItem`, а не на сценах SwiftUI (см. `StatusBarController`); toolbar и заголовок
/// SwiftUI-содержимого попадают в окно через `sceneBridgingOptions`.
@MainActor
final class RoomWindowController: NSObject, NSWindowDelegate {
    static let defaultSize = NSSize(width: 820, height: 520)
    static let minimumSize = NSSize(width: 640, height: 420)

    private let store: AppAudioStore
    private var window: NSWindow?

    init(store: AppAudioStore) {
        self.store = store
    }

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

        let content = RoomWindowView(store: store) { [weak self] onTop in self?.applyOnTop(onTop) }
        let host = NSHostingController(rootView: content)
        host.sceneBridgingOptions = .all
        // Размер задаёт окно (и autosave), а не идеальный размер SwiftUI-содержимого.
        host.sizingOptions = []
        window.contentViewController = host
        window.setContentSize(Self.defaultSize)
        window.center()
        // Новое имя: старый кадр 480×480 от окна этапа 4 не должен восстановиться.
        window.setFrameAutosaveName("ControlCenter")
        window.level = store.roomWindowOnTop ? .floating : .normal
        return window
    }
}
