import AVFAudio
import Synchronization

/// Сигналы для проверки позиций на слух: в отличие от музыки, у них нет "привычного" направления.
enum Signal: Equatable {
    /// Синус, Гц.
    case tone(Double)
    /// Розовый шум - широкий спектр, HRTF слышна лучше всего.
    case pink
    /// Короткие щелчки шума 4 раза в секунду - чёткие транзиенты для локализации.
    case clicks
}

/// Состояние генератора. Живёт по указателю: render-блок не трогает ARC.
struct GeneratorState {
    var signal: Signal
    var sampleRate: Double
    var amplitude: Float
    var totalFrames: Int
    var fadeFrames: Int
    var frame = 0
    /// Остановка уже запрошена и конец огибающей перенесён.
    var isStopping = false
    var phase = 0.0
    /// xorshift32 - без аллокаций и системных вызовов.
    var random: UInt32 = 0x9E37_79B9
    /// Фильтр розового шума Пола Келлета.
    var b0: Float = 0, b1: Float = 0, b2: Float = 0, b3: Float = 0, b4: Float = 0, b5: Float = 0, b6: Float = 0
}

/// `@unchecked Sendable`: `state` пишет только render-поток, главный освобождает после остановки движка;
/// `stop` - атомик, которым главный поток просит плавно закончить (Ctrl-C).
struct GeneratorPointer: @unchecked Sendable {
    let state: UnsafeMutablePointer<GeneratorState>
    let stop: UnsafeMutablePointer<Atomic<Bool>>
}

/// Намеренно не изолирован: блок, созданный в `@MainActor`-контексте, получил бы проверку очереди
/// и упал бы на render-потоке.
enum Generator {
    static let clickRate = 4.0
    static let clickLength = 0.012

    static func makeNode(_ pointer: GeneratorPointer, format: AVAudioFormat) -> AVAudioSourceNode {
        AVAudioSourceNode(format: format) { _, _, frameCount, output in
            render(pointer.state, stop: pointer.stop, frames: Int(frameCount), output: output)
            return noErr
        }
    }

    // MARK: - REALTIME

    /// Без аллокаций и локов: арифметика по готовому состоянию. Огибающая 10 мс в начале и в конце -
    /// без щелчка на старте и при остановке.
    @_noLocks
    static func render(
        _ state: UnsafeMutablePointer<GeneratorState>, stop: UnsafeMutablePointer<Atomic<Bool>>,
        frames: Int, output: UnsafeMutablePointer<AudioBufferList>
    ) {
        if !state.pointee.isStopping, stop.pointee.load(ordering: .relaxed) {
            // Конец - через одну огибающую от текущего кадра: затухание вместо обрыва.
            state.pointee.isStopping = true
            state.pointee.totalFrames = min(state.pointee.totalFrames, state.pointee.frame + state.pointee.fadeFrames)
        }
        let list = output.pointee
        let count = Int(list.mNumberBuffers)
        let buffers = (UnsafeMutableRawPointer(output) + (MemoryLayout<AudioBufferList>.size - MemoryLayout<AudioBuffer>.size))
            .assumingMemoryBound(to: AudioBuffer.self)
        var i = 0
        while i < frames {
            let sample = next(state) * envelope(state) * state.pointee.amplitude
            var b = 0
            while b < count {
                if let data = buffers[b].mData?.assumingMemoryBound(to: Float.self),
                   i < Int(buffers[b].mDataByteSize) / MemoryLayout<Float>.size {
                    data[i] = sample
                }
                b += 1
            }
            state.pointee.frame += 1
            i += 1
        }
    }

    @inline(__always) @_noLocks
    static func envelope(_ state: UnsafeMutablePointer<GeneratorState>) -> Float {
        let fade = max(1, state.pointee.fadeFrames)
        let n = state.pointee.frame
        let toEnd = state.pointee.totalFrames - n
        guard toEnd > 0 else { return 0 }
        return Float(min(1, Double(min(n, toEnd)) / Double(fade)))
    }

    @inline(__always) @_noLocks
    static func white(_ state: UnsafeMutablePointer<GeneratorState>) -> Float {
        var x = state.pointee.random
        x ^= x << 13
        x ^= x >> 17
        x ^= x << 5
        state.pointee.random = x
        return Float(x) / Float(UInt32.max) * 2 - 1
    }

    @inline(__always) @_noLocks
    static func pink(_ state: UnsafeMutablePointer<GeneratorState>) -> Float {
        let w = white(state)
        state.pointee.b0 = 0.99886 * state.pointee.b0 + w * 0.0555179
        state.pointee.b1 = 0.99332 * state.pointee.b1 + w * 0.0750759
        state.pointee.b2 = 0.96900 * state.pointee.b2 + w * 0.1538520
        state.pointee.b3 = 0.86650 * state.pointee.b3 + w * 0.3104856
        state.pointee.b4 = 0.55000 * state.pointee.b4 + w * 0.5329522
        state.pointee.b5 = -0.7616 * state.pointee.b5 - w * 0.0168980
        let s = state.pointee
        let out = s.b0 + s.b1 + s.b2 + s.b3 + s.b4 + s.b5 + s.b6 + w * 0.5362
        state.pointee.b6 = w * 0.115926
        return out * 0.11
    }

    @inline(__always) @_noLocks
    static func next(_ state: UnsafeMutablePointer<GeneratorState>) -> Float {
        switch state.pointee.signal {
        case .tone(let frequency):
            let value = Float(sin(state.pointee.phase))
            state.pointee.phase += 2 * Double.pi * frequency / state.pointee.sampleRate
            if state.pointee.phase > 2 * Double.pi { state.pointee.phase -= 2 * Double.pi }
            return value
        case .pink:
            return pink(state)
        case .clicks:
            let period = Int(state.pointee.sampleRate / clickRate)
            let length = Int(state.pointee.sampleRate * clickLength)
            let position = state.pointee.frame % max(1, period)
            guard position < length else { return 0 }
            // Короткая огибающая Ханна внутри щелчка - без собственного "клика" на краях.
            let t = Double(position) / Double(max(1, length))
            return white(state) * Float(0.5 - 0.5 * cos(2 * Double.pi * t))
        }
    }
}
