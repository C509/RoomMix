import Foundation

/// Владелец RT-памяти одного источника: кольцо + состояние render-блока.
///
/// Писатель (IOProc aggregate'а) и читатель (`AVAudioSourceNode`) получают только сырые указатели,
/// поэтому объект должен пережить обоих: память освобождается в `deinit`, а владелец
/// отпускает его не раньше, чем IOProc уничтожен и нода отсоединена от движка (+ запас, см. `MixerChannel`).
///
/// `@unchecked Sendable`: после `init` поля не меняются, все общие данные в указателях - атомики.
final class SourceStream: @unchecked Sendable {
    /// ~170 мс @48 кГц: с большим запасом против рывков, задержку ограничивает `maxFill`, а не ёмкость.
    static let capacityFrames = 8192

    let sampleRate: Double
    let pointers: SourceRenderPointers

    init(sampleRate: Double, gain: Float, writerFrames: Int, readerFrames: Int) {
        self.sampleRate = sampleRate
        let ring = RingBuffer.make(capacityFrames: Self.capacityFrames)
        let limits = SourceRenderer.fillLimits(writerFrames: writerFrames, readerFrames: readerFrames, sampleRate: sampleRate)
        let state = SourceRenderer.makeState(
            ring: ring, gain: gain, sampleRate: sampleRate, targetFill: limits.target, maxFill: limits.max
        )
        pointers = SourceRenderPointers(state: state, ring: ring)
    }

    func setGain(_ gain: Float) { SourceRenderer.setTargetGain(gain, in: pointers.state) }

    func setBlockSizes(writerFrames: Int, readerFrames: Int) {
        let limits = SourceRenderer.fillLimits(writerFrames: writerFrames, readerFrames: readerFrames, sampleRate: sampleRate)
        SourceRenderer.setFillLimits(target: limits.target, max: limits.max, in: pointers.state)
    }

    func takePeak() -> Float { SourceRenderer.takePeak(from: pointers.state) }

    /// Снимок для Debug-меню.
    func stats() -> Stats {
        let state = pointers.state
        let ring = pointers.ring
        let ticks = state.pointee.pipelineTicks.load(ordering: .relaxed)
        return Stats(
            pipeline: ticks > 0 ? LatencyProbe.seconds(ticks: ticks) : nil,
            fill: Double(state.pointee.lastFill.load(ordering: .relaxed)) / sampleRate,
            underrunFrames: ring.pointee.underrunFrames.load(ordering: .relaxed),
            overflowFrames: ring.pointee.overflowFrames.load(ordering: .relaxed),
            inputFrames: ring.pointee.inputFrames.load(ordering: .relaxed),
            audibleFrames: ring.pointee.audibleFrames.load(ordering: .relaxed)
        )
    }

    struct Stats: Equatable, Sendable {
        /// Захват tap'ом -> отдача кадра устройству, секунды. `nil` - ещё нет таймстемпов.
        var pipeline: Double?
        /// Заполнение кольца в последнем цикле, секунды.
        var fill: Double
        var underrunFrames: UInt64
        var overflowFrames: UInt64
        /// Кадры, пришедшие от tap'а, и из них - в блоках с ненулевым звуком (см. `RingBuffer`).
        var inputFrames: UInt64 = 0
        var audibleFrames: UInt64 = 0
    }

    deinit {
        SourceRenderer.destroyState(pointers.state)
        RingBuffer.destroy(pointers.ring)
    }
}
