import AppKit
import CoreAudio
import Observation
import os

/// Привязка звуковой сцены комнаты при повороте головы.
enum SceneAnchor: String, Codable, Sendable {
    /// Источники остаются у экрана: поворот головы компенсируется.
    case screen
    /// Сцена поворачивается вместе с головой (как обычные наушники).
    case head
}

/// Кто сейчас показывает индикаторы уровня: таймер работает, пока виден хотя бы один.
enum MeteringClient: Sendable {
    case popover
    case roomWindow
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
    /// Помещение комнаты (ползунки «Размер» / «Эхо»): reverb и критическое расстояние (от него - место "Фона").
    /// Менять через `adjustRoom` (живьём, со сглаживанием) или `selectRoom` (скачком, под провалом gain).
    private(set) var room: RoomAcoustics = .default

    /// Привязка сцены. "К экрану" работает, только пока есть данные о голове.
    var sceneAnchor: SceneAnchor = .screen {
        didSet {
            guard sceneAnchor != oldValue else { return }
            applyHeadTracking()
            scheduleSave()
        }
    }
    /// Окно "Комната" поверх других окон. Уровень окна выставляет `RoomWindowController`.
    var roomWindowOnTop = false {
        didSet { if roomWindowOnTop != oldValue { scheduleSave() } }
    }
    /// Сохранённые расстановки комнаты, по имени.
    private(set) var scenes: [RoomScene] = []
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
    @ObservationIgnored private let roomSmoother: RoomAcousticsSmoother
    /// Отложенный выбор заводского reverb после движения ползунка (клавиатура и VoiceOver не сообщают конец жеста).
    @ObservationIgnored private var roomCommitTask: Task<Void, Never>?
    #if DEBUG
    /// Режим снимков: фейковые источники, звук не запускается (`loadSnapshotFixture`).
    @ObservationIgnored private(set) var isSnapshot = false
    #endif
    /// Ползунок помещения держат мышью (`beginRoomEdit` … `commitRoom`).
    @ObservationIgnored private var isEditingRoom = false
    @ObservationIgnored private var debugElapsed: Float = 0
    @ObservationIgnored private var terminateObserver: (any NSObjectProtocol)?
    @ObservationIgnored private var isRunning = false
    @ObservationIgnored private var names: [String: String] = [:]
    @ObservationIgnored private var outputUID: String?
    @ObservationIgnored private var meterTimer: Timer?
    @ObservationIgnored private var meteringClients: Set<MeteringClient> = []
    @ObservationIgnored private var lastMeterTick: TimeInterval = 0
    /// Поворот головы компенсируется нашей ориентацией слушателя (нет entitlement'а head-pose).
    @ObservationIgnored private var compensatesManually = false
    @ObservationIgnored private let persistence: PersistenceStore
    /// Настройки всех приложений, когда-либо звучавших (а не только живых каналов) - то, что пишется в файл.
    @ObservationIgnored private var savedChannels: [String: ChannelSettings] = [:]
    /// Пересоздание aggregate'ов после смены устройства / частоты.
    @ObservationIgnored private var rebindTask: Task<Void, Never>?
    @ObservationIgnored private var watchdogTimer: Timer?
    @ObservationIgnored private var lastWatchdogTick: TimeInterval = 0
    /// Когда watchdog пересобирал движок (uptime) - для эскалации `SourceWatchdog.recovery`.
    @ObservationIgnored private var watchdogRebuilds: [TimeInterval] = []
    /// До этого момента watchdog не судит: движок только что пересобран и копит запас.
    @ObservationIgnored private var watchdogQuietUntil: TimeInterval = 0

    private static let log = Logger(subsystem: "com.local.roommix", category: "AppAudioStore")
    private static let meterInterval: TimeInterval = 1.0 / 30
    /// Ramp gain к нулю перед сменой устройства (рендер доходит до ~95 % за 12 мс).
    static let rebindFade: Duration = .milliseconds(20)
    /// Столько без изменений ползунка помещения - и жест считается законченным.
    static let roomCommitDelay: Duration = .milliseconds(400)

    init(persistence: PersistenceStore = PersistenceStore(url: PersistenceStore.defaultURL)) {
        self.persistence = persistence
        let engine = SpatialEngine()
        self.engine = engine
        smoother = PositionSmoother { id, position in engine.setPosition(id: id, position) }
        roomSmoother = RoomAcousticsSmoother(initial: engine.acoustics) { engine.setRoomAcoustics($0) }
        headTracker.onOrientation = { [weak self] head in
            guard let self, compensatesManually else { return }
            engine.setListenerOrientation(HeadPose.listenerOrientation(head))
        }
    }

