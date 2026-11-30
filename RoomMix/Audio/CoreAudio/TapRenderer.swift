import CoreAudio
import Foundation
import Synchronization

/// Состояние одного IO-блока. Живёт в заранее выделенной памяти (`TapRenderer.makeState`),
/// адрес стабилен всё время работы IOProc.
///
/// Владение полями:
/// - `targetGainBits` пишет main, читает IO-поток (атомик, `Float.bitPattern`);
/// - `peakBits` пишет IO-поток (атомарный max), main забирает через `exchange(0)`;
/// - `currentGain` трогает только IO-поток;
/// - `smoothing` не меняется после создания.
struct TapRenderState: ~Copyable {
    let targetGainBits: Atomic<UInt32>
    let peakBits: Atomic<UInt32>
    var currentGain: Float
    let smoothing: Float

    init(gain: Float, smoothing: Float) {
        targetGainBits = Atomic(gain.bitPattern)
        peakBits = Atomic(Float(0).bitPattern)
        // Стартуем сразу с целевого значения: сигнал непрерывен с момента перехвата.
        currentGain = gain
        self.smoothing = smoothing
    }
}

/// Тривиальная обёртка, чтобы IO-блок захватывал только сырой указатель (без ARC).
struct TapRenderStatePointer: @unchecked Sendable {
    let pointer: UnsafeMutablePointer<TapRenderState>
}

enum TapRenderer {
    /// Постоянная времени сглаживания gain: 95 % цели за 3τ = 12 мс, 99 % за ~18 мс.
    static let smoothingTimeConstant: Double = 0.004

    /// Коэффициент one-pole фильтра `g += a·(target − g)` для заданной частоты.
    static func smoothingCoefficient(sampleRate: Double, timeConstant: Double = smoothingTimeConstant) -> Float {
        guard sampleRate > 0, timeConstant > 0 else { return 1 }
        return Float(1 - exp(-1 / (timeConstant * sampleRate)))
    }

    // MARK: - Не realtime: создание, управление, чтение

    static func makeState(gain: Float, sampleRate: Double) -> UnsafeMutablePointer<TapRenderState> {
        let pointer = UnsafeMutablePointer<TapRenderState>.allocate(capacity: 1)
        pointer.initialize(to: TapRenderState(gain: gain, smoothing: smoothingCoefficient(sampleRate: sampleRate)))
        return pointer
    }

    /// Вызывать только после `AudioDeviceDestroyIOProcID`.
    static func destroyState(_ pointer: UnsafeMutablePointer<TapRenderState>) {
        pointer.deinitialize(count: 1)
        pointer.deallocate()
    }

    static func setTargetGain(_ gain: Float, in state: UnsafeMutablePointer<TapRenderState>) {
        state.pointee.targetGainBits.store(max(0, gain).bitPattern, ordering: .relaxed)
    }

    /// Пик с момента прошлого вызова (линейная амплитуда, после gain). Сбрасывает накопленное.
    static func takePeak(from state: UnsafeMutablePointer<TapRenderState>) -> Float {
        Float(bitPattern: state.pointee.peakBits.exchange(Float(0).bitPattern, ordering: .relaxed))
    }

    // MARK: - REALTIME

    /// Указатели на левый/правый канал внутри `AudioBufferList` + шаг между кадрами.
    private struct Channels {
        var left: UnsafeMutablePointer<Float>
        var right: UnsafeMutablePointer<Float>
        var stride: Int
        var frames: Int
        var isMono: Bool
    }

    /// Буферы `AudioBufferList` без обёртки оверлея (`UnsafeMutableAudioBufferListPointer` не @inlinable,
    /// и `@_noLocks` не может доказать его безопасность). `mBuffers` - хвостовой массив после `mNumberBuffers`.
    @inline(__always)
    private static func buffers(_ list: UnsafeMutablePointer<AudioBufferList>) -> UnsafeMutablePointer<AudioBuffer> {
        let offset = MemoryLayout<AudioBufferList>.size - MemoryLayout<AudioBuffer>.size
        return (UnsafeMutableRawPointer(list) + offset).assumingMemoryBound(to: AudioBuffer.self)
    }

