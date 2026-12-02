import AppKit
import SwiftUI

/// Окно "Комната" (~480×480) с системным материалом. AppKit-окно, потому что приложение
/// живёт на `NSStatusItem`, а не на сценах SwiftUI (см. `StatusBarController`).
@MainActor
final class RoomWindowController {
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
    }

    private func makeWindow() -> NSWindow {
        let side = RoomWindowView.side
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: side, height: side),
            styleMask: [.titled, .closable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        window.title = "Комната"
        window.isReleasedWhenClosed = false

        let material = NSVisualEffectView()
        material.material = .underWindowBackground
        material.blendingMode = .behindWindow
        material.state = .followsWindowActiveState

        let host = NSHostingView(rootView: RoomWindowView(store: store))
        host.translatesAutoresizingMaskIntoConstraints = false
        material.addSubview(host)
        NSLayoutConstraint.activate([
            host.leadingAnchor.constraint(equalTo: material.leadingAnchor),
            host.trailingAnchor.constraint(equalTo: material.trailingAnchor),
            host.topAnchor.constraint(equalTo: material.topAnchor),
            host.bottomAnchor.constraint(equalTo: material.bottomAnchor),
        ])
        window.contentView = material
        window.center()
        window.setFrameAutosaveName("RoomWindow")
        return window
    }
}