    func start() {
        guard !isRunning else { return }
        isRunning = true
        LeakAudit.sweep()
        restoreState()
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
        outputMonitor.onFormatChange = { [weak self] in self?.rebindAll(reason: "format", forceEngine: true) }
        outputMonitor.onDeviceDied = { [weak self] in self?.outputDeviceDied() }
        monitor.onChange = { [weak self] processes in self?.update(processes) }
        do {
            try outputMonitor.start()
            outputKindChanged(outputMonitor.kind)
            try monitor.start()
        } catch {
            Self.log.error("start: \(String(describing: error), privacy: .public)")
        }
        startWatchdog()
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
        persistence.save(currentState())
        meteringClients.removeAll()
        meterTimer?.invalidate()
        meterTimer = nil
        watchdogTimer?.invalidate()
        watchdogTimer = nil
        rebindTask?.cancel()
        rebindTask = nil
        roomCommitTask?.cancel()
        roomCommitTask = nil
        monitor.stop()
        monitor.onChange = nil
        headTracker.stop()
        outputMonitor.stop()
        outputMonitor.onChange = nil
        outputMonitor.onFormatChange = nil
        outputMonitor.onDeviceDied = nil
        for channel in channels.values { channel.disconnect() }
        engine.stop()
        LeakAudit.report(context: "stop")
        if let terminateObserver { NotificationCenter.default.removeObserver(terminateObserver) }
        terminateObserver = nil
    }

    func channel(for source: AudioSource) -> MixerChannel? { channels[source.id] }

    /// Переключить источник Микшер / Комната. При первом входе в комнату источник ставится
    /// на свободный азимут, дальше помнит своё место. `position` - явная точка (строку отпустили на плане);
    /// высота при этом остаётся прежней.
    func setRoom(_ inRoom: Bool, for channel: MixerChannel, at position: RoomPosition? = nil) {
        if inRoom, var position {
            position.y = channel.position?.y ?? 0
            channel.position = position
        } else if inRoom, channel.position == nil {
            let placed = channels.values.filter { $0.position != nil }.count
            channel.position = RoomGeometry.initialPosition(index: placed)
        }
        channel.prefersRoom = inRoom
        // Явное включение комнаты - новая попытка после отказа watchdog'а.
        if inRoom { channel.roomFailed = false }
        refreshHeadTracker()
    }

    /// Пресет "Фон": источник уходит за критическое расстояние, назад-вбок (SPEC §2.3),
    /// включается компрессор. Выключение возвращает источник туда, где он стоял до "Фона" (плавно).
    func setBackground(_ isBackground: Bool, for channel: MixerChannel) {
        guard isBackground != channel.isBackground else { return }
        if isBackground {
            channel.positionBeforeBackground = channel.position
            let others = channels.values.filter { $0 !== channel && $0.isBackground }.count
            channel.position = backgroundPosition(index: others)
        } else {
            if let previous = channel.positionBeforeBackground { channel.position = previous }
            channel.positionBeforeBackground = nil
        }
        channel.isBackground = isBackground
    }

    // MARK: - Помещение

