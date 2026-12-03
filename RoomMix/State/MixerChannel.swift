import CoreAudio
import Foundation
import Observation
import os

/// Канал микшера одного приложения: настройки для UI + владение tap'ом, aggregate'ом и источником в движке.
@MainActor
@Observable
final class MixerChannel: Identifiable {
    nonisolated static let maxVolume: Float = 1.5

    /// Громкость, которая на экране выглядит как 100 % (слайдер редко попадает точно в 1).
    nonisolated static func isUnity(_ volume: Float) -> Bool {
        (volume * 100).rounded() == 100
    }
    /// Сколько держать память кольца после отключения - страховка от последнего render-цикла.
    static let streamReleaseDelay: Duration = .milliseconds(500)
    /// Пауза на переключение ветки / "Фона" / препятствия: gain-ramp рендера (~12 мс до 95 %) успевает дойти до нуля.
    static let modeSwitchMute: Duration = .milliseconds(30)

    /// Bundle ID приложения.
    let id: String
    var volume: Float = 1 { didSet { applyGain(); settingsChanged(volume != oldValue) } }
    var isMuted = false { didSet { applyGain(); settingsChanged(isMuted != oldValue) } }
    /// Выбор пользователя. Реально в комнате источник, только пока выход - наушники (`isRoomActive`).
    var prefersRoom = false { didSet { if prefersRoom != oldValue { syncEngine(); settingsChanged() } } }
    /// Пресет источника "Фон": компрессор в ветке комнаты. Позицию ставит `AppAudioStore`.
    var isBackground = false { didSet { if isBackground != oldValue { syncEngine(); settingsChanged() } } }
    /// Где источник стоял до включения "Фона". Пишет `AppAudioStore`.
    var positionBeforeBackground: RoomPosition? { didSet { if positionBeforeBackground != oldValue { settingsChanged() } } }
    /// Препятствие между источником и слушателем.
    var barrier: AcousticsModel.Barrier = .none { didSet { if barrier != oldValue { syncEngine(); settingsChanged() } } }
    /// Позиция в комнате (метры, AVAudio3D). `nil` - ещё не размещался; ставит `AppAudioStore`.
    var position: RoomPosition? {
        didSet {
            guard position != oldValue else { return }
            if let position { smoother.move(id: id, to: position) }
            settingsChanged()
        }
    }
    /// Наушники ли сейчас на выходе. Пишет `AppAudioStore`.
    var roomAvailable = false { didSet { if roomAvailable != oldValue { syncEngine() } } }
    /// Ветка комнаты не ожила даже после пересборки движка (watchdog) - источник играет в стерео,
    /// пока пользователь не включит комнату заново или не сменится устройство. Пишет `AppAudioStore`.
    var roomFailed = false { didSet { if roomFailed != oldValue { syncEngine() } } }

    var isRoomActive: Bool { prefersRoom && roomAvailable && !roomFailed }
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
    /// Идёт пересоздание aggregate'а (смена устройства / watchdog): tap жив и заглушен, gain в нуле.
    @ObservationIgnored private(set) var isRebinding = false
    /// Вложенные "провалы" громкости на время скачкообразных изменений сцены (см. `beginDip`).
    @ObservationIgnored private var dipCount = 0
    /// Счётчик overflow кольца на прошлой проверке watchdog'а.
    @ObservationIgnored private var lastOverflowFrames: UInt64?
    /// Watchdog: tap отдаёт тишину, хотя приложение играет (`SourceWatchdog.SilenceTracker`).
    @ObservationIgnored private var silence = SourceWatchdog.SilenceTracker()
    /// Сохраняемые настройки изменились. Пишет `AppAudioStore`.
    @ObservationIgnored var onSettingsChange: (() -> Void)?

    private static let log = Logger(subsystem: "com.local.roommix", category: "MixerChannel")

