import CoreAudio
import Foundation
import Synchronization

/// Состояние render-блока одного источника (`AVAudioSourceNode`). Заранее выделенная память, стабильный адрес.
///
/// Владение полями:
/// - `targetGainBits`, `targetFill`, `maxFill` пишет main, читает render-поток (атомики);
/// - `peakBits` пишет render-поток (атомарный max), main забирает через `exchange(0)`;
/// - `pipelineTicks`, `lastFill` пишет render-поток, читает main (только для Debug);
/// - `currentGain`, `isPrimed`, `fade` трогает только render-поток;
/// - остальное не меняется после создания.
struct SourceRenderState: ~Copyable {
    let ring: UnsafeMutablePointer<RingBuffer>
    let targetGainBits: Atomic<UInt32>
    let peakBits = Atomic<UInt32>(Float(0).bitPattern)
    /// Сколько кадров накопить перед стартом (и после недобора) - запас на джиттер двух IO-потоков.
    let targetFill: Atomic<Int>
    /// Выше этого заполнения лишнее выбрасывается - задержка не растёт после рывков.
    let maxFill: Atomic<Int>
    let pipelineTicks = Atomic<Int64>(0)
    let lastFill = Atomic<Int>(0)

    var currentGain: Float
    var isPrimed = false
    /// 0...1: короткое нарастание после разрыва (старт, недобор, пропуск).
    var fade: Float = 0
    let smoothing: Float
    let fadeStep: Float
    let ticksPerFrame: Double

    init(ring: UnsafeMutablePointer<RingBuffer>, gain: Float, sampleRate: Double, targetFill: Int, maxFill: Int) {
        self.ring = ring
        targetGainBits = Atomic(gain.bitPattern)
        self.targetFill = Atomic(targetFill)
        self.maxFill = Atomic(maxFill)
        // Стартуем сразу с целевого значения: сигнал непрерывен с момента перехвата.
        currentGain = gain
        smoothing = SourceRenderer.smoothingCoefficient(sampleRate: sampleRate)
        fadeStep = sampleRate > 0 ? Float(1 / (SourceRenderer.fadeDuration * sampleRate)) : 1
        ticksPerFrame = LatencyProbe.ticksPerFrame(sampleRate: sampleRate)
    }
}

/// Тривиальная обёртка, чтобы блоки захватывали только сырые указатели (без ARC).
struct SourceRenderPointers: @unchecked Sendable {
    let state: UnsafeMutablePointer<SourceRenderState>
    let ring: UnsafeMutablePointer<RingBuffer>
}

enum SourceRenderer {
    /// Постоянная времени сглаживания gain: 95 % цели за 3τ = 12 мс, 99 % за ~18 мс.
    static let smoothingTimeConstant: Double = 0.004
    /// Нарастание после разрыва потока.
    static let fadeDuration: Double = 0.002

    /// Коэффициент one-pole фильтра `g += a·(target − g)` для заданной частоты.
    static func smoothingCoefficient(sampleRate: Double, timeConstant: Double = smoothingTimeConstant) -> Float {
        guard sampleRate > 0, timeConstant > 0 else { return 1 }
        return Float(1 - exp(-1 / (timeConstant * sampleRate)))
    }

    /// Запас кольца: блок писателя + блок читателя + 1 мс на джиттер; предел - ещё +5 мс.
    static func fillLimits(writerFrames: Int, readerFrames: Int, sampleRate: Double) -> (target: Int, max: Int) {
        let target = writerFrames + readerFrames + Int(sampleRate * 0.001)
        return (target, target + Int(sampleRate * 0.005))
    }

    // MARK: - Не realtime

    static func makeState(
        ring: UnsafeMutablePointer<RingBuffer>, gain: Float, sampleRate: Double, targetFill: Int, maxFill: Int
    ) -> UnsafeMutablePointer<SourceRenderState> {
        let pointer = UnsafeMutablePointer<SourceRenderState>.allocate(capacity: 1)
        pointer.initialize(to: SourceRenderState(
            ring: ring, gain: gain, sampleRate: sampleRate, targetFill: targetFill, maxFill: maxFill
        ))
        return pointer
    }

    static func destroyState(_ pointer: UnsafeMutablePointer<SourceRenderState>) {
        pointer.deinitialize(count: 1)
        pointer.deallocate()
    }

