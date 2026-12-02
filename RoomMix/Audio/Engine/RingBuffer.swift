import CoreAudio
import Synchronization

/// Lock-free SPSC кольцо стерео-кадров Float32 (interleaved внутри).
///
/// Писатель - IO-поток aggregate-устройства, читатель - render-поток AVAudioEngine.
/// Индексы - монотонные счётчики кадров (UInt64 не переполнится за время жизни процесса):
/// `writeIndex` меняет только писатель, `readIndex` - только читатель; release/acquire
/// гарантирует, что сэмплы видны раньше, чем сдвинутый индекс.
///
/// Живёт в заранее выделенной памяти (`RingBuffer.make`), адрес стабилен.
struct RingBuffer: ~Copyable {
    static let channels = 2

    /// Ёмкость в кадрах, степень двойки.
    let capacity: Int
    private let mask: Int
    private let storage: UnsafeMutablePointer<Float>

    private let writeIndex = Atomic<UInt64>(0)
    private let readIndex = Atomic<UInt64>(0)
    /// Кадры, отброшенные писателем из-за переполнения.
    let overflowFrames = Atomic<UInt64>(0)
    /// Кадры, недоданные читателю (заполнены тишиной).
    let underrunFrames = Atomic<UInt64>(0)
    /// Все кадры, которые пришли писателю (в том числе отброшенные) - признак того, что IOProc жив.
    let inputFrames = Atomic<UInt64>(0)
    /// Кадры блоков, где был хоть один ненулевой сэмпл. Стоит при живом писателе - tap отдаёт цифровую тишину.
    let audibleFrames = Atomic<UInt64>(0)
    /// Host time кадра с индексом 0 (`hostTime(блока) − индекс·тиков_на_кадр`); 0 - неизвестно.
    /// Одно слово вместо пары (индекс, время) - читатель не увидит "разорванную" пару.
    let originHostTime = Atomic<UInt64>(0)

    init(capacityFrames: Int) {
        var capacity = 1
        while capacity < max(2, capacityFrames) { capacity <<= 1 }
        self.capacity = capacity
        mask = capacity - 1
        storage = .allocate(capacity: capacity * Self.channels)
        storage.initialize(repeating: 0, count: capacity * Self.channels)
    }

    deinit { storage.deallocate() }

    // MARK: - Не realtime

    static func make(capacityFrames: Int) -> UnsafeMutablePointer<RingBuffer> {
        let pointer = UnsafeMutablePointer<RingBuffer>.allocate(capacity: 1)
        pointer.initialize(to: RingBuffer(capacityFrames: capacityFrames))
        return pointer
    }

    /// Вызывать, когда ни писатель, ни читатель больше не обращаются к кольцу.
    static func destroy(_ pointer: UnsafeMutablePointer<RingBuffer>) {
        pointer.deinitialize(count: 1)
        pointer.deallocate()
    }

    // MARK: - REALTIME: писатель

    /// Записать `frames` кадров (`left[i·stride]`, `right[i·stride]`).
    /// При переполнении лишнее отбрасывается (читатель не трогается) - возвращает записанное число.
    @_noLocks
    func write(
        left: UnsafePointer<Float>, right: UnsafePointer<Float>, stride: Int, frames: Int
    ) -> Int {
        guard frames > 0 else { return 0 }
        inputFrames.wrappingAdd(UInt64(frames), ordering: .relaxed)
        var probe = 0
        while probe < frames {
            if left[probe * stride] != 0 || right[probe * stride] != 0 {
                audibleFrames.wrappingAdd(UInt64(frames), ordering: .relaxed)
                break
            }
            probe += 1
        }
        let write = writeIndex.load(ordering: .relaxed)
        let read = readIndex.load(ordering: .acquiring)
        let free = capacity - Int(write &- read)
        let count = min(frames, max(0, free))
        if count < frames {
            overflowFrames.wrappingAdd(UInt64(frames - count), ordering: .relaxed)
        }
        let start = Int(write & UInt64(mask))
        var i = 0
        while i < count {
            let slot = ((start + i) & mask) * Self.channels
            storage[slot] = left[i * stride]
            storage[slot + 1] = right[i * stride]
            i += 1
        }
        writeIndex.store(write &+ UInt64(count), ordering: .releasing)
        return count
    }

    /// Запись из `AudioBufferList` (interleaved стерео, два моно-буфера или моно -> дубль).
    /// `hostTime` - момент первого кадра блока (0 - неизвестен).
    @_noLocks
    func write(
        _ list: UnsafePointer<AudioBufferList>, hostTime: UInt64, ticksPerFrame: Double
    ) -> Int {
        guard let input = AudioBufferAccess.stereo(UnsafeMutablePointer(mutating: list)) else { return 0 }
        if hostTime != 0, ticksPerFrame > 0 {
            let index = writeIndex.load(ordering: .relaxed)
            originHostTime.store(hostTime &- UInt64(Double(index) * ticksPerFrame), ordering: .relaxed)
        }
        return write(left: input.left, right: input.right, stride: input.stride, frames: input.frames)
    }

    // MARK: - REALTIME: читатель

    /// Сколько кадров доступно читателю.
    @_noLocks
    func availableFrames() -> Int {
        let read = readIndex.load(ordering: .relaxed)
        return Int(writeIndex.load(ordering: .acquiring) &- read)
    }

    /// Индекс следующего кадра для чтения.
    @_noLocks
    func readPosition() -> UInt64 { readIndex.load(ordering: .relaxed) }

    /// Прочитать до `frames` кадров в два моно-буфера. Недобор заполняется тишиной и учитывается
    /// в `underrunFrames`. Возвращает число реально прочитанных кадров.
    @_noLocks
    func read(
        left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>, frames: Int
    ) -> Int {
        guard frames > 0 else { return 0 }
        let read = readIndex.load(ordering: .relaxed)
        let write = writeIndex.load(ordering: .acquiring)
        let count = min(frames, Int(write &- read))
        let start = Int(read & UInt64(mask))
        var i = 0
        while i < count {
            let slot = ((start + i) & mask) * Self.channels
            left[i] = storage[slot]
            right[i] = storage[slot + 1]
            i += 1
        }
        while i < frames {
            left[i] = 0
            right[i] = 0
            i += 1
        }
        if count < frames {
            underrunFrames.wrappingAdd(UInt64(frames - count), ordering: .relaxed)
        }
        readIndex.store(read &+ UInt64(count), ordering: .releasing)
        return count
    }

    /// Выбросить самые старые кадры так, чтобы осталось не больше `fill`. Возвращает число выброшенных.
    @_noLocks
    func skip(toFill fill: Int) -> Int {
        let read = readIndex.load(ordering: .relaxed)
        let write = writeIndex.load(ordering: .acquiring)
        let excess = Int(write &- read) - max(0, fill)
        guard excess > 0 else { return 0 }
        readIndex.store(read &+ UInt64(excess), ordering: .releasing)
        return excess
    }
}
