import CoreAudio
import Foundation
import Testing
@testable import RoomMix

@MainActor
struct PersistenceTests {
    private func temporaryURL() -> URL {
        FileManager.default.temporaryDirectory
            .appending(path: "roommix-tests-\(UUID().uuidString)", directoryHint: .isDirectory)
            .appending(path: "state.json")
    }

    private func sampleState() -> SavedState {
        var state = SavedState()
        state.channels["com.apple.Music"] = ChannelSettings(
            volume: 0.7, isMuted: true, prefersRoom: true, position: RoomPosition(x: -1, y: 0.5, z: -2),
            isBackground: true, barrier: .wall
        )
        state.channels["com.apple.Safari"] = ChannelSettings(volume: 1.3)
        state.roomPreset = .hall
        state.sceneAnchor = .head
        state.scenes = [RoomScene.capture(name: "Работа", roomPreset: .cafe, channels: state.channels)]
        state.roomWindowOnTop = true
        return state
    }

    @Test func roundTrip() {
        let url = temporaryURL()
        let state = sampleState()
        PersistenceStore(url: url).save(state)
        #expect(PersistenceStore(url: url).load() == state)
    }

    @Test func missingFileGivesDefaults() {
        #expect(PersistenceStore(url: temporaryURL()).load() == SavedState())
    }

    @Test func missingFieldsGiveDefaults() throws {
        let json = #"{"channels": {"a": {"volume": 0.5}, "b": {"barrier": "unknown", "volume": 9}}}"#
        let state = try JSONDecoder().decode(SavedState.self, from: Data(json.utf8))
        #expect(state.roomPreset == .default)
        #expect(state.sceneAnchor == .screen)
        #expect(state.scenes.isEmpty)
        #expect(!state.roomWindowOnTop)
        #expect(state.channels["a"] == ChannelSettings(volume: 0.5))
        // Неизвестное значение - по умолчанию, громкость ограничена 150 %.
        #expect(state.channels["b"] == ChannelSettings(volume: MixerChannel.maxVolume))
    }

    @Test func unityVolumeMatchesDisplayedPercent() {
        #expect(MixerChannel.isUnity(1))
        // Слайдер редко попадает точно в 1: всё, что показывается как 100 %, - уже 100 %.
        #expect(MixerChannel.isUnity(0.996))
        #expect(MixerChannel.isUnity(1.004))
        #expect(!MixerChannel.isUnity(0.99))
        #expect(!MixerChannel.isUnity(1.01))
        #expect(!MixerChannel.isUnity(0))
    }

    @Test func corruptFileMovedToBackup() throws {
        let url = temporaryURL()
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("{ not json".utf8).write(to: url)
        #expect(PersistenceStore(url: url).load() == SavedState())
        #expect(!FileManager.default.fileExists(atPath: url.path))
        #expect(FileManager.default.fileExists(atPath: url.appendingPathExtension("bak").path))
    }

    @Test func scheduledSaveWritesLatestState() async throws {
        let url = temporaryURL()
        let store = PersistenceStore(url: url)
        final class Box { var state = SavedState() }
        let box = Box()
        box.state.roomPreset = .smallRoom
        store.scheduleSave { box.state }
        box.state.roomPreset = .openSpace
        try await Task.sleep(for: PersistenceStore.saveDelay + .milliseconds(300))
        #expect(PersistenceStore(url: url).load().roomPreset == .openSpace)
    }
}

struct RoomSceneTests {
    private let left = RoomPosition(x: -2, y: 0, z: 0)
    private let behind = RoomPosition(x: 0, y: 1, z: 2)

    @Test func captureTakesOnlyPlacedRoomSources() {
        let channels: [String: ChannelSettings] = [
            "music": ChannelSettings(prefersRoom: true, position: left, isBackground: true, barrier: .object),
            "safari": ChannelSettings(prefersRoom: false, position: behind),
            "new": ChannelSettings(prefersRoom: true, position: nil),
        ]
        let scene = RoomScene.capture(name: "S", roomPreset: .cafe, channels: channels)
        #expect(scene.roomPreset == .cafe)
        #expect(scene.entries == ["music": .init(position: left, isBackground: true, barrier: .object)])
    }

