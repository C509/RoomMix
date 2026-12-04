import AppKit
import SwiftUI

/// Иконка в строке меню и поповер микшера. Свой `NSStatusItem` + `NSPopover` вместо `MenuBarExtra`:
/// у `MenuBarExtra` нет публичного API открыть поповер программно, а он нужен глобальному хоткею.
@MainActor
final class StatusBarController: NSObject, NSPopoverDelegate {
    private let statusItem: NSStatusItem
    private let popover = NSPopover()
    private let store: AppAudioStore
    private let loginItem: LoginItem
    private var activationObserver: (any NSObjectProtocol)?

    init(store: AppAudioStore, loginItem: LoginItem, openRoom: @escaping @MainActor () -> Void) {
        self.store = store
        self.loginItem = loginItem
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        super.init()

        if let button = statusItem.button {
            button.image = Self.menuBarIcon
            button.target = self
            button.action = #selector(statusItemClicked)
        }
        popover.behavior = .transient
        popover.animates = true
        popover.delegate = self
        let content = MixerPopoverView(store: store, loginItem: loginItem) { [weak self] in
            // Сначала окно, потом поповер: закрытие transient-поповера с анимацией успевало
            // увести фокус, и окно комнаты оставалось позади (нужен был второй клик).
            openRoom()
            self?.popover.close()
        }
        let host = NSHostingController(rootView: content)
        // Поповер следует за высотой списка приложений.
        host.sizingOptions = .preferredContentSize
        popover.contentViewController = host
    }

    /// «Кольца» из иконки приложения одним цветом (`Assets.xcassets/MenuBarIcon`, SVG из `Tools/menubar-icon.py`).
    /// Шаблон: строка меню сама красит его под светлую / тёмную тему и подсветку при открытом поповере.
    static var menuBarIcon: NSImage? {
        let image = NSImage(named: "MenuBarIcon")
        image?.isTemplate = true
        image?.accessibilityDescription = "RoomMix"
        return image
    }

    func togglePopover() {
        if popover.isShown {
            popover.performClose(nil)
        } else {
            showPopover()
        }
    }

    // MARK: - NSPopoverDelegate

    func popoverWillShow(_ notification: Notification) {
        loginItem.refresh()
        store.setMetering(true, for: .popover)
    }

    func popoverDidShow(_ notification: Notification) {
        makePopoverKey()
    }

    func popoverDidClose(_ notification: Notification) {
        store.setMetering(false, for: .popover)
        if let activationObserver { NotificationCenter.default.removeObserver(activationObserver) }
        activationObserver = nil
    }

    // MARK: - Private

    @objc private func statusItemClicked() { togglePopover() }

    private func showPopover() {
        guard let button = statusItem.button else { return }
        // Активация асинхронна: окно, сделанное ключевым до неё, теряет фокус, и первый клик
        // по меню в поповере уходил на активацию. Делаем ключевым ещё раз, когда она случится.
        if !NSApp.isActive {
            activationObserver = NotificationCenter.default.addObserver(
                forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.makePopoverKey() }
            }
        }
        NSApp.activate()
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        makePopoverKey()
    }

    /// Фокус в поповере: первый клик сразу попадает в контролы, ⌘Q работает.
    private func makePopoverKey() {
        guard popover.isShown, let window = popover.contentViewController?.view.window else { return }
        window.makeKey()
    }
}
