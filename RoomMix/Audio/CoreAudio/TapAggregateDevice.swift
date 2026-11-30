import CoreAudio
import Foundation
import os

/// Приватный aggregate device: основной саб-девайс = текущий выход, вход = один process tap.
/// IOProc применяет сглаженный gain к звуку tap'а и пишет его в выход.
final class TapAggregateDevice {
    private static let log = Logger(subsystem: "com.local.roommix", category: "TapAggregate")

    private let device: AudioObject
    private let state: UnsafeMutablePointer<TapRenderState>
    private var procID: AudioDeviceIOProcID?
    private var isDestroyed = false

    init(tap: ProcessTapSource, outputUID: String, gain: Float) throws {
        let description: [String: Any] = [
            kAudioAggregateDeviceNameKey: "RoomMix Tap",
            kAudioAggregateDeviceUIDKey: "com.local.roommix.aggregate.\(UUID().uuidString)",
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
        do {
            sampleRate = try device.nominalSampleRate()
        } catch {
            try? AudioHardware.destroyAggregateDevice(device)
            throw error
        }

        let state = TapRenderer.makeState(gain: gain, sampleRate: sampleRate)
        self.device = device
        self.state = state

        // Блок захватывает только тривиальную обёртку над указателем - никакого ARC на IO-потоке.
        let box = TapRenderStatePointer(pointer: state)
        do {
            let procID = try device.createIOProc { _, input, _, output, _ in
                TapRenderer.render(box.pointer, input: input, output: output)
            }
            self.procID = procID
            try device.start(procID)
        } catch {
            destroy()
            throw error
        }
    }

    func setGain(_ gain: Float) {
        guard !isDestroyed else { return }
        TapRenderer.setTargetGain(gain, in: state)
    }

    func takePeak() -> Float {
        guard !isDestroyed else { return 0 }
        return TapRenderer.takePeak(from: state)
    }

    /// Stop -> DestroyIOProcID (ждёт конца текущего цикла) -> DestroyAggregate -> освободить RT-состояние.
    /// Идемпотентно. Tap уничтожает владелец - после этого вызова.
    func destroy() {
        guard !isDestroyed else { return }
        isDestroyed = true
        if let procID {
            report { try device.stop(procID) }
            report { try device.destroyIOProc(procID) }
            self.procID = nil
        }
        report { try AudioHardware.destroyAggregateDevice(device) }
        TapRenderer.destroyState(state)
    }

    private func report(_ body: () throws -> Void) {
        do { try body() } catch {
            Self.log.error("teardown: \(String(describing: error), privacy: .public)")
        }
    }

    deinit { destroy() }
}