    static func setTargetGain(_ gain: Float, in state: UnsafeMutablePointer<SourceRenderState>) {
        state.pointee.targetGainBits.store(max(0, gain).bitPattern, ordering: .relaxed)
    }

    static func setFillLimits(target: Int, max: Int, in state: UnsafeMutablePointer<SourceRenderState>) {
        state.pointee.targetFill.store(target, ordering: .relaxed)
        state.pointee.maxFill.store(Swift.max(target, max), ordering: .relaxed)
    }

    /// Пик с момента прошлого вызова (линейная амплитуда, после gain). Сбрасывает накопленное.
    static func takePeak(from state: UnsafeMutablePointer<SourceRenderState>) -> Float {
        Float(bitPattern: state.pointee.peakBits.exchange(Float(0).bitPattern, ordering: .relaxed))
    }

    // MARK: - REALTIME

    /// Render-блок `AVAudioSourceNode`: кольцо -> gain-ramp -> выход (два моно-буфера или interleaved).
    /// Без аллокаций, локов, логов, ARC: только арифметика по готовым указателям и атомики.
    /// Возвращает `true`, если выход - тишина целиком.
    @_noLocks
    static func render(
        _ state: UnsafeMutablePointer<SourceRenderState>,
        frames requested: Int,
        hostTime: UInt64,
        output: UnsafeMutablePointer<AudioBufferList>
    ) -> Bool {
        AudioBufferAccess.zero(output)
        guard let dst = AudioBufferAccess.stereo(output), !dst.isMono, dst.stride == 1 else { return true }
        let frames = min(requested, dst.frames)
        guard frames > 0 else { return true }
        let ring = state.pointee.ring

        let target = state.pointee.targetFill.load(ordering: .relaxed)
        let available = ring.pointee.availableFrames()
        state.pointee.lastFill.store(available, ordering: .relaxed)

        if !state.pointee.isPrimed {
            // Копим запас, иначе следующий же блок упрётся в недобор.
            if available < target { return true }
            state.pointee.isPrimed = true
            state.pointee.fade = 0
        }
        if available > state.pointee.maxFill.load(ordering: .relaxed) {
            if ring.pointee.skip(toFill: target) > 0 { state.pointee.fade = 0 }
        }

        // Задержка - для первого кадра блока, до чтения.
        let origin = ring.pointee.originHostTime.load(ordering: .relaxed)
        if origin != 0, hostTime != 0 {
            let ticks = LatencyProbe.pipelineTicks(
                origin: origin, readIndex: ring.pointee.readPosition(),
                ticksPerFrame: state.pointee.ticksPerFrame, outputHostTime: hostTime
            )
            state.pointee.pipelineTicks.store(ticks, ordering: .relaxed)
        }

        let read = ring.pointee.read(left: dst.left, right: dst.right, frames: frames)
        if read < frames { state.pointee.isPrimed = false }

        let gainTarget = Float(bitPattern: state.pointee.targetGainBits.load(ordering: .relaxed))
        let a = state.pointee.smoothing
        let step = state.pointee.fadeStep
        var gain = state.pointee.currentGain
        var fade = state.pointee.fade
        var peak: Float = 0
        var frame = 0
        while frame < read {
            gain += a * (gainTarget - gain)
            fade = min(1, fade + step)
            let g = gain * fade
            let left = dst.left[frame] * g
            let right = dst.right[frame] * g
            dst.left[frame] = left
            dst.right[frame] = right
            // Только бинарный max: вариадический max(a, b, c) создаёт массив.
            peak = max(peak, max(abs(left), abs(right)))
            frame += 1
        }

        // Не даём экспоненте бесконечно ползти к цели (денормалы).
        if abs(gainTarget - gain) < 1e-5 { gain = gainTarget }
        state.pointee.currentGain = gain
        state.pointee.fade = fade

        // Атомарный max: UI может не успеть забрать пик между циклами.
        var current = state.pointee.peakBits.load(ordering: .relaxed)
        while Float(bitPattern: current) < peak {
            let (exchanged, original) = state.pointee.peakBits.compareExchange(
                expected: current, desired: peak.bitPattern, ordering: .relaxed
            )
            if exchanged { break }
            current = original
        }
        return read == 0
    }
}
