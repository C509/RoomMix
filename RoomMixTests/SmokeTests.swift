import AppKit
import Testing
@testable import RoomMix

struct SmokeTests {
    @Test func hostAppIsMenuBarOnly() {
        let info = Bundle.main.infoDictionary ?? [:]
        #expect(info["LSUIElement"] as? Bool == true)
        #expect(info["NSAudioCaptureUsageDescription"] != nil)
    }

    /// `RoomMix/AppIcon.icon` собран в иконку приложения (Dock, ⌘Tab, Finder, «О программе»).
    @Test func appIconIsCompiled() {
        let info = Bundle.main.infoDictionary ?? [:]
        #expect(info["CFBundleIconName"] as? String == "AppIcon")
        #expect(Bundle.main.url(forResource: "AppIcon", withExtension: "icns") != nil)
    }

    @Test @MainActor func menuBarIconIsTemplate() throws {
        let image = try #require(StatusBarController.menuBarIcon)
        #expect(image.isTemplate)
        #expect(image.size == NSSize(width: 18, height: 18))
    }
}
