import CoreAudio
import Foundation
import Testing
@testable import RoomMix

/// Синтетический AudioBufferList: `buffers` буферов по `channels` interleaved-каналов, Float32.
final class TestBufferList {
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