    /// Ползунок двигается: уровень и фильтр reverb, `reverbBlend` и место "Фона" - живьём и плавно.
    /// Заводской reverb (скачок) выбирается по окончании жеста: `commitRoom()` или через `roomCommitDelay`.
    func adjustRoom(_ acoustics: RoomAcoustics) {
        guard acoustics != room else { return }
        room = acoustics
        roomSmoother.move(to: acoustics)
        replaceBackgroundSources()
        scheduleSave()
        roomCommitTask?.cancel()
        // Пока ползунок держат мышью, пауза - не конец жеста: коммит по отпусканию.
        guard !isEditingRoom else { return }
        roomCommitTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: Self.roomCommitDelay)
            guard !Task.isCancelled else { return }
            self?.commitRoom()
        }
    }

    /// Ползунок взяли мышью: до отпускания (`commitRoom`) заводской reverb и полка хвоста не меняются.
    func beginRoomEdit() {
        isEditingRoom = true
        roomCommitTask?.cancel()
        roomCommitTask = nil
    }

    /// Жест закончен: ближайший заводской reverb с гистерезисом и полка хвоста.
    /// Если что-то из них сменилось - скачком под провалом громкости комнаты.
    func commitRoom() {
        isEditingRoom = false
        roomCommitTask?.cancel()
        roomCommitTask = nil
        guard ReverbCharacter.nearest(to: room, current: engine.reverbCharacter) != engine.reverbCharacter
            || room.reverbHighShelfGain != engine.reverbShelfGain else { return }
        // Помещение читается в момент применения: при быстрой смене побеждает последнее.
        dipRoom { store in
            store.engine.setReverbCharacter(
                ReverbCharacter.nearest(to: store.room, current: store.engine.reverbCharacter),
                shelfGain: store.room.reverbHighShelfGain
            )
        }
    }

    /// Пресет, сцена, восстановление: всё сразу, скачком под провалом громкости комнаты.
    /// Корзина - без гистерезиса, чтобы пресет звучал одинаково независимо от истории.
    func selectRoom(_ acoustics: RoomAcoustics) {
        isEditingRoom = false
        roomCommitTask?.cancel()
        roomCommitTask = nil
        if acoustics != room {
            room = acoustics
            replaceBackgroundSources()
            scheduleSave()
        }
        dipRoom { store in
            store.roomSmoother.jump(to: store.room)
            store.engine.setReverbCharacter(
                ReverbCharacter.nearest(to: store.room, current: nil), shelfGain: store.room.reverbHighShelfGain
            )
        }
    }

    // MARK: - Сцены

    /// Сохранить текущую расстановку комнаты. Сцена с тем же именем заменяется.
    func saveScene(named rawName: String) {
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        let scene = RoomScene.capture(name: name, room: room, channels: savedChannels)
        var next = scenes.filter { $0.name != name }
        next.append(scene)
        scenes = next.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        scheduleSave()
    }

    /// Загрузить сцену: помещение, кто в комнате и где. Источники переезжают плавно (`PositionSmoother`),
    /// ветки переключаются без щелчка (`MixerChannel.syncEngine`). Незвучащим приложениям сцена
    /// применится при их появлении.
    func loadScene(_ scene: RoomScene) {
        selectRoom(scene.room)
        let next = scene.apply(to: savedChannels)
        savedChannels = next
        for (bundleID, channel) in channels {
            if let settings = next[bundleID] { channel.applyRoom(settings) }
        }
        refreshHeadTracker()
        scheduleSave()
    }

    func deleteScene(_ scene: RoomScene) {
        scenes.removeAll { $0.name == scene.name }
        scheduleSave()
    }

    /// Индикаторы обновляются, только пока их видно: в поповере или в окне "Комната".
    func setMetering(_ active: Bool, for client: MeteringClient) {
        #if DEBUG
        // Режим снимков: уровни заданы фикстурой, таймер сбросил бы их в ноль (tap'ов нет).
        guard !isSnapshot else { return }
        #endif
        if active { meteringClients.insert(client) } else { meteringClients.remove(client) }
        let wanted = !meteringClients.isEmpty
        // Второй клиент не перезапускает уже идущий таймер.
        guard wanted != (meterTimer != nil) else { return }
        meterTimer?.invalidate()
        meterTimer = nil
        guard wanted else { return }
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
            criticalDistance: room.criticalDistance, limit: RoomGeometry.maxDistance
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
            let channel = MixerChannel(id: source.id, engine: engine, smoother: smoother, settings: savedChannels[source.id])
            channel.roomAvailable = isHeadphones
            channel.onSettingsChange = { [weak self, weak channel] in
                guard let self, let channel else { return }
                savedChannels[channel.id] = channel.settings
                scheduleSave()
            }
            channels[source.id] = channel
            if savedChannels[source.id] == nil {
                savedChannels[source.id] = channel.settings
                scheduleSave()
            }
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
                if channel.isAttached || channel.isRebinding { channel.disconnect() }
                continue
            }
            guard let outputUID else { continue }
            if wanted != channel.tappedProcesses || !channel.isAttached {
                channel.connect(processes: wanted, name: names[bundleID] ?? bundleID, outputUID: outputUID)
            }
        }
    }

    /// Aggregate привязан к конкретному выходу - при смене пересоздаём все (tap'ы остаются).
    private func outputDeviceChanged() {
        let newUID = attempt("current output", log: Self.log) { try OutputDeviceMonitor.currentOutput().uid }
        guard newUID != outputUID || rebindTask != nil else { return }
        Self.log.notice("output \(self.outputUID ?? "-", privacy: .public) -> \(newUID ?? "-", privacy: .public)")
        // Новое устройство - новый шанс для источников, которые watchdog перевёл в стерео.
        watchdogRebuilds.removeAll()
        for channel in channels.values { channel.roomFailed = false }
        // force: при переключении отслеживания головы macOS на ~40 мс уводит выход на динамики и обратно -
        // ID устройства тот же, но Bluetooth-поток перестроен, и движок надо пересобрать (лог 01.12, 18:07:18).
        rebindAll(reason: "device", forceEngine: true)
    }

    /// Устройство исчезло: его aggregate'ы мертвы, снимаем их сразу (tap'ы держат оригинал заглушённым),
    /// новые создаст `rebindAll`, когда сменится устройство по умолчанию.
    private func outputDeviceDied() {
        for channel in channels.values where channel.isAttached || channel.isRebinding {
            channel.beginRebind()
            channel.dropAggregate()
        }
        rebindAll(reason: "device died", forceEngine: true)
    }

    /// Горячая смена выхода без щелчка и без "прострела" оригинала:
    /// gain -> 0 и tap в `.muted` -> пауза на ramp -> снять старые aggregate'ы -> переключить движок ->
    /// новые aggregate'ы на те же tap'ы -> gain плавно вверх. Повторный вызов во время паузы - побеждает последний.
    private func rebindAll(reason: String, forceEngine: Bool) {
        rebindTask?.cancel()
        var count = 0
        for channel in channels.values where channel.isAttached || channel.isRebinding {
            channel.beginRebind()
            count += 1
        }
        Self.log.notice("rebind (\(reason, privacy: .public)): \(count) channels")
        rebindTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: Self.rebindFade)
            guard let self, !Task.isCancelled else { return }
            rebindTask = nil
            watchdogQuietUntil = ProcessInfo.processInfo.systemUptime + SourceWatchdog.settleTime
            let rebinding = channels.values.filter(\.isRebinding)
            // Сначала все ноды из движка: Environment переподключается на новую частоту, только когда он пуст.
            for channel in rebinding { channel.dropAggregate() }
            applyOutputDevice(force: forceEngine)
            for channel in rebinding { channel.finishRebind(outputUID: outputUID) }
            for channel in channels.values { channel.clearFailure() }
            monitor.refresh()
        }
    }

    private func startWatchdog() {
        lastWatchdogTick = ProcessInfo.processInfo.systemUptime
        let timer = Timer(timeInterval: SourceWatchdog.interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tickWatchdog() }
        }
        RunLoop.main.add(timer, forMode: .common)
        watchdogTimer = timer
    }

    /// Источник, который движок перестал опрашивать: сначала пересборка движка целиком
    /// (новый Environment), после `SourceWatchdog.maxRebuilds` неудач - источники комнаты уходят в стерео.
    private func tickWatchdog() {
        let now = ProcessInfo.processInfo.systemUptime
        let elapsed = now - lastWatchdogTick
        lastWatchdogTick = now
        // Счётчики проверяем каждый тик, чтобы база overflow была свежей и после паузы.
        let stalled = channels.values.filter { $0.checkStalled(elapsed: elapsed) }
        guard rebindTask == nil, now >= watchdogQuietUntil else { return }
        if let outputUID {
            let playing = Set(sources.map(\.id))
            for channel in channels.values where !stalled.contains(where: { $0 === channel })
                && channel.checkDeaf(elapsed: elapsed, sourcePlaying: playing.contains(channel.id)) {
                Self.log.notice("watchdog: \(channel.id, privacy: .public) tap silent while app plays, recreating tap")
                channel.recreateTap(name: names[channel.id] ?? channel.id, outputUID: outputUID)
            }
        }
        guard !stalled.isEmpty else { return }
        let stalledIDs = stalled.map(\.id).sorted().joined(separator: ", ")
        switch SourceWatchdog.recovery(previousRebuilds: watchdogRebuilds, now: now) {
        case .rebuildEngine:
            watchdogRebuilds.append(now)
            Self.log.notice("watchdog: \(stalledIDs, privacy: .public) stalled, rebuilding engine")
            rebindAll(reason: "watchdog", forceEngine: true)
        case .fallbackToMixer:
            watchdogRebuilds.removeAll()
            let room = stalled.filter(\.isRoomActive)
            Self.log.error("watchdog: \(stalledIDs, privacy: .public) still stalled after rebuilds, room -> mixer for \(room.count)")
            for channel in room { channel.roomFailed = true }
            // Если в комнате никого не было - хотя бы не долбим движок каждую секунду.
            watchdogQuietUntil = now + SourceWatchdog.recoveryWindow
        }
    }

    // MARK: - Сохранение

    private func restoreState() {
        let state = persistence.load()
        savedChannels = state.channels
        scenes = state.scenes
        selectRoom(state.room)
        sceneAnchor = state.sceneAnchor
        roomWindowOnTop = state.roomWindowOnTop
    }

    private func currentState() -> SavedState {
        var state = SavedState()
        state.channels = savedChannels
        state.room = room
        state.sceneAnchor = sceneAnchor
        state.scenes = scenes
        state.roomWindowOnTop = roomWindowOnTop
        return state
    }

    private func scheduleSave() {
        guard isRunning else { return }
        persistence.scheduleSave { [weak self] in self?.currentState() }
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
    /// "К голове" или колонки: слушатель смотрит строго вперёд. Переключение - скачок ориентации,
    /// поэтому под провалом громкости комнаты.
    private func applyHeadTracking() {
        dipRoom { store in
            let compensate = store.sceneAnchor == .screen && store.isHeadphones
            store.engine.setSystemHeadTracking(compensate && SpatialEntitlements.headPose)
            store.compensatesManually = compensate && !SpatialEntitlements.headPose
            store.engine.setListenerOrientation(
                HeadPose.listenerOrientation(store.compensatesManually ? store.headTracker.pose : .zero)
            )
        }
    }

    /// Изменение, которое движок применяет скачком (без ramp), - только когда источники комнаты молчат:
    /// gain -> 0 (ramp рендера ~12 мс) -> пауза `MixerChannel.modeSwitchMute` -> изменение -> gain обратно.
    /// Если в комнате никто не звучит, изменение применяется сразу.
    private func dipRoom(_ change: @escaping @MainActor (AppAudioStore) -> Void) {
        let audible = channels.values.filter { $0.isRoomActive && $0.isAttached }
        guard !audible.isEmpty else {
            change(self)
            return
        }
        for channel in audible { channel.beginDip() }
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: MixerChannel.modeSwitchMute)
            if let self { change(self) }
            for channel in audible { channel.endDip() }
        }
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
    private func applyOutputDevice(force: Bool = false) {
        guard let output = attempt("current output", log: Self.log, { try OutputDeviceMonitor.currentOutput() }) else {
            outputUID = nil
            return
        }
        outputUID = output.uid
        do {
            try engine.setOutputDevice(output.device, force: force)
        } catch {
            Self.log.error("output device: \(String(describing: error), privacy: .public)")
        }
    }
}

