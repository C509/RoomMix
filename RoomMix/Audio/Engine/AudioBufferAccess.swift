import CoreAudio

/// RT-безопасный доступ к `AudioBufferList` без `UnsafeMutableAudioBufferListPointer`
/// (он не @inlinable, и `@_noLocks` не может доказать его безопасность).
enum AudioBufferAccess {
    /// Левый/правый канал + шаг между кадрами.
    struct Stereo {
        var left: UnsafeMutablePointer<Float>
        var right: UnsafeMutablePointer<Float>
        var stride: Int
        var frames: Int
        var isMono: Bool
    }

    /// `mBuffers` - хвостовой массив сразу после `mNumberBuffers`.
    @inline(__always) @_noLocks
    static func buffers(_ list: UnsafeMutablePointer<AudioBufferList>) -> UnsafeMutablePointer<AudioBuffer> {
        let offset = MemoryLayout<AudioBufferList>.size - MemoryLayout<AudioBuffer>.size
        return (UnsafeMutableRawPointer(list) + offset).assumingMemoryBound(to: AudioBuffer.self)
    }

    /// Стерео из первого буфера (interleaved) или из двух первых (non-interleaved). Float32.
    /// Моно-вход отдаётся как `left == right`.
    @inline(__always) @_noLocks
    static func stereo(_ list: UnsafeMutablePointer<AudioBufferList>) -> Stereo? {
        let count = Int(list.pointee.mNumberBuffers)
        guard count > 0 else { return nil }
        let buffer = buffers(list)
        guard let first = buffer[0].mData?.assumingMemoryBound(to: Float.self) else { return nil }
        let channelCount = Int(buffer[0].mNumberChannels)
        guard channelCount > 0 else { return nil }
        let frames = Int(buffer[0].mDataByteSize) / (MemoryLayout<Float>.size * channelCount)
        if channelCount >= 2 {
            return Stereo(left: first, right: first + 1, stride: channelCount, frames: frames, isMono: false)
        }
        if count >= 2, buffer[1].mNumberChannels == 1,
           let second = buffer[1].mData?.assumingMemoryBound(to: Float.self) {
            let secondFrames = Int(buffer[1].mDataByteSize) / MemoryLayout<Float>.size
            return Stereo(left: first, right: second, stride: 1, frames: min(frames, secondFrames), isMono: false)
        }
        return Stereo(left: first, right: first, stride: 1, frames: frames, isMono: true)
    }

    /// Обнулить все буферы списка.
    @inline(__always) @_noLocks
    static func zero(_ list: UnsafeMutablePointer<AudioBufferList>) {
        let count = Int(list.pointee.mNumberBuffers)
        let buffer = buffers(list)
        var index = 0
        while index < count {
            if let data = buffer[index].mData?.assumingMemoryBound(to: Float.self) {
                let samples = Int(buffer[index].mDataByteSize) / MemoryLayout<Float>.size
                var sample = 0
                while sample < samples {
                    data[sample] = 0
                    sample += 1
                }
            }
            index += 1
        }
    }
}
