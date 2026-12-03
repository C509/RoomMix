import Foundation
import Testing
@testable import RoomMix

struct AppPresenceTests {
    private struct FakeApp: FocusCandidate, Equatable {
        let processIdentifier: pid_t
        var isTerminated = false
    }

    private let own: pid_t = 100

    @Test func returnsLastActivatedApp() {
        let history = [FakeApp(processIdentifier: 1), FakeApp(processIdentifier: 2)]
        #expect(AppPresence.focusTarget(in: history, ownPID: own)?.processIdentifier == 2)
    }

    @Test func skipsItselfAndTerminatedApps() {
        let history = [
            FakeApp(processIdentifier: 1),
            FakeApp(processIdentifier: 2, isTerminated: true),
            FakeApp(processIdentifier: own),
        ]
        #expect(AppPresence.focusTarget(in: history, ownPID: own)?.processIdentifier == 1)
    }

    @Test func nothingToReturnTo() {
        #expect(AppPresence.focusTarget(in: [FakeApp](), ownPID: own) == nil)
        #expect(AppPresence.focusTarget(in: [FakeApp(processIdentifier: own)], ownPID: own) == nil)
    }
}
