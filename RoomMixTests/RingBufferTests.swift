import CoreAudio
import Foundation
import Synchronization
import Testing
@testable import RoomMix

/// Указатель на кольцо, передаваемый в потоки теста.
private struct RingRef: @unchecked Sendable {
    let pointer: UnsafeMutablePointer<RingBuffer>
}

/// Результат потока-читателя (пишется до `signal`, читается после `wait`).
private final class ConsumerResult: @unchecked Sendable {
    let stop = Atomic<Bool>(false)
    var framesRead = 0
    var firstMismatch: (index: Int, left: Float, right: Float)?
}

struct RingBufferTests {
    private func withRing<T>(capacity: Int, _ body: (UnsafeMutablePointer<RingBuffer>) throws -> T) rethrows -> T {
        let ring = RingBuffer.make(capacityFrames: capacity)
        defer { RingBuffer.destroy(ring) }
        return try body(ring)
    }

    /// Записать кадры `left = start + i`, `right = -(start + i)`.
    @discardableResult
    private func writeSequence(_ ring: UnsafeMutablePointer<RingBuffer>, start: Int, frames: Int) -> Int {
        var samples = [Float](repeating: 0, count: frames * 2)
        for i in 0..<frames {
            samples[i * 2] = Float(start + i)
            samples[i * 2 + 1] = -Float(start + i)
        }
        return samples.withUnsafeBufferPointer { p in
            ring.pointee.write(left: p.baseAddress!, right: p.baseAddress! + 1, stride: 2, frames: frames)
        }
    }

    private func read(_ ring: UnsafeMutablePointer<RingBuffer>, frames: Int) -> (count: Int, left: [Float], right: [Float]) {
        var left = [Float](repeating: 99, count: frames)
        var right = [Float](repeating: 99, count: frames)
        let count = left.withUnsafeMutableBufferPointer { l in
            right.withUnsafeMutableBufferPointer { r in
                ring.pointee.read(left: l.baseAddress!, right: r.baseAddress!, frames: frames)
            }
        }
        return (count, left, right)
    }

