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
            isBackground: true, positionBeforeBackground: RoomPosition(x: 1, y: 0, z: -1.5), barrier: .wall
        )
        state.channels["com.apple.Safari"] = ChannelSettings(volume: 1.3)
        state.room = RoomAcoustics(size: 0.3, echo: 0.8)
        state.sceneAnchor = .head
        state.scenes = [RoomScene.capture(name: "Работа", room: RoomPreset.cafe.acoustics, channels: state.channels)]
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
        #expect(state.room == RoomPreset.default.acoustics)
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
        box.state.room = RoomPreset.smallRoom.acoustics
        store.scheduleSave { box.state }
        box.state.room = RoomPreset.openSpace.acoustics
        try await Task.sleep(for: PersistenceStore.saveDelay + .milliseconds(300))
        #expect(PersistenceStore(url: url).load().room == RoomPreset.openSpace.acoustics)
    }

    // MARK: - Миграция помещения (v1: пресет -> v2: ползунки)

    @Test func legacyPresetBecomesSliders() throws {
        let json = #"""
        {"version": 1, "roomPreset": "hall", "sceneAnchor": "head",
         "scenes": [{"name": "Вечер", "roomPreset": "cafe", "entries": {}}]}
        """#
        let state = try JSONDecoder().decode(SavedState.self, from: Data(json.utf8))
        #expect(state.room == RoomPreset.hall.acoustics)
        #expect(state.sceneAnchor == .head)
        #expect(state.scenes.map(\.name) == ["Вечер"])
        #expect(state.scenes.first?.room == RoomPreset.cafe.acoustics)
    }

    @Test func legacyStateFileMigratesOnLoadAndSaves() throws {
        let url = temporaryURL()
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(#"{"version": 1, "roomPreset": "openSpace", "channels": {"a": {"volume": 0.5}}}"#.utf8).write(to: url)
        var state = PersistenceStore(url: url).load()
        #expect(state.room == RoomPreset.openSpace.acoustics)
        #expect(state.channels["a"] == ChannelSettings(volume: 0.5))
        // Записывается уже новый формат: `room`, без `roomPreset`.
        state.version = SavedState.currentVersion
        state.sceneAnchor = .head
        PersistenceStore(url: url).save(state)
        let written = try String(contentsOf: url, encoding: .utf8)
        #expect(written.contains("\"room\""))
        #expect(!written.contains("roomPreset"))
        #expect(PersistenceStore(url: url).load() == state)
    }

    @Test func unknownPresetAndOutOfRangeSlidersGiveSaneValues() throws {
        let unknown = try JSONDecoder().decode(SavedState.self, from: Data(#"{"roomPreset": "castle"}"#.utf8))
        #expect(unknown.room == RoomAcoustics.default)
        let wild = try JSONDecoder().decode(SavedState.self, from: Data(#"{"room": {"size": 3, "echo": -1}}"#.utf8))
        #expect(wild.room == RoomAcoustics(size: 1, echo: 0))
        // Новое поле важнее старого, если в файле оба.
        let both = try JSONDecoder().decode(
            SavedState.self, from: Data(#"{"room": {"size": 0.5, "echo": 0.5}, "roomPreset": "hall"}"#.utf8)
        )
        #expect(both.room == RoomAcoustics(size: 0.5, echo: 0.5))
    }
}

struct RoomSceneTests {
    private let left = RoomPosition(x: -2, y: 0, z: 0)
    private let behind = RoomPosition(x: 0, y: 1, z: 2)

    @Test func nameIsOneShortLine() {
        let pasted = "  Этап 9\n\nиз SPEC.md\t§5.2 - «Приложение в системе». Прочитай CLAUDE.md целиком  "
        let name = RoomScene.normalizedName(pasted)
        #expect(!name.contains { $0.isNewline || $0 == "\t" })
        #expect(!name.contains("  "))
        #expect(name.count <= RoomScene.maxNameLength)
        #expect(name.hasPrefix("Этап 9 из SPEC.md §5.2"))
        #expect(name == name.trimmingCharacters(in: .whitespaces))
        #expect(RoomScene.normalizedName(" \n ").isEmpty)
    }

    @Test func editingKeepsSpacesButNotLines() {
        #expect(RoomScene.editingName("Работа ") == "Работа ")
        #expect(RoomScene.editingName("a\nb") == "a b")
        #expect(RoomScene.editingName(String(repeating: "x", count: 100)).count == RoomScene.maxNameLength)
    }

    @Test func longOldNameIsShortenedInMenu() {
        let old = RoomScene(name: String(repeating: "слово ", count: 20) + "\nконец", room: .default, entries: [:])
        #expect(old.menuTitle.count <= RoomScene.maxNameLength)
        #expect(old.menuTitle.hasSuffix("…"))
        #expect(!old.menuTitle.contains { $0.isNewline })
        #expect(RoomScene(name: "Работа", room: .default, entries: [:]).menuTitle == "Работа")
    }

    @Test func captureTakesOnlyPlacedRoomSources() {
        let channels: [String: ChannelSettings] = [
            "music": ChannelSettings(prefersRoom: true, position: left, isBackground: true, barrier: .object),
            "safari": ChannelSettings(prefersRoom: false, position: behind),
            "new": ChannelSettings(prefersRoom: true, position: nil),
        ]
        let scene = RoomScene.capture(name: "S", room: RoomPreset.cafe.acoustics, channels: channels)
        #expect(scene.room == RoomPreset.cafe.acoustics)
        #expect(scene.entries == ["music": .init(position: left, isBackground: true, barrier: .object)])
    }

    @Test func applyMovesOthersToMixerAndKeepsVolume() {
        let scene = RoomScene(
            name: "S", room: RoomPreset.hall.acoustics,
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
        let scene = RoomScene(name: "S", room: RoomPreset.hall.acoustics, entries: ["tv": .init(position: left, isBackground: true, barrier: .none)])
        let result = scene.apply(to: [:])
        #expect(result["tv"] == ChannelSettings(prefersRoom: true, position: left, isBackground: true))
    }

    /// "Фон" в сцене помнит, куда источник вернётся при выключении.
    @Test func sceneKeepsPlaceBeforeBackground() {
        let channels = ["tv": ChannelSettings(prefersRoom: true, position: behind, isBackground: true, positionBeforeBackground: left)]
        let scene = RoomScene.capture(name: "S", room: .default, channels: channels)
        #expect(scene.entries["tv"]?.positionBeforeBackground == left)
        #expect(scene.apply(to: [:])["tv"]?.positionBeforeBackground == left)
    }

    /// Сцены и настройки, записанные до этого поля, читаются без него.
    @Test func oldFilesHaveNoPlaceBeforeBackground() throws {
        let entry = #"{"position": {"x": 0, "y": 0, "z": -2}, "isBackground": true, "barrier": "none"}"#
        #expect(try JSONDecoder().decode(RoomScene.Entry.self, from: Data(entry.utf8)).positionBeforeBackground == nil)
        let settings = #"{"volume": 0.5, "isBackground": true}"#
        #expect(try JSONDecoder().decode(ChannelSettings.self, from: Data(settings.utf8)).positionBeforeBackground == nil)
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
