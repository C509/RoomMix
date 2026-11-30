import AppKit
import CoreAudio
import Observation
import os

/// Привязка звуковой сцены комнаты при повороте головы.
enum SceneAnchor: Sendable {
    /// Источники остаются у экрана: поворот головы компенсируется.
    case screen
    /// Сцена поворачивается вместе с головой (как обычные наушники).
    case head
}

/// Состояние микшера для UI: звучащие приложения и их каналы (громкость, mute, уровень).
///
/// Жизнь канала привязана к процессам, а не к "играет сейчас": tap создаётся при первом
/// воспроизведении и живёт, пока жив хотя бы один из перехваченных процессов. Так пауза/старт
/// не дают "прострела" исходного звука на старой громкости.
@MainActor
@Observable
final class AppAudioStore {
    private(set) var sources: [AudioSource] = []
    /// Каналы по bundle ID. Настройки живут всю сессию, даже когда приложение замолчало.
    private(set) var channels: [String: MixerChannel] = [:]
    /// Параметры выхода движка для Debug-меню.
    private(set) var engineInfo: SpatialEngine.DebugInfo?
    /// Выход - наушники: только тогда доступен режим "Комната".
    private(set) var isHeadphones = false
    /// Помещение комнаты: reverb и критическое расстояние (от него зависит место "Фона").
    var roomPreset: RoomPreset = .default {
        didSet {
            guard roomPreset != oldValue else { return }
            engine.setRoomPreset(roomPreset)
            replaceBackgroundSources()
        }
    }

    /// Привязка сцены. "К экрану" работает, только пока есть данные о голове.
    var sceneAnchor: SceneAnchor = .screen {
        didSet { if sceneAnchor != oldValue { applyHeadTracking() } }
    }
    /// Датчики головы (AirPods / Beats). Работает, пока выход - наушники и в комнате кто-то есть.
    let headTracker = HeadTracker()
    #if DEBUG
    private(set) var headDebug: HeadTracker.DebugInfo?
    #endif

    /// Звучащие источники, которые пользователь поместил в комнату.
    var roomSources: [AudioSource] { sources.filter { channels[$0.id]?.prefersRoom == true } }

    @ObservationIgnored private let monitor = ProcessMonitor()
    @ObservationIgnored private let outputMonitor = OutputDeviceMonitor()
    @ObservationIgnored private let resolver = ProcessInfoResolver()
    @ObservationIgnored private let engine: SpatialEngine
    @ObservationIgnored private let smoother: PositionSmoother
    @ObservationIgnored private var debugElapsed: Float = 0
    @ObservationIgnored private var terminateObserver: (any NSObjectProtocol)?
    @ObservationIgnored private var isRunning = false
    @ObservationIgnored private var names: [String: String] = [:]
    @ObservationIgnored private var outputUID: String?
    @ObservationIgnored private var meterTimer: Timer?
    @ObservationIgnored private var lastMeterTick: TimeInterval = 0
    /// Поворот головы компенсируется нашей ориентацией слушателя (нет entitlement'а head-pose).
    @ObservationIgnored private var compensatesManually = false

    private static let log = Logger(subsystem: "com.local.roommix", category: "AppAudioStore")
    private static let meterInterval: TimeInterval = 1.0 / 30

    init() {
        let engine = SpatialEngine()
        self.engine = engine
        smoother = PositionSmoother { id, position in engine.setPosition(id: id, position) }
        headTracker.onOrientation = { [weak self] head in
            guard let self, compensatesManually else { return }
            engine.setListenerOrientation(HeadPose.listenerOrientation(head))
        }
    }