    /// Стерео из первого буфера (interleaved) или из двух первых (non-interleaved). Float32.
    @inline(__always)
    private static func channels(_ list: UnsafeMutablePointer<AudioBufferList>) -> Channels? {
        let count = Int(list.pointee.mNumberBuffers)
        let buffer = buffers(list)
        guard count > 0, let first = buffer[0].mData?.assumingMemoryBound(to: Float.self) else { return nil }
        let channelCount = Int(buffer[0].mNumberChannels)
        guard channelCount > 0 else { return nil }
        let frames = Int(buffer[0].mDataByteSize) / (MemoryLayout<Float>.size * channelCount)
        if channelCount >= 2 {
            return Channels(left: first, right: first + 1, stride: channelCount, frames: frames, isMono: false)
        }
        if count >= 2, buffer[1].mNumberChannels == 1,
           let second = buffer[1].mData?.assumingMemoryBound(to: Float.self) {
            let secondFrames = Int(buffer[1].mDataByteSize) / MemoryLayout<Float>.size
            return Channels(left: first, right: second, stride: 1, frames: min(frames, secondFrames), isMono: false)
        }
        return Channels(left: first, right: first, stride: 1, frames: frames, isMono: true)
    }

    /// Вызывается на IO-потоке HAL для каждого цикла.
    /// Без аллокаций, локов, логов, ARC: только арифметика по готовым указателям и relaxed-атомики.
    /// `@_noLocks` - проверка компилятором: в теле (и во всём, что инлайнится) нет локов,
    /// аллокаций, retain/release, рантайм-метаданных и вызовов непрозрачных Swift-функций.
    @_noLocks
    static func render(
        _ state: UnsafeMutablePointer<TapRenderState>,
        input: UnsafePointer<AudioBufferList>,
        output: UnsafeMutablePointer<AudioBufferList>
    ) {
        // Чистим весь выход: каналы сверх стерео и хвост при нехватке входа - тишина.
        let outCount = Int(output.pointee.mNumberBuffers)
        let outBuffers = buffers(output)
        var index = 0
        while index < outCount {
            if let data = outBuffers[index].mData?.assumingMemoryBound(to: Float.self) {
                let samples = Int(outBuffers[index].mDataByteSize) / MemoryLayout<Float>.size
                var sample = 0
                while sample < samples {
                    data[sample] = 0
                    sample += 1
                }
            }
            index += 1
        }

        let inList = UnsafeMutablePointer(mutating: input)
        guard let src = channels(inList), let dst = channels(output) else { return }

        let target = Float(bitPattern: state.pointee.targetGainBits.load(ordering: .relaxed))
        let a = state.pointee.smoothing
        var gain = state.pointee.currentGain
        var peak: Float = 0
        let frames = min(src.frames, dst.frames)

        var frame = 0
        while frame < frames {
            gain += a * (target - gain)
            let left = src.left[frame * src.stride] * gain
            let right = src.right[frame * src.stride] * gain
            if dst.isMono {
                dst.left[frame * dst.stride] = 0.5 * (left + right)
            } else {
                dst.left[frame * dst.stride] = left
                dst.right[frame * dst.stride] = right
            }
            // Только бинарный max: вариадический max(a, b, c) создаёт массив.
            peak = max(peak, max(abs(left), abs(right)))
            frame += 1
        }

        // Не даём экспоненте бесконечно ползти к цели (денормалы).
        if abs(target - gain) < 1e-5 { gain = target }
        state.pointee.currentGain = gain

        // Атомарный max: UI может не успеть забрать пик между циклами.
        var current = state.pointee.peakBits.load(ordering: .relaxed)
        while Float(bitPattern: current) < peak {
            let (exchanged, original) = state.pointee.peakBits.compareExchange(
                expected: current, desired: peak.bitPattern, ordering: .relaxed
            )
            if exchanged { break }
            current = original
        }
    }
}
