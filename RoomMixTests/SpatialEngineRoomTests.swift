import AVFAudio
import Synchronization
import Testing
@testable import RoomMix

/// Граф комнаты на настоящем `SpatialEngine` в offline-рендере. Регрессия: ветка, подключённая
/// к Environment на работающем движке, переставала опрашиваться - источник молчал навсегда.
@MainActor
struct SpatialEngineRoomTests {
    private static let sampleRate = 48_000.0
    private static let blockFrames: AVAudioFrameCount = 512
    private let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 2)!

    /// Сколько раз движок опросил ноду.
    private final class Pulls: Sendable {
        let count = Atomic<Int>(0)
        var value: Int { count.load(ordering: .relaxed) }
    }

    /// Синус 1 кГц в оба канала.
    private func makeTone(_ pulls: Pulls) -> AVAudioSourceNode {
        let step = Float(2 * Double.pi * 1_000 / Self.sampleRate)
        return AVAudioSourceNode(format: format) { _, _, frames, output in
            let start = pulls.count.wrappingAdd(1, ordering: .relaxed).oldValue
            for buffer in UnsafeMutableAudioBufferListPointer(output) {
                guard let data = buffer.mData?.assumingMemoryBound(to: Float.self) else { continue }
                for i in 0..<Int(frames) { data[i] = 0.5 * sin(step * Float(start * Int(frames) + i)) }
            }
            return noErr
        }
    }

    private func render(_ engine: SpatialEngine, blocks: Int) throws -> (left: Float, right: Float) {
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: Self.blockFrames))
        var result: (Float, Float) = (0, 0)
        for _ in 0..<blocks {
            let status = try engine.renderOffline(Self.blockFrames, to: buffer)
            #expect(status == .success)
            let channels = try #require(buffer.floatChannelData)
            func rms(_ c: Int) -> Float {
                var sum: Float = 0
                for i in 0..<Int(buffer.frameLength) { sum += channels[c][i] * channels[c][i] }
                return (sum / Float(max(1, buffer.frameLength))).squareRoot()
            }
            result = (rms(0), rms(1))
        }
        return result
    }

    @Test func roomBranchKeepsPullingAfterLiveSwitches() throws {
        let engine = try SpatialEngine(offlineFormat: format)
        let pullsA = Pulls()
        let left = RoomPosition(x: -2, y: 0, z: 0)
        try engine.attach(id: "a", node: makeTone(pullsA), format: format, stream: nil, mode: .mixer, position: left)
        _ = try render(engine, blocks: 5)

        // Микшер -> Комната на работающем движке.
        try engine.setMode(id: "a", .room)
        var before = pullsA.value
        let room = try render(engine, blocks: 20)
        #expect(pullsA.value > before, "ветка комнаты не опрашивается")
        #expect(room.left > 0.01)
        #expect(room.left > room.right * 1.5, "источник слева должен быть громче слева")

        // Туда-обратно.
        try engine.setMode(id: "a", .mixer)
        _ = try render(engine, blocks: 5)
        try engine.setMode(id: "a", .room)
        before = pullsA.value
        _ = try render(engine, blocks: 10)
        #expect(pullsA.value > before)

        // Второй источник сразу в комнату, пока первый уже там.
        let pullsB = Pulls()
        try engine.attach(
            id: "b", node: makeTone(pullsB), format: format, stream: nil, mode: .room,
            position: RoomPosition(x: 2, y: 0, z: 0)
        )
        let beforeA = pullsA.value, beforeB = pullsB.value
        _ = try render(engine, blocks: 10)
        #expect(pullsA.value > beforeA)
        #expect(pullsB.value > beforeB)
        engine.stop()
    }

    /// Компрессор "Фона", reverb и препятствие в цепочке не ломают опрос ветки комнаты.
    @Test func backgroundBranchKeepsPulling() throws {
        let engine = try SpatialEngine(offlineFormat: format)
        let pulls = Pulls()
        let behind = RoomPosition(x: 2, y: 0, z: 2.5)
        try engine.attach(id: "a", node: makeTone(pulls), format: format, stream: nil, mode: .room, position: behind)
        engine.setBackground(id: "a", true)
        engine.setBarrier(id: "a", .object)
        engine.setRoomPreset(.hall)
        var before = pulls.value
        let out = try render(engine, blocks: 20)
        #expect(pulls.value > before)
        #expect(max(out.left, out.right) > 0.001)

        // Смена пресета и выключение "Фона" на ходу.
        engine.setRoomPreset(.smallRoom)
        engine.setBackground(id: "a", false)
        engine.setBarrier(id: "a", .wall)
        before = pulls.value
        _ = try render(engine, blocks: 10)
        #expect(pulls.value > before)
        engine.stop()
    }

    @Test func farSourceIsQuieter() throws {
        func level(at distance: Float) throws -> Float {
            let engine = try SpatialEngine(offlineFormat: format)
            try engine.attach(
                id: "a", node: makeTone(Pulls()), format: format, stream: nil, mode: .mixer,
                position: RoomPosition(x: 0, y: 0, z: -distance)
            )
            _ = try render(engine, blocks: 3)
            try engine.setMode(id: "a", .room)
            let out = try render(engine, blocks: 20)
            engine.stop()
            return max(out.left, out.right)
        }
        let near = try level(at: 1)
        let far = try level(at: 8)
        #expect(near > 0.01)
        #expect(far < near * 0.5)
    }
}
