import CoreAudio
import Foundation
import Observation
import os

/// Канал микшера одного приложения: настройки для UI + владение tap'ом, aggregate'ом и источником в движке.
@MainActor
@Observable
final class MixerChannel: Identifiable {
    static let maxVolume: Float = 1.5
    /// Сколько держать память кольца после отключения - страховка от последнего render-цикла.
    static let streamReleaseDelay: Duration = .milliseconds(500)
    /// Пауза на переключение ветки / "Фона" / препятствия: gain-ramp рендера (~12 мс до 95 %) успевает дойти до нуля.
    static let modeSwitchMute: Duration = .milliseconds(30)

    /// Bundle ID приложения.
    let id: String
    var volume: Float = 1 { didSet { applyGain() } }
    var isMuted = false { didSet { applyGain() } }
    /// Выбор пользователя. Реально в комнате источник, только пока выход - наушники (`isRoomActive`).
    var prefersRoom = false { didSet { if prefersRoom != oldValue { syncEngine() } } }
    /// Пресет источника "Фон": компрессор в ветке комнаты. Позицию ставит `AppAudioStore`.
    var isBackground = false { didSet { if isBackground != oldValue { syncEngine() } } }
    /// Препятствие между источником и слушателем.
    var barrier: AcousticsModel.Barrier = .none { didSet { if barrier != oldValue { syncEngine() } } }
    /// Позиция в комнате (метры, AVAudio3D). `nil` - ещё не размещался; ставит `AppAudioStore`.
    var position: RoomPosition? { didSet { if let position, position != oldValue { smoother.move(id: id, to: position) } } }
    /// Наушники ли сейчас на выходе. Пишет `AppAudioStore`.
    var roomAvailable = false { didSet { if roomAvailable != oldValue { syncEngine() } } }

    var isRoomActive: Bool { prefersRoom && roomAvailable }
    /// 0...1 для индикатора.
    private(set) var level: Float = 0
    /// Задержка и состояние кольца для Debug-меню; `nil`, пока канал не подключён.
    private(set) var debugStats: SourceStream.Stats?

    @ObservationIgnored private let engine: SpatialEngine
    @ObservationIgnored private let smoother: PositionSmoother
    /// Режим, в котором ветка сейчас подключена в движке.
    @ObservationIgnored private var engineMode: SourceMode = .mixer
    /// "Фон" и препятствие, как они сейчас выставлены в движке.
    @ObservationIgnored private var engineBackground = false
    @ObservationIgnored private var engineBarrier: AcousticsModel.Barrier = .none
    /// Пока идёт переключение ветки, gain держится в нуле.
    @ObservationIgnored private var isSwitchingMode = false
    @ObservationIgnored private var modeSwitchTask: Task<Void, Never>?
    @ObservationIgnored private var tap: ProcessTapSource?
    @ObservationIgnored private var device: TapAggregateDevice?
    @ObservationIgnored private var levelDB = LevelMeter.floorDB
    /// Набор процессов, на котором последняя попытка подключения упала - не повторяем её каждую секунду.
    @ObservationIgnored private var failedProcesses: Set<AudioObjectID>?

    private static let log = Logger(subsystem: "com.local.roommix", category: "MixerChannel")

    init(id: String, engine: SpatialEngine, smoother: PositionSmoother) {
        self.id = id
        self.engine = engine
        self.smoother = smoother
    }

    var isAttached: Bool { device != nil }
    var tappedProcesses: Set<AudioObjectID> { Set(tap?.processes ?? []) }

    private var effectiveGain: Float { isMuted || isSwitchingMode ? 0 : min(Self.maxVolume, max(0, volume)) }
    private var wantedMode: SourceMode { isRoomActive ? .room : .mixer }
    private var currentPosition: RoomPosition { position ?? .front }

