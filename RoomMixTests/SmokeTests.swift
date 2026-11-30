import Foundation
import Testing
@testable import RoomMix

struct SmokeTests {
    @Test func hostAppIsMenuBarOnly() {
        let info = Bundle.main.infoDictionary ?? [:]
        #expect(info["LSUIElement"] as? Bool == true)
        #expect(info["NSAudioCaptureUsageDescription"] != nil)
    }
}
