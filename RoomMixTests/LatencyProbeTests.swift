import Foundation
import Testing
@testable import RoomMix

struct LatencyProbeTests {
    @Test func pipelineTicksForLaterFrame() {
        let tpf = 500.0
        // Кадр 960 захвачен в origin + 960·500; звучит на 2 мс (48 000 тиков @24 МГц) позже.
        let origin: UInt64 = 10_000_000
        let output = origin + 960 * 500 + 48_000
        #expect(LatencyProbe.pipelineTicks(origin: origin, readIndex: 960, ticksPerFrame: tpf, outputHostTime: output) == 48_000)
    }

    @Test func brokenTimestampsGiveNegativeTicks() {
        #expect(LatencyProbe.pipelineTicks(origin: 1_000, readIndex: 0, ticksPerFrame: 1, outputHostTime: 500) == -500)
    }

    @Test func ticksPerFrameMatchesClock() {
        #expect(abs(LatencyProbe.ticksPerFrame(sampleRate: 48_000) * 48_000 - LatencyProbe.hostTicksPerSecond) < 1e-3)
        #expect(LatencyProbe.ticksPerFrame(sampleRate: 0) == 0)
    }

    @Test func smoothingMovesTowardNewValue() {
        #expect(LatencyProbe.smoothed(previous: nil, next: 0.02) == 0.02)
        #expect(abs(LatencyProbe.smoothed(previous: 0.01, next: 0.02) - 0.012) < 1e-12)
    }
}
