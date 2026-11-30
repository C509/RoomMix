import AVFAudio
import CoreAudio

/// Создаёт `AVAudioSourceNode`, читающий из кольца источника.
///
/// Намеренно не `@MainActor`: замыкание, созданное в изолированном контексте, унаследовало бы
/// изоляцию, и Swift 6 вставил бы проверку очереди - на render-потоке это падение.
enum SourceNodeFactory {
    /// Стерео non-interleaved Float32 - то, что ждёт `SourceRenderer.render`.
    static func format(sampleRate: Double) -> AVAudioFormat? {
        AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: 2, interleaved: false)
    }

    static func makeNode(for stream: SourceStream, format: AVAudioFormat) -> AVAudioSourceNode {
        // Блок захватывает только тривиальную структуру с указателями - никакого ARC на render-потоке.
        // `stream` живёт дольше ноды (см. `SourceStream`).
        let pointers = stream.pointers
        return AVAudioSourceNode(format: format) { isSilence, timestamp, frameCount, output in
            let hostTime = (timestamp.pointee.mFlags.rawValue & AudioTimeStampFlags.hostTimeValid.rawValue) != 0
                ? timestamp.pointee.mHostTime : 0
            let silent = SourceRenderer.render(
                pointers.state, frames: Int(frameCount), hostTime: hostTime, output: output
            )
            isSilence.pointee = ObjCBool(silent)
            return noErr
        }
    }
}