    @Test func applyMovesOthersToMixerAndKeepsVolume() {
        let scene = RoomScene(
            name: "S", roomPreset: .hall,
            entries: ["safari": .init(position: behind, isBackground: false, barrier: .wall)]
        )
        let channels: [String: ChannelSettings] = [
            "music": ChannelSettings(volume: 0.4, prefersRoom: true, position: left),
            "safari": ChannelSettings(volume: 1.2, isMuted: true),
        ]
        let result = scene.apply(to: channels)
        #expect(result["music"] == ChannelSettings(volume: 0.4, prefersRoom: false, position: left))
        #expect(result["safari"] == ChannelSettings(
            volume: 1.2, isMuted: true, prefersRoom: true, position: behind, barrier: .wall
        ))
    }

    @Test func applyAddsAppsThatAreNotKnownYet() {
        let scene = RoomScene(name: "S", roomPreset: .hall, entries: ["tv": .init(position: left, isBackground: true, barrier: .none)])
        let result = scene.apply(to: [:])
        #expect(result["tv"] == ChannelSettings(prefersRoom: true, position: left, isBackground: true))
    }
}

struct SourceWatchdogTests {
    @Test func healthyRingIsNotStalled() {
        #expect(!SourceWatchdog.isStalled(overflowDelta: 0, elapsed: 0.5, sampleRate: 48_000))
        // Единичный блок при рывке.
        #expect(!SourceWatchdog.isStalled(overflowDelta: 512, elapsed: 0.5, sampleRate: 48_000))
    }

    @Test func fullRingIsStalled() {
        #expect(SourceWatchdog.isStalled(overflowDelta: 24_000, elapsed: 0.5, sampleRate: 48_000))
        #expect(SourceWatchdog.isStalled(overflowDelta: 20_000, elapsed: 0.5, sampleRate: 48_000))
    }

    @Test func tooShortIntervalIsIgnored() {
        #expect(!SourceWatchdog.isStalled(overflowDelta: 4_800, elapsed: 0.1, sampleRate: 48_000))
        #expect(!SourceWatchdog.isStalled(overflowDelta: 1_000, elapsed: 0.5, sampleRate: 0))
    }
}

struct LoginItemTests {
    private let home = URL(fileURLWithPath: "/Users/me", isDirectory: true)

    @Test func installedCopiesAreRecognized() {
        #expect(LoginItem.isInApplicationsFolder(URL(fileURLWithPath: "/Applications/RoomMix.app"), home: home))
        #expect(LoginItem.isInApplicationsFolder(URL(fileURLWithPath: "/Users/me/Applications/RoomMix.app"), home: home))
    }

    @Test func buildFolderIsNotInstalled() {
        let build = URL(fileURLWithPath: "/Users/me/Project/build/Build/Products/Debug/RoomMix.app")
        #expect(!LoginItem.isInApplicationsFolder(build, home: home))
        #expect(!LoginItem.isInApplicationsFolder(URL(fileURLWithPath: "/Applications/Tools/RoomMix.app"), home: home))
    }
}

struct SourceWatchdogRecoveryTests {
    @Test func firstStallsRebuildEngine() {
        #expect(SourceWatchdog.recovery(previousRebuilds: [], now: 100) == .rebuildEngine)
        #expect(SourceWatchdog.recovery(previousRebuilds: [95], now: 100) == .rebuildEngine)
    }

    @Test func repeatedStallsFallBackToMixer() {
        #expect(SourceWatchdog.recovery(previousRebuilds: [90, 95], now: 100) == .fallbackToMixer)
    }

    @Test func oldRebuildsAreForgotten() {
        let old = 100 - SourceWatchdog.recoveryWindow - 1
        #expect(SourceWatchdog.recovery(previousRebuilds: [old, old + 0.5], now: 100) == .rebuildEngine)
    }
}