#if DEBUG
// MARK: - Режим снимков

/// Источник фикстуры: иконка - из настоящего системного приложения.
struct SnapshotSource {
    let id: String
    let name: String
    let path: String
    var volume: Float = 1
    var isMuted = false
    /// `nil` - в микшере.
    var position: RoomPosition?
    var isBackground = false
    var barrier: AcousticsModel.Barrier = .none
    var level: Float = 0
}

extension AppAudioStore {
    /// Фейковые источники для снимков окна (`SnapshotMode`): каналы без tap'ов, движок не запускается,
    /// `start()` не вызывается - ничего не перехватывается и не сохраняется в настоящий `state.json`.
    func loadSnapshotFixture(_ fixture: [SnapshotSource], headphones: Bool, headYaw: Double?) {
        isSnapshot = true
        isHeadphones = headphones
        if let headYaw { headTracker.simulateForSnapshot(yaw: headYaw) }
        for item in fixture {
            let channel = MixerChannel(id: item.id, engine: engine, smoother: smoother)
            channel.roomAvailable = headphones
            channel.volume = item.volume
            channel.isMuted = item.isMuted
            channel.position = item.position
            channel.barrier = item.barrier
            channel.prefersRoom = item.position != nil
            channel.setSnapshotLevel(item.level)
            channels[item.id] = channel
        }
        sources = fixture.map {
            AudioSource(id: $0.id, name: $0.name, bundlePath: $0.path, processObjectIDs: [], pids: [])
        }
        for item in fixture where item.isBackground {
            if let channel = channels[item.id] { setBackground(true, for: channel) }
        }
    }
}
#endif