    init(id: String, engine: SpatialEngine, smoother: PositionSmoother, settings: ChannelSettings? = nil) {
        self.id = id
        self.engine = engine
        self.smoother = smoother
        if let settings {
            // До подключения к движку: didSet здесь ничего не трогает, кроме сглаживателя позиции.
            volume = settings.volume
            isMuted = settings.isMuted
            prefersRoom = settings.prefersRoom
            position = settings.position
            isBackground = settings.isBackground
            positionBeforeBackground = settings.positionBeforeBackground
            barrier = settings.barrier
        }
    }

    /// То, что сохраняется между запусками.
    var settings: ChannelSettings {
        ChannelSettings(
            volume: volume, isMuted: isMuted, prefersRoom: prefersRoom, position: position,
            isBackground: isBackground, positionBeforeBackground: positionBeforeBackground, barrier: barrier
        )
    }

    /// Применить расстановку сцены (громкость и mute не трогаются).
    func applyRoom(_ settings: ChannelSettings) {
        position = settings.position
        isBackground = settings.isBackground
        positionBeforeBackground = settings.positionBeforeBackground
        barrier = settings.barrier
        prefersRoom = settings.prefersRoom
    }

    var isAttached: Bool { device != nil }
    var tappedProcesses: Set<AudioObjectID> { Set(tap?.processes ?? []) }

    private var effectiveGain: Float {
        isMuted || isSwitchingMode || isRebinding || dipCount > 0 ? 0 : min(Self.maxVolume, max(0, volume))
    }
    private var wantedMode: SourceMode { isRoomActive ? .room : .mixer }
    private var currentPosition: RoomPosition { position ?? .front }

