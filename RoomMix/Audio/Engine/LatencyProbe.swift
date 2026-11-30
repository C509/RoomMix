import CoreAudio
import Foundation

/// Замер задержки по таймстемпам HAL (чистые функции).
///
/// Конвейер = момент, когда кадр уходит из движка на устройство (`mHostTime` render-блока),
/// минус момент, когда HAL отдал этот кадр tap'у (`inInputTime` IOProc aggregate'а).
/// Полная задержка = конвейер + `presentationLatency` выхода (аппаратная/Bluetooth-часть).
enum LatencyProbe {
    /// Тиков host time в секунду (24 МГц на Apple Silicon).
    static let hostTicksPerSecond: Double = AudioGetHostClockFrequency()

    static func ticksPerFrame(sampleRate: Double) -> Double {
        sampleRate > 0 ? hostTicksPerSecond / sampleRate : 0
    }

    /// Тики конвейера для кадра `readIndex`, который начинает звучать в `outputHostTime`.
    /// `origin` - host time кадра 0 (см. `RingBuffer.originHostTime`). Отрицательное значение возможно
    /// только при битых таймстемпах - вызывающий его отбрасывает.
    @inline(__always) @_noLocks
    static func pipelineTicks(origin: UInt64, readIndex: UInt64, ticksPerFrame: Double, outputHostTime: UInt64) -> Int64 {
        let capture = origin &+ UInt64(Double(readIndex) * ticksPerFrame)
        return Int64(bitPattern: outputHostTime &- capture)
    }

    static func seconds(ticks: Int64) -> Double { Double(ticks) / hostTicksPerSecond }

    /// Экспоненциальное сглаживание для показа: новое значение весит `weight`.
    static func smoothed(previous: Double?, next: Double, weight: Double = 0.2) -> Double {
        guard let previous else { return next }
        return previous + weight * (next - previous)
    }
}
