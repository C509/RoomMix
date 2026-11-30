import CoreAudio
import Foundation
import Testing
@testable import RoomMix

/// Синтетический AudioBufferList: `buffers` буферов по `channels` interleaved-каналов, Float32.
private final class TestBufferList {
    let list: UnsafeMutableAudioBufferListPointer
    private let storage: [UnsafeMutablePointer<Float>]
    let frames: Int
    let channels: Int
    /// Сторожевые сэмплы за концом каждого буфера - проверяем, что за границу не пишут.
    static let guardCount = 8
    static let guardValue: Float = 12345

    init(buffers: Int, channels: Int, frames: Int, fill: (Int, Int, Int) -> Float = { _, _, _ in 0 }) {
        self.frames = frames
        self.channels = channels
        // allocate требует >= 1 буфера; пустой список - mNumberBuffers = 0.
        list = AudioBufferList.allocate(maximumBuffers: max(1, buffers))
        list.count = buffers
        var storage: [UnsafeMutablePointer<Float>] = []
        for b in 0..<buffers {
            let count = frames * channels
            let data = UnsafeMutablePointer<Float>.allocate(capacity: count + Self.guardCount)
            for f in 0..<frames { for c in 0..<channels { data[f * channels + c] = fill(b, f, c) } }
            for g in 0..<Self.guardCount { data[count + g] = Self.guardValue }
            list[b] = AudioBuffer(mNumberChannels: UInt32(channels),
                                  mDataByteSize: UInt32(count * MemoryLayout<Float>.size),
                                  mData: UnsafeMutableRawPointer(data))
            storage.append(data)
        }
        self.storage = storage
    }

    func sample(buffer: Int = 0, frame: Int, channel: Int) -> Float { storage[buffer][frame * channels + channel] }

    var guardsIntact: Bool {
        storage.allSatisfy { data in
            (0..<Self.guardCount).allSatisfy { data[frames * channels + $0] == Self.guardValue }
        }
    }

    var raw: UnsafeMutablePointer<AudioBufferList> { list.unsafeMutablePointer }

    deinit {
        storage.forEach { $0.deallocate() }
        free(list.unsafeMutablePointer)
    }
}

struct TapRendererTests {
    private let sampleRate = 48_000.0

    private func withState<T>(gain: Float, _ body: (UnsafeMutablePointer<TapRenderState>) throws -> T) rethrows -> T {
        let state = TapRenderer.makeState(gain: gain, sampleRate: sampleRate)
        defer { TapRenderer.destroyState(state) }
        return try body(state)
    }

    private func stereoInput(frames: Int, value: Float = 0.5) -> TestBufferList {
        TestBufferList(buffers: 1, channels: 2, frames: frames) { _, _, c in c == 0 ? value : -value }
    }

    @Test func unityGainPassesThrough() {
        let input = stereoInput(frames: 256)
        let output = TestBufferList(buffers: 1, channels: 2, frames: 256)
        withState(gain: 1) { TapRenderer.render($0, input: input.raw, output: output.raw) }
        #expect(output.sample(frame: 0, channel: 0) == 0.5)
        #expect(output.sample(frame: 255, channel: 1) == -0.5)
        #expect(output.guardsIntact)
    }