    /// Подключить или обновить tap под указанный набор процессов.
    func connect(processes: Set<AudioObjectID>, name: String, outputUID: String) {
        guard !processes.isEmpty else { disconnect(); return }
        guard !isRebinding else { return }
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
            self.tap = tap
            do {
                try attachAggregate(outputUID: outputUID, initialGain: effectiveGain)
            } catch {
                self.tap = nil
                tap.destroy()
                throw error
            }
            failedProcesses = nil
        } catch {
            failedProcesses = processes
            Self.log.error("\(self.id, privacy: .public) connect: \(String(describing: error), privacy: .public)")
        }
    }

    // MARK: - Пересоздание aggregate'а без отпускания tap'а

    /// Шаг 1: gain -> 0 (ramp рендера), tap в режим "всегда заглушен" - пока aggregate'а нет,
    /// оригинал приложения не прорвётся на новое устройство.
    func beginRebind() {
        guard device != nil, !isRebinding else { return }
        modeSwitchTask?.cancel()
        modeSwitchTask = nil
        isSwitchingMode = false
        isRebinding = true
        applyGain()
        do {
            try tap?.setMuteBehavior(.muted)
        } catch {
            Self.log.error("\(self.id, privacy: .public) mute tap: \(String(describing: error), privacy: .public)")
        }
    }

    /// Шаг 2: снять ноду и aggregate (старое устройство может быть уже мёртвым). Tap остаётся.
    func dropAggregate() {
        guard isRebinding else { return }
        engine.detach(id: id)
        if let device {
            device.destroy()
            Self.retire(device.stream)
        }
        device = nil
        lastOverflowFrames = nil
        silence.restartCounters()
    }

    /// Шаг 3: новый aggregate на тот же tap -> нода -> gain плавно вверх, tap обратно в `mutedWhenTapped`.
    /// Без устройства (или при ошибке) канал отключается полностью - звук приложения идёт напрямую.
    func finishRebind(outputUID: String?) {
        guard isRebinding else { return }
        dropAggregate()
        isRebinding = false
        guard let outputUID, let tap else { disconnect(); return }
        do {
            try attachAggregate(outputUID: outputUID, initialGain: 0)
            applyGain()
            try tap.setMuteBehavior(.mutedWhenTapped)
        } catch {
            Self.log.error("\(self.id, privacy: .public) rebind: \(String(describing: error), privacy: .public)")
            disconnect()
        }
    }

    /// Watchdog: движок перестал опрашивать ноду - писатель упирается в полное кольцо и всё уходит в overflow.
    /// `true` - канал завис, его надо пересоздать.
    func checkStalled(elapsed: TimeInterval) -> Bool {
        guard let stream = device?.stream, !isRebinding else { lastOverflowFrames = nil; return false }
        let overflow = stream.stats().overflowFrames
        defer { lastOverflowFrames = overflow }
        guard let previous = lastOverflowFrames, overflow >= previous else { return false }
        return SourceWatchdog.isStalled(overflowDelta: overflow - previous, elapsed: elapsed, sampleRate: stream.sampleRate)
    }

    /// Watchdog: `true` - tap "оглох" (см. `SourceWatchdog.SilenceTracker`), его надо пересоздать.
    func checkDeaf(elapsed: TimeInterval, sourcePlaying: Bool) -> Bool {
        guard let stream = device?.stream, !isRebinding, modeSwitchTask == nil else {
            silence.restartCounters()
            return false
        }
        let stats = stream.stats()
        return silence.update(
            inputFrames: stats.inputFrames, audibleFrames: stats.audibleFrames,
            elapsed: elapsed, sourcePlaying: sourcePlaying
        )
    }

    /// Новый tap и aggregate на те же процессы. Сначала создаётся новый tap (`mutedWhenTapped`),
    /// и только потом снимается старый - оригинал приложения не прорывается напрямую.
    /// Старый tap отдавал нули, так что скачка громкости нет.
    func recreateTap(name: String, outputUID: String) {
        guard let oldTap = tap, device != nil, !isRebinding, modeSwitchTask == nil else { return }
        let newTap: ProcessTapSource
        do {
            newTap = try ProcessTapSource(processes: oldTap.processes, name: name)
        } catch {
            Self.log.error("\(self.id, privacy: .public) recreate tap: \(String(describing: error), privacy: .public)")
            return
        }
        engine.detach(id: id)
        if let device {
            device.destroy()
            Self.retire(device.stream)
        }
        device = nil
        lastOverflowFrames = nil
        tap = newTap
        oldTap.destroy()
        do {
            try attachAggregate(outputUID: outputUID, initialGain: effectiveGain)
        } catch {
            Self.log.error("\(self.id, privacy: .public) recreate aggregate: \(String(describing: error), privacy: .public)")
            disconnect()
        }
    }

    /// Новый aggregate на текущий tap и нода в движке в нужной ветке.
    private func attachAggregate(outputUID: String, initialGain: Float) throws {
        guard let tap else { return }
        let device = try TapAggregateDevice(
            tap: tap, outputUID: outputUID, gain: initialGain,
            bufferFrames: engine.ioBufferFrames, readerFrames: engine.readerBlockFrames
        )
        do {
            smoother.jump(id: id, to: currentPosition)
            try engine.attach(id: id, stream: device.stream, mode: wantedMode, position: currentPosition)
            engineMode = wantedMode
            applyEffects()
        } catch {
            // Без движка приложение было бы немым (tap глушит оригинал) - вызывающий снимает tap.
            device.destroy()
            Self.retire(device.stream)
            throw error
        }
        self.device = device
        silence.restartCounters()
    }

    /// Нода движка -> aggregate (он ссылается на tap) -> tap. После этого звук приложения снова идёт напрямую.
    func disconnect() {
        modeSwitchTask?.cancel()
        modeSwitchTask = nil
        isSwitchingMode = false
        isRebinding = false
        lastOverflowFrames = nil
        silence = SourceWatchdog.SilenceTracker()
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

    /// Gain -> 0 (ramp рендера) на время изменения, которое в движке нельзя сгладить:
    /// заводской reverb, скачок ориентации слушателя. Вложенные вызовы считаются.
    func beginDip() {
        dipCount += 1
        applyGain()
    }

    /// Gain обратно (ramp рендера), когда закончился последний провал.
    func endDip() {
        dipCount = max(0, dipCount - 1)
        applyGain()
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

    #if DEBUG
    /// Режим снимков (`SnapshotMode`): уровень индикатора без tap'а.
    func setSnapshotLevel(_ value: Float) { level = value }
    #endif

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

    private func settingsChanged(_ changed: Bool = true) {
        if changed { onSettingsChange?() }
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
