import CoreAudio
import Foundation
import os

/// Приватный aggregate device: основной саб-девайс = текущий выход (общий клок с движком), вход = один process tap.
/// IOProc только копирует звук tap'а в кольцо `stream`; обработка и вывод - в `SpatialEngine`.
final class TapAggregateDevice {
    private static let log = Logger(subsystem: "com.local.roommix", category: "TapAggregate")

    let stream: SourceStream
    /// Размер IO-блока aggregate'а - столько кадров писатель кладёт в кольцо за цикл.
    let writerFrames: Int
    private let device: AudioObject
    private var procID: AudioDeviceIOProcID?
    private var isDestroyed = false

    /// - Parameter readerFrames: размер блока, которым движок читает кольцо (для расчёта запаса).
    /// - Parameter bufferFrames: IO-буфер, тот же, что у выхода движка (`SpatialEngine.ioBufferFrames`).
    init(tap: ProcessTapSource, outputUID: String, gain: Float, bufferFrames: UInt32, readerFrames: Int) throws {
        let description: [String: Any] = [
            kAudioAggregateDeviceNameKey: "RoomMix Tap",
            kAudioAggregateDeviceUIDKey: LeakAudit.aggregateUIDPrefix + UUID().uuidString,
            kAudioAggregateDeviceIsPrivateKey: 1,
            kAudioAggregateDeviceIsStackedKey: 0,
            kAudioAggregateDeviceMainSubDeviceKey: outputUID,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: outputUID]],
            kAudioAggregateDeviceTapListKey: [[
                kAudioSubTapUIDKey: tap.uid,
                kAudioSubTapDriftCompensationKey: 1,
            ]],
            // kAudioAggregateDeviceTapAutoStartKey не ставим: AudioDeviceStart ждал бы первого звука на main.
        ]
        let device = try AudioHardware.createAggregateDevice(description)

        let sampleRate: Double
        let writerFrames: Int
        do {
            sampleRate = try device.nominalSampleRate()
            do {
                try device.setBufferFrameSize(preferred: bufferFrames)
            } catch {
                Self.log.error("buffer size: \(String(describing: error), privacy: .public)")
            }
            writerFrames = Int(try device.bufferFrameSize())
        } catch {
            do { try AudioHardware.destroyAggregateDevice(device) } catch let teardown {
                Self.log.error("teardown: \(String(describing: teardown), privacy: .public)")
            }
            throw error
        }

        let stream = SourceStream(sampleRate: sampleRate, gain: gain, writerFrames: writerFrames, readerFrames: readerFrames)
        self.device = device
        self.stream = stream
        self.writerFrames = writerFrames

        // Блок захватывает только тривиальную обёртку над указателями - никакого ARC на IO-потоке.
        let pointers = stream.pointers
        let ticksPerFrame = LatencyProbe.ticksPerFrame(sampleRate: sampleRate)
        do {
            let procID = try device.createIOProc { _, input, inputTime, output, _ in
                let hostTime = (inputTime.pointee.mFlags.rawValue & AudioTimeStampFlags.hostTimeValid.rawValue) != 0
                    ? inputTime.pointee.mHostTime : 0
                _ = pointers.ring.pointee.write(input, hostTime: hostTime, ticksPerFrame: ticksPerFrame)
                // Выход aggregate'а не используем: звук идёт через движок.
                AudioBufferAccess.zero(output)
            }
            self.procID = procID
            // Выход aggregate'а (основной саб-девайс) нам не нужен: без этого HAL гоняет для него
            // отдельный IO-контекст с тишиной, и он тоже ловил safety violation на Bluetooth.
            do {
                try device.disableOutputStreams(for: procID)
            } catch {
                Self.log.error("output stream usage: \(String(describing: error), privacy: .public)")
            }
            try device.start(procID)
        } catch {
            destroy()
            throw error
        }
    }

    /// Stop -> DestroyIOProcID (ждёт конца текущего цикла) -> DestroyAggregate.
    /// Идемпотентно. Tap уничтожает владелец - после этого вызова. Память кольца живёт в `stream`.
    func destroy() {
        guard !isDestroyed else { return }
        isDestroyed = true
        if let procID {
            report { try device.stop(procID) }
            report { try device.destroyIOProc(procID) }
            self.procID = nil
        }
        report { try AudioHardware.destroyAggregateDevice(device) }
    }

    private func report(_ body: () throws -> Void) {
        do { try body() } catch {
            Self.log.error("teardown: \(String(describing: error), privacy: .public)")
        }
    }

    deinit { destroy() }
}