struct BufferSizeTests {
    @Test func bluetoothGetsLargerBuffer() {
        #expect(SpatialEngine.preferredBufferFrames(transport: kAudioDeviceTransportTypeBluetooth) == SpatialEngine.bluetoothBufferFrames)
        #expect(SpatialEngine.preferredBufferFrames(transport: kAudioDeviceTransportTypeBluetoothLE) == SpatialEngine.bluetoothBufferFrames)
        #expect(SpatialEngine.bluetoothBufferFrames > SpatialEngine.preferredBufferFrames)
    }

    @Test func wiredAndUnknownKeepLowLatencyBuffer() {
        #expect(SpatialEngine.preferredBufferFrames(transport: kAudioDeviceTransportTypeBuiltIn) == SpatialEngine.preferredBufferFrames)
        #expect(SpatialEngine.preferredBufferFrames(transport: kAudioDeviceTransportTypeUSB) == SpatialEngine.preferredBufferFrames)
        #expect(SpatialEngine.preferredBufferFrames(transport: nil) == SpatialEngine.preferredBufferFrames)
    }
}

struct SilenceTrackerTests {
    /// Прогнать тики по 0,5 с: каждый тик писатель получает 24 000 кадров, `audible` - сколько из них со звуком.
    private func run(
        _ tracker: inout SourceWatchdog.SilenceTracker, ticks: Int, audible: Bool, playing: Bool = true,
        input: inout UInt64, loud: inout UInt64
    ) -> Int {
        var fired = 0
        for _ in 0..<ticks {
            input += 24_000
            if audible { loud += 24_000 }
            if tracker.update(inputFrames: input, audibleFrames: loud, elapsed: 0.5, sourcePlaying: playing) { fired += 1 }
        }
        return fired
    }

    @Test func silentTapWhileAppPlaysIsRecreatedOnce() {
        var tracker = SourceWatchdog.SilenceTracker()
        var input: UInt64 = 0, loud: UInt64 = 0
        #expect(run(&tracker, ticks: 4, audible: true, input: &input, loud: &loud) == 0)
        // 4 с тишины (+ первый тик - база) -> одна попытка, дальше не долбим.
        #expect(run(&tracker, ticks: 30, audible: false, input: &input, loud: &loud) == 1)
    }

    @Test func shortSilenceIsIgnored() {
        var tracker = SourceWatchdog.SilenceTracker()
        var input: UInt64 = 0, loud: UInt64 = 0
        _ = run(&tracker, ticks: 2, audible: true, input: &input, loud: &loud)
        // Telegram: ~2,5 с пустого вывода, потом снова звук.
        #expect(run(&tracker, ticks: 5, audible: false, input: &input, loud: &loud) == 0)
        #expect(run(&tracker, ticks: 2, audible: true, input: &input, loud: &loud) == 0)
        #expect(tracker.silentTime == 0)
    }

    @Test func soundAfterRetryAllowsNextRetry() {
        var tracker = SourceWatchdog.SilenceTracker()
        var input: UInt64 = 0, loud: UInt64 = 0
        #expect(run(&tracker, ticks: 12, audible: false, input: &input, loud: &loud) == 1)
        tracker.restartCounters()
        input = 0; loud = 0
        #expect(run(&tracker, ticks: 2, audible: true, input: &input, loud: &loud) == 0)
        #expect(run(&tracker, ticks: 12, audible: false, input: &input, loud: &loud) == 1)
    }

    @Test func appNotPlayingOrDeadWriterIsNotDeaf() {
        var tracker = SourceWatchdog.SilenceTracker()
        var input: UInt64 = 0, loud: UInt64 = 0
        #expect(run(&tracker, ticks: 20, audible: false, playing: false, input: &input, loud: &loud) == 0)
        // IOProc не получает кадров - это не "глухой" tap (другая поломка, её ловит overflow/underrun).
        var fired = false
        for _ in 0..<20 {
            fired = tracker.update(inputFrames: input, audibleFrames: loud, elapsed: 0.5, sourcePlaying: true) || fired
        }
        #expect(!fired)
    }
}