    func start() {
        guard !isRunning else { return }
        isRunning = true
        engine.onReaderBlockSizeChange = { [weak self] frames in
            guard let self else { return }
            for channel in channels.values { channel.readerBlockSizeChanged(frames) }
        }
        let bypass = Bundle.main.object(forInfoDictionaryKey: "AVGameBypassSystemSpatialAudio")
        Self.log.notice(
            "head-pose \(SpatialEntitlements.headPose), profile \(SpatialEntitlements.personalizedHRTF), bypass key \(String(describing: bypass), privacy: .public)"
        )
        applyOutputDevice()
        applyHeadTracking()
        outputMonitor.onChange = { [weak self] in self?.outputDeviceChanged() }
        outputMonitor.onKindChange = { [weak self] kind in self?.outputKindChanged(kind) }
        monitor.onChange = { [weak self] processes in self?.update(processes) }
        do {
            try outputMonitor.start()
            outputKindChanged(outputMonitor.kind)
            try monitor.start()
        } catch {
            Self.log.error("start: \(String(describing: error), privacy: .public)")
        }
        terminateObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.stop() }
        }
    }

    /// Снимает все tap'ы и aggregate-устройства: звук приложений возвращается напрямую.
    func stop() {
        guard isRunning else { return }
        isRunning = false
        setMetering(false)
        monitor.stop()
        monitor.onChange = nil
        headTracker.stop()
        outputMonitor.stop()
        outputMonitor.onChange = nil
        for channel in channels.values { channel.disconnect() }
        engine.stop()
        if let terminateObserver { NotificationCenter.default.removeObserver(terminateObserver) }
        terminateObserver = nil
    }

    func channel(for source: AudioSource) -> MixerChannel? { channels[source.id] }

    /// Переключить источник Микшер / Комната. При первом входе в комнату источник ставится
    /// на свободный азимут, дальше помнит своё место.
    func setRoom(_ inRoom: Bool, for channel: MixerChannel) {
        if inRoom, channel.position == nil {
            let placed = channels.values.filter { $0.position != nil }.count
            channel.position = RoomGeometry.initialPosition(index: placed)
        }
        channel.prefersRoom = inRoom
        refreshHeadTracker()
    }

    /// Пресет "Фон": источник уходит за критическое расстояние, назад-вбок (SPEC §2.3),
    /// включается компрессор. Выключение оставляет источник на месте - его можно перетащить.
    func setBackground(_ isBackground: Bool, for channel: MixerChannel) {
        if isBackground {
            let others = channels.values.filter { $0 !== channel && $0.isBackground }.count
            channel.position = backgroundPosition(index: others)
        }
        channel.isBackground = isBackground
    }

    /// Индикаторы обновляются только пока поповер на экране.
    func setMetering(_ active: Bool) {
        meterTimer?.invalidate()
        meterTimer = nil
        guard active else { return }
        lastMeterTick = ProcessInfo.processInfo.systemUptime
        let timer = Timer(timeInterval: Self.meterInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tickMeters() }
        }
        RunLoop.main.add(timer, forMode: .common)
        meterTimer = timer
    }

    // MARK: - Private

    private func backgroundPosition(index: Int) -> RoomPosition {
        let distance = AcousticsModel.backgroundDistance(
            criticalDistance: roomPreset.criticalDistance, limit: RoomGeometry.maxDistance
        )
        let p = AcousticsModel.position(distance: distance, azimuthDegrees: AcousticsModel.backgroundAzimuth(index: index))
        return RoomPosition(x: p.x, y: p.y, z: p.z)
    }

    /// Критическое расстояние сменилось - фоновые источники переезжают (по порядку ID, стабильно).
    private func replaceBackgroundSources() {
        let background = channels.values.filter(\.isBackground).sorted { $0.id < $1.id }
        for (index, channel) in background.enumerated() {
            channel.position = backgroundPosition(index: index)
        }
    }

    private func update(_ processes: [AudioProcess]) {
        resolver.prune(keeping: Set(processes.map(\.pid)))
        let grouped = SourceGrouping.group(processes, excludingBundleID: Bundle.main.bundleIdentifier) {
            resolver.identity(for: $0)
        }

        // Каналы создаём до публикации sources, чтобы строка UI сразу нашла свой канал.
        for source in grouped where channels[source.id] == nil {
            let channel = MixerChannel(id: source.id, engine: engine, smoother: smoother)
            channel.roomAvailable = isHeadphones
            channels[source.id] = channel
        }
        if grouped != sources { sources = grouped }
        refreshHeadTracker()
        syncTaps(alive: Set(processes.map(\.objectID)), playing: grouped)
    }

    /// Новый набор процессов канала = (ранее перехваченные, которые ещё живы) ∪ (играющие сейчас).
    private func syncTaps(alive: Set<AudioObjectID>, playing: [AudioSource]) {
        let playingByID = Dictionary(uniqueKeysWithValues: playing.map { ($0.id, $0) })
        for source in playing { names[source.id] = source.name }

        for (bundleID, channel) in channels {
            let wanted = channel.tappedProcesses.intersection(alive)
                .union(playingByID[bundleID]?.processObjectIDs ?? [])
            if wanted.isEmpty {
                if channel.isAttached { channel.disconnect() }
                continue
            }
            guard let outputUID else { continue }
            if wanted != channel.tappedProcesses || !channel.isAttached {
                channel.connect(processes: wanted, name: names[bundleID] ?? bundleID, outputUID: outputUID)
            }
        }
    }

    /// Aggregate привязан к конкретному выходу - при смене пересоздаём все; движок переключаем первым.
    private func outputDeviceChanged() {
        let previousUID = outputUID
        applyOutputDevice()
        let newUID = outputUID
        guard newUID != previousUID else { return }
        for (bundleID, channel) in channels where channel.isAttached {
            let processes = channel.tappedProcesses
            channel.disconnect()
            channel.clearFailure()
            if let newUID {
                channel.connect(processes: processes, name: names[bundleID] ?? bundleID, outputUID: newUID)
            }
        }
        for channel in channels.values { channel.clearFailure() }
        monitor.refresh()
    }

    /// Наушники отключены - источники комнаты уходят в стерео; подключены - возвращаются.
    private func outputKindChanged(_ kind: OutputKind) {
        let headphones = kind == .headphones
        if headphones != isHeadphones { isHeadphones = headphones }
        for channel in channels.values { channel.roomAvailable = headphones }
        refreshHeadTracker()
        applyHeadTracking()
    }

    /// Датчики нужны, только когда комната звучит в наушниках: иначе удерживать нечего
    /// (и незачем спрашивать доступ к движению).
    private func refreshHeadTracker() {
        let needed = isRunning && isHeadphones && channels.values.contains(where: \.prefersRoom)
        if needed { headTracker.start() } else { headTracker.stop() }
    }

    /// "К экрану": с entitlement'ом поворот делает сам AVAudioEngine, без него - мы по `HeadTracker`.
    /// "К голове" или колонки: слушатель смотрит строго вперёд.
    private func applyHeadTracking() {
        let compensate = sceneAnchor == .screen && isHeadphones
        engine.setSystemHeadTracking(compensate && SpatialEntitlements.headPose)
        compensatesManually = compensate && !SpatialEntitlements.headPose
        engine.setListenerOrientation(HeadPose.listenerOrientation(compensatesManually ? headTracker.pose : .zero))
    }

    private func tickMeters() {
        let now = ProcessInfo.processInfo.systemUptime
        let elapsed = Float(now - lastMeterTick)
        lastMeterTick = now
        for source in sources { channels[source.id]?.tickMeter(elapsed: elapsed) }
        #if DEBUG
        debugElapsed += elapsed
        if debugElapsed >= 0.5 {
            debugElapsed = 0
            for source in sources { channels[source.id]?.tickDebug() }
            let info = engine.debugInfo
            if info != engineInfo { engineInfo = info }
            let head = headTracker.takeDebugInfo()
            if head != headDebug { headDebug = head }
        }
        #endif
    }

    /// Прочитать текущий выход и привязать к нему движок.
    private func applyOutputDevice() {
        do {
            let output = try OutputDeviceMonitor.currentOutput()
            outputUID = output.uid
            try engine.setOutputDevice(output.device)
        } catch {
            if (try? OutputDeviceMonitor.currentOutput()) == nil { outputUID = nil }
            Self.log.error("output device: \(String(describing: error), privacy: .public)")
        }
    }
}
