import CoreAudio
import Foundation
import Testing
@testable import RoomMix

/// Кольцо + состояние render-блока для одного теста.
private final class RenderFixture {
    let ring: UnsafeMutablePointer<RingBuffer>
    let state: UnsafeMutablePointer<SourceRenderState>

    init(gain: Float = 1, sampleRate: Double = 48_000, targetFill: Int = 0, maxFill: Int = 1 << 20) {
        ring = RingBuffer.make(capacityFrames: 1 << 16)
        state = SourceRenderer.makeState(
            ring: ring, gain: gain, sampleRate: sampleRate, targetFill: targetFill, maxFill: maxFill
        )
    }

    func push(frames: Int, _ value: (Int) -> (Float, Float)) {
        let input = TestBufferList(buffers: 1, channels: 2, frames: frames) { _, f, c in
            c == 0 ? value(f).0 : value(f).1
        }
        _ = ring.pointee.write(input.raw, hostTime: 0, ticksPerFrame: 0)
    }

    func push(frames: Int, left: Float = 0.5, right: Float = -0.5) {
        push(frames: frames) { _ in (left, right) }
    }

    @discardableResult
    func render(frames: Int, hostTime: UInt64 = 0) -> (output: TestBufferList, silent: Bool) {
        let output = TestBufferList(buffers: 2, channels: 1, frames: frames) { _, _, _ in 9 }
        let silent = SourceRenderer.render(state, frames: frames, hostTime: hostTime, output: output.raw)
        return (output, silent)
    }

    /// Первый блок после старта проходит через 2-мс нарастание - "прогреваем".
    func warmUp() {
        push(frames: 256)
        render(frames: 256)
    }

    deinit {
        SourceRenderer.destroyState(state)
        RingBuffer.destroy(ring)
    }
}

struct SourceRendererTests {
    @Test func unityGainPassesThroughAfterFadeIn() {
        let fixture = RenderFixture()
        fixture.warmUp()
        fixture.push(frames: 256)
        let (output, silent) = fixture.render(frames: 256)
        #expect(!silent)
        #expect(output.sample(buffer: 0, frame: 0, channel: 0) == 0.5)
        #expect(output.sample(buffer: 1, frame: 255, channel: 0) == -0.5)
        #expect(output.guardsIntact)
    }

    @Test func startFadesInWithoutStep() {
        let fixture = RenderFixture()
        fixture.push(frames: 256, left: 1, right: 1)
        let (output, _) = fixture.render(frames: 256)
        // Первый сэмпл близок к нулю, к 2 мс (96 кадров) - полный уровень.
        #expect(output.sample(buffer: 0, frame: 0, channel: 0) < 0.02)
        #expect(output.sample(buffer: 0, frame: 100, channel: 0) == 1)
    }

    @Test func gainRampHasNoJumpAndSettlesWithin20ms() {
        let fixture = RenderFixture()
        fixture.warmUp()
        let frames = 960 // 20 мс @48 кГц
        fixture.push(frames: frames, left: 1, right: 1)
        SourceRenderer.setTargetGain(0, in: fixture.state)
        let (output, _) = fixture.render(frames: frames)
        // Первый сэмпл почти не изменился - щелчка нет.
        #expect(output.sample(buffer: 0, frame: 0, channel: 0) > 0.99)
        for f in 1..<frames {
            #expect(output.sample(buffer: 0, frame: f, channel: 0) <= output.sample(buffer: 0, frame: f - 1, channel: 0))
        }
        // За 20 мс ушли ниже -40 дБ (1 %).
        #expect(output.sample(buffer: 0, frame: frames - 1, channel: 0) < 0.01)
    }

    @Test func muteGivesSilenceAfterRamp() {
        let fixture = RenderFixture()
        fixture.warmUp()
        SourceRenderer.setTargetGain(0, in: fixture.state)
        for _ in 0..<10 {
            fixture.push(frames: 512, left: 0.8, right: 0.8)
            fixture.render(frames: 512)
        }
        fixture.push(frames: 512, left: 0.8, right: 0.8)
        let (output, _) = fixture.render(frames: 512)
        #expect((0..<512).allSatisfy { output.sample(buffer: 0, frame: $0, channel: 0) == 0 })
    }