    /// Подключить или обновить tap под указанный набор процессов.
    func connect(processes: Set<AudioObjectID>, name: String, outputUID: String) {
        guard !processes.isEmpty else { disconnect(); return }
        if let tap, device != nil {
            do {
                try tap.update(processes: Array(processes))
                return
            } catch {
                Self.log.error("\(self.id, privacy: .public) update tap: \(String(describing: error), privacy: .public)")
                disconnect()
            }
        }
        guard failedProcesses != processes else { return }
        do {
            let tap = try ProcessTapSource(processes: Array(processes), name: name)
            let device: TapAggregateDevice
            do {
                device = try TapAggregateDevice(
                    tap: tap, outputUID: outputUID, gain: effectiveGain, readerFrames: engine.readerBlockFrames
                )
            } catch {
                tap.destroy()
                throw error
            }
            do {
                smoother.jump(id: id, to: currentPosition)
                try engine.attach(id: id, stream: device.stream, mode: wantedMode, position: currentPosition)
                engineMode = wantedMode
                applyEffects()
            } catch {
                // Без движка приложение было бы немым (tap глушит оригинал) - снимаем tap, звук идёт напрямую.
                device.destroy()
                tap.destroy()
                Self.retire(device.stream)
                throw error
            }
            self.tap = tap
            self.device = device
            failedProcesses = nil
        } catch {
            failedProcesses = processes
            Self.log.error("\(self.id, privacy: .public) connect: \(String(describing: error), privacy: .public)")
        }
    }

    /// Нода движка -> aggregate (он ссылается на tap) -> tap. После этого звук приложения снова идёт напрямую.
    func disconnect() {
        modeSwitchTask?.cancel()
        modeSwitchTask = nil
        isSwitchingMode = false
        engine.detach(id: id)
        if let device {
            device.destroy()
            Self.retire(device.stream)
        }
        device = nil
        tap?.destroy()
        tap = nil
        resetLevel()
        if debugStats != nil { debugStats = nil }
    }

    /// Сбросить "запомненную неудачу" (например, после смены устройства).
    func clearFailure() { failedProcesses = nil }

    /// Движок перезапустился с другим размером блока - пересчитать запас кольца.
    func readerBlockSizeChanged(_ readerFrames: Int) {
        guard let device else { return }
        device.stream.setBlockSizes(writerFrames: device.writerFrames, readerFrames: readerFrames)
    }

    func tickMeter(elapsed: Float) {
        let peak = device?.stream.takePeak() ?? 0
        levelDB = LevelMeter.next(previousDB: levelDB, blockPeak: peak, elapsed: elapsed)
        let normalized = LevelMeter.normalized(levelDB)
        if normalized != level { level = normalized }
    }

    /// Обновить Debug-статистику (сглаженная задержка).
    func tickDebug() {
        guard let stream = device?.stream else { return }
        var stats = stream.stats()
        if let pipeline = stats.pipeline {
            stats.pipeline = LatencyProbe.smoothed(previous: debugStats?.pipeline, next: pipeline)
        } else {
            stats.pipeline = debugStats?.pipeline
        }
        if stats != debugStats { debugStats = stats }
    }

    private func resetLevel() {
        levelDB = LevelMeter.floorDB
        if level != 0 { level = 0 }
    }

    private func applyGain() {
        device?.stream.setGain(effectiveGain)
    }

    private var needsEngineSync: Bool {
        wantedMode != engineMode || isBackground != engineBackground || barrier != engineBarrier
    }

    private func applyEffects() {
        engine.setBackground(id: id, isBackground)
        engine.setBarrier(id: id, barrier)
        engineBackground = isBackground
        engineBarrier = barrier
    }

    /// Привести движок к настройкам канала без щелчка: gain -> 0, ждём ramp, переподключаем ветку /
    /// включаем компрессор / препятствие, gain обратно. Повторные изменения во время паузы просто
    /// меняют цель - побеждает последнее. В стерео-ветке "Фон" и препятствие не слышны - сразу.
    private func syncEngine() {
        guard device != nil, modeSwitchTask == nil, needsEngineSync else { return }
        if wantedMode == .mixer, engineMode == .mixer {
            applyEffects()
            return
        }
        isSwitchingMode = true
        applyGain()
        modeSwitchTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: Self.modeSwitchMute)
            guard let self, !Task.isCancelled else { return }
            let mode = wantedMode
            do {
                if mode != engineMode {
                    try engine.setMode(id: id, mode)
                    engineMode = mode
                    if mode == .room { smoother.jump(id: id, to: currentPosition) }
                }
            } catch {
                Self.log.error("\(self.id, privacy: .public) mode: \(String(describing: error), privacy: .public)")
            }
            applyEffects()
            modeSwitchTask = nil
            isSwitchingMode = false
            applyGain()
        }
    }

    /// Отпустить память кольца не сразу: IOProc уже уничтожен, нода отсоединена, но держим запас.
    private static func retire(_ stream: SourceStream) {
        Task { @MainActor in
            try? await Task.sleep(for: streamReleaseDelay)
            withExtendedLifetime(stream) {}
        }
    }
}
