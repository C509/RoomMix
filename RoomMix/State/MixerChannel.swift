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

    /// Bundle ID приложения.
    let id: String
    var volume: Float = 1 { didSet { applyGain() } }
    var isMuted = false { didSet { applyGain() } }
    /// 0...1 для индикатора.
    private(set) var level: Float = 0
    /// Задержка и состояние кольца для Debug-меню; `nil`, пока канал не подключён.
    private(set) var debugStats: SourceStream.Stats?

    @ObservationIgnored private let engine: SpatialEngine
    @ObservationIgnored private var tap: ProcessTapSource?
    @ObservationIgnored private var device: TapAggregateDevice?
    @ObservationIgnored private var levelDB = LevelMeter.floorDB
    /// Набор процессов, на котором последняя попытка подключения упала - не повторяем её каждую секунду.
    @ObservationIgnored private var failedProcesses: Set<AudioObjectID>?

    private static let log = Logger(subsystem: "com.local.roommix", category: "MixerChannel")

    init(id: String, engine: SpatialEngine) {
        self.id = id
        self.engine = engine
    }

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
                try engine.attach(id: id, stream: device.stream)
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

    /// Отпустить память кольца не сразу: IOProc уже уничтожен, нода отсоединена, но держим запас.
    private static func retire(_ stream: SourceStream) {
        Task { @MainActor in
            try? await Task.sleep(for: streamReleaseDelay)
            withExtendedLifetime(stream) {}
        }
    }
}