    @Test func gainRampHasNoJumpAndSettlesWithin20ms() {
        let frames = Int(sampleRate * 0.020)
        let input = TestBufferList(buffers: 1, channels: 2, frames: frames) { _, _, _ in 1 }
        let output = TestBufferList(buffers: 1, channels: 2, frames: frames)
        withState(gain: 1) { state in
            TapRenderer.setTargetGain(0, in: state)
            TapRenderer.render(state, input: input.raw, output: output.raw)
        }
        // Первый сэмпл почти не изменился - щелчка нет.
        #expect(output.sample(frame: 0, channel: 0) > 0.99)
        // Монотонное убывание.
        for f in 1..<frames { #expect(output.sample(frame: f, channel: 0) <= output.sample(frame: f - 1, channel: 0)) }
        // За 20 мс ушли ниже -40 дБ (1 %).
        #expect(output.sample(frame: frames - 1, channel: 0) < 0.01)
    }

    @Test func muteGivesSilenceAfterRamp() {
        withState(gain: 1) { state in
            TapRenderer.setTargetGain(0, in: state)
            let input = stereoInput(frames: 512, value: 0.8)
            for _ in 0..<10 {
                let output = TestBufferList(buffers: 1, channels: 2, frames: 512)
                TapRenderer.render(state, input: input.raw, output: output.raw)
            }
            let output = TestBufferList(buffers: 1, channels: 2, frames: 512)
            TapRenderer.render(state, input: input.raw, output: output.raw)
            #expect((0..<512).allSatisfy { output.sample(frame: $0, channel: 0) == 0 })
        }
    }

    @Test func gainAbove100PercentAmplifies() {
        withState(gain: 1.5) { state in
            let input = stereoInput(frames: 64, value: 0.4)
            let output = TestBufferList(buffers: 1, channels: 2, frames: 64)
            TapRenderer.render(state, input: input.raw, output: output.raw)
            #expect(abs(output.sample(frame: 10, channel: 0) - 0.6) < 1e-6)
        }
    }

    @Test func peakIsAccumulatedAndReset() {
        withState(gain: 1) { state in
            let input = TestBufferList(buffers: 1, channels: 2, frames: 64) { _, f, c in f == 7 && c == 1 ? -0.9 : 0.1 }
            let output = TestBufferList(buffers: 1, channels: 2, frames: 64)
            TapRenderer.render(state, input: input.raw, output: output.raw)
            let quiet = stereoInput(frames: 64, value: 0.2)
            TapRenderer.render(state, input: quiet.raw, output: output.raw)
            #expect(abs(TapRenderer.takePeak(from: state) - 0.9) < 1e-6)
            #expect(TapRenderer.takePeak(from: state) == 0)
        }
    }

    @Test func multichannelOutputUsesFirstTwoAndZeroesRest() {
        let input = stereoInput(frames: 32)
        let output = TestBufferList(buffers: 1, channels: 4, frames: 32) { _, _, _ in 7 }
        withState(gain: 1) { TapRenderer.render($0, input: input.raw, output: output.raw) }
        #expect(output.sample(frame: 3, channel: 0) == 0.5)
        #expect(output.sample(frame: 3, channel: 1) == -0.5)
        #expect(output.sample(frame: 3, channel: 2) == 0)
        #expect(output.sample(frame: 3, channel: 3) == 0)
        #expect(output.guardsIntact)
    }

    @Test func monoOutputGetsDownmix() {
        let input = TestBufferList(buffers: 1, channels: 2, frames: 16) { _, _, c in c == 0 ? 0.6 : 0.2 }
        let output = TestBufferList(buffers: 1, channels: 1, frames: 16)
        withState(gain: 1) { TapRenderer.render($0, input: input.raw, output: output.raw) }
        #expect(abs(output.sample(frame: 5, channel: 0) - 0.4) < 1e-6)
    }

    @Test func nonInterleavedBuffersAreSupported() {
        let input = TestBufferList(buffers: 2, channels: 1, frames: 16) { b, _, _ in b == 0 ? 0.3 : -0.3 }
        let output = TestBufferList(buffers: 2, channels: 1, frames: 16)
        withState(gain: 1) { TapRenderer.render($0, input: input.raw, output: output.raw) }
        #expect(output.sample(buffer: 0, frame: 4, channel: 0) == 0.3)
        #expect(output.sample(buffer: 1, frame: 4, channel: 0) == -0.3)
    }

    @Test func shortInputLeavesSilentTailAndRespectsBounds() {
        let input = stereoInput(frames: 10)
        let output = TestBufferList(buffers: 1, channels: 2, frames: 20) { _, _, _ in 9 }
        withState(gain: 1) { TapRenderer.render($0, input: input.raw, output: output.raw) }
        #expect(output.sample(frame: 9, channel: 0) == 0.5)
        #expect(output.sample(frame: 10, channel: 0) == 0)
        #expect(output.guardsIntact)
    }

    @Test func emptyInputGivesSilence() {
        let input = TestBufferList(buffers: 0, channels: 2, frames: 0)
        let output = TestBufferList(buffers: 1, channels: 2, frames: 8) { _, _, _ in 3 }
        withState(gain: 1) { TapRenderer.render($0, input: input.raw, output: output.raw) }
        #expect((0..<8).allSatisfy { output.sample(frame: $0, channel: 0) == 0 })
    }

    @Test func smoothingCoefficientMatchesTimeConstant() {
        let a = Double(TapRenderer.smoothingCoefficient(sampleRate: 48_000))
        // После 3τ (12 мс) остаток (1-a)^n ≈ e^-3.
        let residual = pow(1 - a, 48_000 * 0.012)
        #expect(abs(residual - exp(-3)) < 1e-3)
        #expect(TapRenderer.smoothingCoefficient(sampleRate: 0) == 1)
    }
}
