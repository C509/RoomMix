import CoreAudio
import Testing
@testable import RoomMix

struct OutermostAppBundleTests {
    @Test func chromeHelperResolvesToChrome() {
        let path = "/Applications/Google Chrome.app/Contents/Frameworks/Google Chrome Framework.framework"
            + "/Versions/131.0/Helpers/Google Chrome Helper (Renderer).app/Contents/MacOS/Google Chrome Helper (Renderer)"
        #expect(ProcessInfoResolver.outermostAppBundle(in: path) == "/Applications/Google Chrome.app")
    }

    @Test func plainAppResolvesToItself() {
        let path = "/System/Applications/Music.app/Contents/MacOS/Music"
        #expect(ProcessInfoResolver.outermostAppBundle(in: path) == "/System/Applications/Music.app")
    }

    @Test func webKitXPCServiceHasNoApp() {
        let path = "/System/Library/Frameworks/WebKit.framework/Versions/A/XPCServices"
            + "/com.apple.WebKit.GPU.xpc/Contents/MacOS/com.apple.WebKit.GPU"
        #expect(ProcessInfoResolver.outermostAppBundle(in: path) == nil)
    }

    @Test func daemonHasNoApp() {
        #expect(ProcessInfoResolver.outermostAppBundle(in: "/usr/sbin/coreaudiod") == nil)
    }
}

struct SourceGroupingTests {
    private let chrome = AppIdentity(bundleID: "com.google.Chrome", name: "Google Chrome", bundlePath: "/Applications/Google Chrome.app")
    private let music = AppIdentity(bundleID: "com.apple.Music", name: "Музыка", bundlePath: "/System/Applications/Music.app")
    private let me = AppIdentity(bundleID: "com.local.roommix", name: "RoomMix", bundlePath: nil)

    private func process(_ id: AudioObjectID, pid: pid_t, playing: Bool = true) -> AudioProcess {
        AudioProcess(objectID: id, pid: pid, bundleID: nil, isRunningOutput: playing)
    }

    @Test func helpersCollapseIntoParent() throws {
        let owners: [pid_t: AppIdentity] = [10: chrome, 11: chrome, 12: chrome, 20: music]
        let processes = [process(3, pid: 11), process(1, pid: 10), process(5, pid: 20), process(2, pid: 12)]

        let sources = SourceGrouping.group(processes, excludingBundleID: me.bundleID) { owners[$0.pid]! }

        // Порядок по имени зависит от локали (кириллица/латиница) - проверяем по ID.
        #expect(Set(sources.map(\.id)) == ["com.google.Chrome", "com.apple.Music"])
        let chromeSource = try #require(sources.first { $0.id == chrome.bundleID })
        #expect(chromeSource.processObjectIDs == [1, 2, 3])
        #expect(chromeSource.pids == [10, 12, 11])
        #expect(sources.first { $0.id == music.bundleID }?.name == "Музыка")
    }

    @Test func sortedByName() {
        let alpha = AppIdentity(bundleID: "z.alpha", name: "Alpha", bundlePath: nil)
        let beta = AppIdentity(bundleID: "a.beta", name: "Beta", bundlePath: nil)
        let owners: [pid_t: AppIdentity] = [1: beta, 2: alpha]
        let processes = [process(1, pid: 1), process(2, pid: 2)]

        let sources = SourceGrouping.group(processes, excludingBundleID: nil) { owners[$0.pid]! }

        #expect(sources.map(\.name) == ["Alpha", "Beta"])
    }

    @Test func silentProcessesAreHidden() {
        let owners: [pid_t: AppIdentity] = [10: chrome, 20: music]
        let processes = [process(1, pid: 10, playing: false), process(2, pid: 20)]

        let sources = SourceGrouping.group(processes, excludingBundleID: me.bundleID) { owners[$0.pid]! }

        #expect(sources.map(\.id) == ["com.apple.Music"])
    }

    @Test func groupIsPlayingIfAnyHelperPlays() {
        let processes = [process(1, pid: 10, playing: false), process(2, pid: 11)]

        let sources = SourceGrouping.group(processes, excludingBundleID: me.bundleID) { _ in chrome }

        #expect(sources.count == 1)
        #expect(sources[0].processObjectIDs == [2])
    }

    @Test func ownBundleIsExcluded() {
        let owners: [pid_t: AppIdentity] = [1: me, 20: music]
        let processes = [process(1, pid: 1), process(2, pid: 20)]

        let sources = SourceGrouping.group(processes, excludingBundleID: me.bundleID) { owners[$0.pid]! }

        #expect(sources.map(\.id) == ["com.apple.Music"])
    }

    @Test func emptyInputGivesNoSources() {
        #expect(SourceGrouping.group([], excludingBundleID: nil) { _ in chrome }.isEmpty)
    }
}