    @Test func gainAbove100PercentAmplifies() {
        let fixture = RenderFixture(gain: 1.5)
        fixture.warmUp()
        fixture.push(frames: 64, left: 0.4, right: 0.4)
        let (output, _) = fixture.render(frames: 64)
        #expect(abs(output.sample(buffer: 0, frame: 10, channel: 0) - 0.6) < 1e-6)
    }

    @Test func peakIsAccumulatedAndReset() {
        let fixture = RenderFixture()
        fixture.warmUp()
        _ = SourceRenderer.takePeak(from: fixture.state)
        fixture.push(frames: 64) { f in (0.1, f == 7 ? -0.9 : 0.1) }
        fixture.render(frames: 64)
        fixture.push(frames: 64, left: 0.2, right: 0.2)
        fixture.render(frames: 64)
        #expect(abs(SourceRenderer.takePeak(from: fixture.state) - 0.9) < 1e-6)
        #expect(SourceRenderer.takePeak(from: fixture.state) == 0)
    }

    @Test func waitsForTargetFillBeforeStarting() {
        let fixture = RenderFixture(targetFill: 300)
        fixture.push(frames: 200)
        let first = fixture.render(frames: 128)
        #expect(first.silent)
        #expect(first.output.sample(buffer: 0, frame: 0, channel: 0) == 0)
        #expect(fixture.ring.pointee.availableFrames() == 200)
        fixture.push(frames: 200)
        let second = fixture.render(frames: 128)
        #expect(!second.silent)
        #expect(fixture.ring.pointee.availableFrames() == 400 - 128)
    }

    @Test func underrunGivesSilentTailAndReprimes() {
        let fixture = RenderFixture(targetFill: 100)
        fixture.push(frames: 150)
        fixture.render(frames: 128)
        let (output, _) = fixture.render(frames: 128) // доступно 22
        #expect(output.sample(buffer: 0, frame: 21, channel: 0) != 0)
        #expect(output.sample(buffer: 0, frame: 22, channel: 0) == 0)
        #expect(output.guardsIntact)
        // После недобора снова копим запас.
        fixture.push(frames: 50)
        #expect(fixture.render(frames: 32).silent)
    }

    @Test func excessFillIsSkippedToTarget() {
        let fixture = RenderFixture(targetFill: 256, maxFill: 512)
        fixture.push(frames: 2_000)
        fixture.render(frames: 128)
        #expect(fixture.ring.pointee.availableFrames() == 256 - 128)
    }

    @Test func interleavedOutputIsRejectedAsSilence() {
        let fixture = RenderFixture()
        fixture.push(frames: 64)
        let output = TestBufferList(buffers: 1, channels: 2, frames: 64) { _, _, _ in 3 }
        let silent = SourceRenderer.render(fixture.state, frames: 64, hostTime: 0, output: output.raw)
        #expect(silent)
        #expect(output.sample(frame: 5, channel: 0) == 0)
        #expect(fixture.ring.pointee.availableFrames() == 64)
    }

    @Test func latencyIsMeasuredFromTimestamps() {
        let fixture = RenderFixture()
        let tpf = LatencyProbe.ticksPerFrame(sampleRate: 48_000)
        let capture: UInt64 = 1_000_000_000
        let input = TestBufferList(buffers: 1, channels: 2, frames: 480)
        _ = fixture.ring.pointee.write(input.raw, hostTime: capture, ticksPerFrame: tpf)
        // Выход через 10 мс после захвата первого кадра.
        let output = capture + UInt64(0.010 * LatencyProbe.hostTicksPerSecond)
        fixture.render(frames: 128, hostTime: output)
        let ticks = fixture.state.pointee.pipelineTicks.load(ordering: .relaxed)
        #expect(abs(LatencyProbe.seconds(ticks: ticks) - 0.010) < 1e-6)
    }

    @Test func smoothingCoefficientMatchesTimeConstant() {
        let a = Double(SourceRenderer.smoothingCoefficient(sampleRate: 48_000))
        // После 3τ (12 мс) остаток (1-a)^n ≈ e^-3.
        let residual = pow(1 - a, 48_000 * 0.012)
        #expect(abs(residual - exp(-3)) < 1e-3)
        #expect(SourceRenderer.smoothingCoefficient(sampleRate: 0) == 1)
    }

    @Test func fillLimitsCoverBothBlocks() {
        let limits = SourceRenderer.fillLimits(writerFrames: 256, readerFrames: 256, sampleRate: 48_000)
        #expect(limits.target == 256 + 256 + 48)
        #expect(limits.max == limits.target + 240)
    }
}