    @Test func capacityIsRoundedUpToPowerOfTwo() {
        withRing(capacity: 1000) { #expect($0.pointee.capacity == 1024) }
        withRing(capacity: 8192) { #expect($0.pointee.capacity == 8192) }
    }

    @Test func preservesOrderAndChannelsAcrossWrapAround() {
        withRing(capacity: 64) { ring in
            var next = 0
            var expected = 0
            // 50 итераций по 40/40 кадров - индексы много раз проходят границу ёмкости.
            for _ in 0..<50 {
                #expect(writeSequence(ring, start: next, frames: 40) == 40)
                next += 40
                let (count, left, right) = read(ring, frames: 40)
                #expect(count == 40)
                for i in 0..<count {
                    #expect(left[i] == Float(expected))
                    #expect(right[i] == -Float(expected))
                    expected += 1
                }
            }
            #expect(ring.pointee.underrunFrames.load(ordering: .relaxed) == 0)
            #expect(ring.pointee.overflowFrames.load(ordering: .relaxed) == 0)
        }
    }

    @Test func countsInputAndAudibleFrames() {
        withRing(capacity: 64) { ring in
            let silence = [Float](repeating: 0, count: 40)
            silence.withUnsafeBufferPointer { p in
                _ = ring.pointee.write(left: p.baseAddress!, right: p.baseAddress! + 1, stride: 2, frames: 20)
            }
            #expect(ring.pointee.inputFrames.load(ordering: .relaxed) == 20)
            #expect(ring.pointee.audibleFrames.load(ordering: .relaxed) == 0)
            // Блок со звуком считается целиком, даже если часть отброшена переполнением.
            writeSequence(ring, start: 1, frames: 50)
            #expect(ring.pointee.inputFrames.load(ordering: .relaxed) == 70)
            #expect(ring.pointee.audibleFrames.load(ordering: .relaxed) == 50)
        }
    }

    @Test func overflowDropsNewestAndKeepsBufferedData() {
        withRing(capacity: 64) { ring in
            #expect(writeSequence(ring, start: 0, frames: 50) == 50)
            #expect(writeSequence(ring, start: 50, frames: 30) == 14)
            #expect(ring.pointee.availableFrames() == 64)
            #expect(ring.pointee.overflowFrames.load(ordering: .relaxed) == 16)
            #expect(writeSequence(ring, start: 100, frames: 5) == 0)
            #expect(ring.pointee.overflowFrames.load(ordering: .relaxed) == 21)
            let (count, left, _) = read(ring, frames: 64)
            #expect(count == 64)
            #expect(left == (0..<64).map(Float.init))
        }
    }

    @Test func underrunFillsSilenceAndCounts() {
        withRing(capacity: 64) { ring in
            writeSequence(ring, start: 1, frames: 10)
            let (count, left, right) = read(ring, frames: 16)
            #expect(count == 10)
            #expect(left[9] == 10)
            #expect(left[10...].allSatisfy { $0 == 0 })
            #expect(right[10...].allSatisfy { $0 == 0 })
            #expect(ring.pointee.underrunFrames.load(ordering: .relaxed) == 6)
            #expect(ring.pointee.availableFrames() == 0)
            // Пустое кольцо: всё тишина, индексы не уходят вперёд писателя.
            #expect(read(ring, frames: 8).count == 0)
            writeSequence(ring, start: 11, frames: 4)
            #expect(read(ring, frames: 4).left == [11, 12, 13, 14])
        }
    }

    @Test func skipKeepsNewestFrames() {
        withRing(capacity: 128) { ring in
            writeSequence(ring, start: 0, frames: 100)
            #expect(ring.pointee.skip(toFill: 30) == 70)
            #expect(ring.pointee.availableFrames() == 30)
            #expect(read(ring, frames: 1).left == [70])
            #expect(ring.pointee.skip(toFill: 100) == 0)
        }
    }

    @Test func writesFromAudioBufferListLayouts() {
        withRing(capacity: 64) { ring in
            let interleaved = TestBufferList(buffers: 1, channels: 2, frames: 4) { _, f, c in c == 0 ? Float(f) : -Float(f) }
            #expect(ring.pointee.write(interleaved.raw, hostTime: 0, ticksPerFrame: 0) == 4)
            let planar = TestBufferList(buffers: 2, channels: 1, frames: 4) { b, f, _ in b == 0 ? Float(10 + f) : -Float(10 + f) }
            #expect(ring.pointee.write(planar.raw, hostTime: 0, ticksPerFrame: 0) == 4)
            let mono = TestBufferList(buffers: 1, channels: 1, frames: 2) { _, _, _ in 7 }
            #expect(ring.pointee.write(mono.raw, hostTime: 0, ticksPerFrame: 0) == 2)
            let empty = TestBufferList(buffers: 0, channels: 2, frames: 0)
            #expect(ring.pointee.write(empty.raw, hostTime: 0, ticksPerFrame: 0) == 0)

            let (count, left, right) = read(ring, frames: 10)
            #expect(count == 10)
            #expect(left == [0, 1, 2, 3, 10, 11, 12, 13, 7, 7])
            #expect(right == [0, -1, -2, -3, -10, -11, -12, -13, 7, 7])
        }
    }

    @Test func publishesOriginHostTime() {
        withRing(capacity: 64) { ring in
            let block = TestBufferList(buffers: 1, channels: 2, frames: 10)
            _ = ring.pointee.write(block.raw, hostTime: 0, ticksPerFrame: 500)
            #expect(ring.pointee.originHostTime.load(ordering: .relaxed) == 0)
            // Второй блок (кадр 10) захвачен в 1_000_000 -> кадр 0 был в 1_000_000 − 10·500.
            _ = ring.pointee.write(block.raw, hostTime: 1_000_000, ticksPerFrame: 500)
            #expect(ring.pointee.originHostTime.load(ordering: .relaxed) == 995_000)
        }
    }

    /// Писатель и читатель в разных потоках, блоки случайного размера. Читатель обязан увидеть
    /// ровно последовательность писателя: без пропусков, повторов и "рваных" кадров.
    @Test(.timeLimit(.minutes(1)))
    func concurrentProducerConsumerSeesExactSequence() {
        let total = 2_000_000 // Float точно представляет целые до 2^24
        let ring = RingRef(pointer: RingBuffer.make(capacityFrames: 1024))
        defer { RingBuffer.destroy(ring.pointer) }
        let result = ConsumerResult()
        let done = DispatchSemaphore(value: 0)

        let producer = Thread {
            var generator = SystemRandomNumberGenerator()
            var samples = [Float](repeating: 0, count: 2 * 512)
            var next = 0
            while next < total, !result.stop.load(ordering: .relaxed) {
                let block = min(Int.random(in: 1...512, using: &generator), total - next)
                for i in 0..<block {
                    samples[i * 2] = Float(next + i)
                    samples[i * 2 + 1] = -Float(next + i)
                }
                let written = samples.withUnsafeBufferPointer { p in
                    ring.pointer.pointee.write(left: p.baseAddress!, right: p.baseAddress! + 1, stride: 2, frames: block)
                }
                next += written // при переполнении недописанное повторим следующей итерацией
                if written < block { sched_yield() }
            }
            done.signal()
        }

        let consumer = Thread {
            var generator = SystemRandomNumberGenerator()
            var left = [Float](repeating: 0, count: 512)
            var right = [Float](repeating: 0, count: 512)
            var expected = 0
            outer: while expected < total {
                let block = Int.random(in: 1...512, using: &generator)
                let count = left.withUnsafeMutableBufferPointer { l in
                    right.withUnsafeMutableBufferPointer { r in
                        ring.pointer.pointee.read(left: l.baseAddress!, right: r.baseAddress!, frames: block)
                    }
                }
                for i in 0..<count where left[i] != Float(expected + i) || right[i] != -Float(expected + i) {
                    result.firstMismatch = (expected + i, left[i], right[i])
                    break outer
                }
                expected += count
                if count == 0 { sched_yield() }
            }
            result.framesRead = expected
            result.stop.store(true, ordering: .relaxed)
            done.signal()
        }

        producer.start()
        consumer.start()
        done.wait()
        done.wait()

        #expect(result.firstMismatch == nil, "\(String(describing: result.firstMismatch))")
        #expect(result.framesRead == total)
        // Писатель никогда не теряет данные: при переполнении он сам повторяет запись.
        #expect(ring.pointer.pointee.availableFrames() == 0)
    }
}
