import AppKit
import CoreAudio
import Observation
import os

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

    @ObservationIgnored private let monitor = ProcessMonitor()
    @ObservationIgnored private let outputMonitor = OutputDeviceMonitor()
    @ObservationIgnored private let resolver = ProcessInfoResolver()
    @ObservationIgnored private var terminateObserver: (any NSObjectProtocol)?
    @ObservationIgnored private var isRunning = false
    @ObservationIgnored private var names: [String: String] = [:]
    @ObservationIgnored private var outputUID: String?
    @ObservationIgnored private var meterTimer: Timer?
    @ObservationIgnored private var lastMeterTick: TimeInterval = 0

    private static let log = Logger(subsystem: "com.local.roommix", category: "AppAudioStore")
    private static let meterInterval: TimeInterval = 1.0 / 30

    func start() {
        guard !isRunning else { return }
        isRunning = true
        outputUID = Self.readOutputUID()
        outputMonitor.onChange = { [weak self] in self?.outputDeviceChanged() }
        monitor.onChange = { [weak self] processes in self?.update(processes) }
        do {
            try outputMonitor.start()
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
        outputMonitor.stop()
        outputMonitor.onChange = nil
        for channel in channels.values { channel.disconnect() }
        if let terminateObserver { NotificationCenter.default.removeObserver(terminateObserver) }
        terminateObserver = nil
    }

    func channel(for source: AudioSource) -> MixerChannel? { channels[source.id] }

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

    private func update(_ processes: [AudioProcess]) {
        resolver.prune(keeping: Set(processes.map(\.pid)))
        let grouped = SourceGrouping.group(processes, excludingBundleID: Bundle.main.bundleIdentifier) {
            resolver.identity(for: $0)
        }

        // Каналы создаём до публикации sources, чтобы строка UI сразу нашла свой канал.
        for source in grouped where channels[source.id] == nil {
            channels[source.id] = MixerChannel(id: source.id)
        }
        if grouped != sources { sources = grouped }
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

    /// Aggregate привязан к конкретному выходу - при смене пересоздаём все.
    private func outputDeviceChanged() {
        let newUID = Self.readOutputUID()
        guard newUID != outputUID else { return }
        outputUID = newUID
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

    private func tickMeters() {
        let now = ProcessInfo.processInfo.systemUptime
        let elapsed = Float(now - lastMeterTick)
        lastMeterTick = now
        for source in sources { channels[source.id]?.tickMeter(elapsed: elapsed) }
    }

    private static func readOutputUID() -> String? {
        do {
            return try OutputDeviceMonitor.currentOutputUID()
        } catch {
            log.error("output device: \(String(describing: error), privacy: .public)")
            return nil
        }
    }
}
