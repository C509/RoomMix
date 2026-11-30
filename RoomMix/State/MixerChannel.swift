import CoreAudio
import Observation
import os

/// Канал микшера одного приложения: настройки для UI + владение tap'ом и aggregate'ом.
@MainActor
@Observable
final class MixerChannel: Identifiable {
    static let maxVolume: Float = 1.5

    /// Bundle ID приложения.
    let id: String
    var volume: Float = 1 { didSet { applyGain() } }
    var isMuted = false { didSet { applyGain() } }
    /// 0...1 для индикатора.
    private(set) var level: Float = 0

    @ObservationIgnored private var tap: ProcessTapSource?
    @ObservationIgnored private var device: TapAggregateDevice?
    @ObservationIgnored private var levelDB = LevelMeter.floorDB
    /// Набор процессов, на котором последняя попытка подключения упала - не повторяем её каждую секунду.
    @ObservationIgnored private var failedProcesses: Set<AudioObjectID>?

    private static let log = Logger(subsystem: "com.local.roommix", category: "MixerChannel")

    init(id: String) { self.id = id }

    var isAttached: Bool { device != nil }
    var tappedProcesses: Set<AudioObjectID> { Set(tap?.processes ?? []) }

    private var effectiveGain: Float { isMuted ? 0 : min(Self.maxVolume, max(0, volume)) }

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
            do {
                device = try TapAggregateDevice(tap: tap, outputUID: outputUID, gain: effectiveGain)
            } catch {
                tap.destroy()
                throw error
            }
            self.tap = tap
            failedProcesses = nil
        } catch {
            failedProcesses = processes
            Self.log.error("\(self.id, privacy: .public) connect: \(String(describing: error), privacy: .public)")
        }
    }

    /// Сначала aggregate (он ссылается на tap), потом tap. После этого звук приложения снова идёт напрямую.
    func disconnect() {
        device?.destroy()
        device = nil
        tap?.destroy()
        tap = nil
        resetLevel()
    }

    /// Сбросить "запомненную неудачу" (например, после смены устройства).
    func clearFailure() { failedProcesses = nil }

    func tickMeter(elapsed: Float) {
        let peak = device?.takePeak() ?? 0
        levelDB = LevelMeter.next(previousDB: levelDB, blockPeak: peak, elapsed: elapsed)
        let normalized = LevelMeter.normalized(levelDB)
        if normalized != level { level = normalized }
    }

    private func resetLevel() {
        levelDB = LevelMeter.floorDB
        if level != 0 { level = 0 }
    }

    private func applyGain() {
        device?.setGain(effectiveGain)
    }
}
