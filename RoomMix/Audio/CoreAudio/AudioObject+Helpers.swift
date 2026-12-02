import CoreAudio
import Foundation
import os

/// Ошибка вызова Core Audio: исходный `OSStatus`, селектор свойства и контекст.
struct CoreAudioError: Error, CustomStringConvertible {
    let status: OSStatus
    let selector: AudioObjectPropertySelector
    let context: String

    var description: String {
        "\(context) '\(fourCC(selector))' failed: '\(fourCC(UInt32(bitPattern: status)))' (\(status))"
    }

    /// Объект исчез между вызовами (процесс завершился, устройство отключили) - ожидаемая гонка.
    var isMissingObject: Bool {
        status == kAudioHardwareBadObjectError || status == kAudioHardwareBadDeviceError
    }
}

/// Core Audio-вызов, ошибка которого не должна прерывать работу: она уходит в лог, результат - `nil`.
/// Вместо `try?`: ни один `OSStatus` не теряется молча. Исчезнувший объект - уровень `debug`, остальное - `error`.
/// - Parameter foreign: объект чужой (обход всех устройств / tap'ов системы) - любая ошибка ожидаема, `debug`.
func attempt<T>(_ context: StaticString, log: Logger, foreign: Bool = false, _ body: () throws -> T) -> T? {
    do {
        return try body()
    } catch let error as CoreAudioError where foreign || error.isMissingObject {
        log.debug("\(context.description, privacy: .public): \(error.description, privacy: .public)")
        return nil
    } catch {
        log.error("\(context.description, privacy: .public): \(String(describing: error), privacy: .public)")
        return nil
    }
}

/// FourCC-код в читаемом виде ('prs#'), иначе - число.
func fourCC(_ value: UInt32) -> String {
    let bytes = [24, 16, 8, 0].map { UInt8((value >> UInt32($0)) & 0xFF) }
    guard bytes.allSatisfy({ $0 >= 32 && $0 < 127 }) else { return String(value) }
    return String(decoding: bytes, as: UTF8.self)
}

@inline(__always)
private func check(_ status: OSStatus, _ selector: AudioObjectPropertySelector, _ context: String) throws {
    guard status == noErr else { throw CoreAudioError(status: status, selector: selector, context: context) }
}

extension AudioObjectPropertyAddress {
    init(
        _ selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
        element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain
    ) {
        self.init(mSelector: selector, mScope: scope, mElement: element)
    }
}

/// Типизированная обёртка над `AudioObjectID`. Все чтения свойств бросают `CoreAudioError`.
struct AudioObject: Hashable, Sendable {
    let id: AudioObjectID

    init(_ id: AudioObjectID) { self.id = id }

    static let system = AudioObject(AudioObjectID(kAudioObjectSystemObject))

    /// Скалярное свойство фиксированного размера (UInt32, pid_t, Float64, ...).
    func read<T: BitwiseCopyable>(
        _ selector: AudioObjectPropertySelector,
        as type: T.Type,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
        element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain
    ) throws -> T {
        var address = AudioObjectPropertyAddress(selector, scope: scope, element: element)
        let raw = UnsafeMutableRawPointer.allocate(
            byteCount: MemoryLayout<T>.size, alignment: MemoryLayout<T>.alignment
        )
        defer { raw.deallocate() }
        var size = UInt32(MemoryLayout<T>.size)
        try check(AudioObjectGetPropertyData(id, &address, 0, nil, &size, raw), selector, "read")
        guard size == UInt32(MemoryLayout<T>.size) else {
            throw CoreAudioError(status: kAudioHardwareBadPropertySizeError, selector: selector, context: "read size")
        }
        return raw.load(as: T.self)
    }

    /// Свойство-массив (списки объектов и т.п.).
    func readArray<T: BitwiseCopyable>(
        _ selector: AudioObjectPropertySelector,
        of type: T.Type,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
        element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain
    ) throws -> [T] {
        var address = AudioObjectPropertyAddress(selector, scope: scope, element: element)
        var size: UInt32 = 0
        try check(AudioObjectGetPropertyDataSize(id, &address, 0, nil, &size), selector, "readArray size")
        let stride = MemoryLayout<T>.stride
        let capacity = Int(size) / stride
        guard capacity > 0 else { return [] }
        var status: OSStatus = noErr
        let result = [T](unsafeUninitializedCapacity: capacity) { buffer, initialized in
            var ioSize = UInt32(capacity * stride)
            status = AudioObjectGetPropertyData(id, &address, 0, nil, &ioSize, buffer.baseAddress!)
            initialized = status == noErr ? min(capacity, Int(ioSize) / stride) : 0
        }
        try check(status, selector, "readArray")
        return result
    }

    /// CFString-свойство (вызывающий владеет +1 ссылкой - забираем её через takeRetainedValue).
    func readString(
        _ selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
        element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain
    ) throws -> String? {
        var address = AudioObjectPropertyAddress(selector, scope: scope, element: element)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        try check(AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value), selector, "readString")
        guard let string = value?.takeRetainedValue() as String?, !string.isEmpty else { return nil }
        return string
    }

    /// Подписка на изменение свойства. Листенер живёт, пока жив токен (или до `invalidate()`).
    func addListener(
        _ selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
        element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain,
        queue: DispatchQueue,
        handler: @escaping @Sendable () -> Void
    ) throws -> PropertyListenerToken {
        var address = AudioObjectPropertyAddress(selector, scope: scope, element: element)
        let block: AudioObjectPropertyListenerBlock = { _, _ in handler() }
        try check(AudioObjectAddPropertyListenerBlock(id, &address, queue, block), selector, "addListener")
        return PropertyListenerToken(object: self, address: address, queue: queue, block: block)
    }
}

/// Владеет зарегистрированным листенером. Снимается явно через `invalidate()` или в `deinit`.
final class PropertyListenerToken {
    private static let log = Logger(subsystem: "com.local.roommix", category: "CoreAudio")

    private let object: AudioObject
    private let address: AudioObjectPropertyAddress
    private let queue: DispatchQueue
    private let block: AudioObjectPropertyListenerBlock
    private var isActive = true

    fileprivate init(
        object: AudioObject,
        address: AudioObjectPropertyAddress,
        queue: DispatchQueue,
        block: @escaping AudioObjectPropertyListenerBlock
    ) {
        self.object = object
        self.address = address
        self.queue = queue
        self.block = block
    }

    func invalidate() {
        guard isActive else { return }
        isActive = false
        var address = address
        let status = AudioObjectRemovePropertyListenerBlock(object.id, &address, queue, block)
        // Объект процесса мог уже исчезнуть - тогда листенер снят вместе с ним.
        if status != noErr && status != kAudioHardwareBadObjectError {
            let error = CoreAudioError(status: status, selector: address.mSelector, context: "removeListener")
            Self.log.error("\(error.description, privacy: .public)")
        }
    }

    deinit { invalidate() }
}

// MARK: - Записываемые свойства, устройства, IOProc

extension AudioObject {
    /// Записать CF/ObjC-объект (например, `CATapDescription` в `kAudioTapPropertyDescription`).
    func writeObject(
        _ selector: AudioObjectPropertySelector,
        _ value: AnyObject,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
        element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain
    ) throws {
        var address = AudioObjectPropertyAddress(selector, scope: scope, element: element)
        try withExtendedLifetime(value) {
            var ref = Unmanaged.passUnretained(value)
            let size = UInt32(MemoryLayout<Unmanaged<AnyObject>>.size)
            try check(AudioObjectSetPropertyData(id, &address, 0, nil, size, &ref), selector, "writeObject")
        }
    }

    /// Записать скалярное свойство фиксированного размера.
    func write<T: BitwiseCopyable>(
        _ selector: AudioObjectPropertySelector,
        _ value: T,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
        element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain
    ) throws {
        var address = AudioObjectPropertyAddress(selector, scope: scope, element: element)
        var value = value
        try check(AudioObjectSetPropertyData(id, &address, 0, nil, UInt32(MemoryLayout<T>.size), &value),
                  selector, "write")
    }

    /// Размер IO-буфера устройства в кадрах (для IO этого процесса).
    func bufferFrameSize() throws -> UInt32 {
        try read(kAudioDevicePropertyBufferFrameSize, as: UInt32.self)
    }

    /// Попросить IO-буфер `preferred` кадров, в пределах `kAudioDevicePropertyBufferFrameSizeRange`.
    /// HAL применяет размер к IO нашего процесса, другие клиенты устройства не затрагиваются.
    func setBufferFrameSize(preferred: UInt32) throws {
        let range = try read(kAudioDevicePropertyBufferFrameSizeRange, as: AudioValueRange.self)
        let clamped = UInt32(min(max(Double(preferred), range.mMinimum), range.mMaximum))
        guard try bufferFrameSize() != clamped else { return }
        try write(kAudioDevicePropertyBufferFrameSize, clamped)
    }

    /// Текущее устройство вывода по умолчанию.
    static func defaultOutputDevice() throws -> AudioObject {
        let id = try system.read(kAudioHardwarePropertyDefaultOutputDevice, as: AudioObjectID.self)
        guard id != kAudioObjectUnknown else {
            throw CoreAudioError(status: kAudioHardwareBadDeviceError,
                                 selector: kAudioHardwarePropertyDefaultOutputDevice, context: "defaultOutputDevice")
        }
        return AudioObject(id)
    }

    func deviceUID() throws -> String {
        guard let uid = try readString(kAudioDevicePropertyDeviceUID) else {
            throw CoreAudioError(status: kAudioHardwareUnknownPropertyError,
                                 selector: kAudioDevicePropertyDeviceUID, context: "deviceUID empty")
        }
        return uid
    }

    func hasProperty(
        _ selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
        element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain
    ) -> Bool {
        var address = AudioObjectPropertyAddress(selector, scope: scope, element: element)
        return AudioObjectHasProperty(id, &address)
    }

    /// `kAudioDeviceTransportType*` (Bluetooth, USB, built-in, ...).
    func transportType() throws -> UInt32 {
        try read(kAudioDevicePropertyTransportType, as: UInt32.self)
    }

    /// Текущий источник данных выхода (`'hdpn'`, `'ispk'`, ...). `nil`, если у устройства его нет.
    func outputDataSource() throws -> UInt32? {
        guard hasProperty(kAudioDevicePropertyDataSource, scope: kAudioObjectPropertyScopeOutput) else { return nil }
        return try read(kAudioDevicePropertyDataSource, as: UInt32.self, scope: kAudioObjectPropertyScopeOutput)
    }

    func nominalSampleRate() throws -> Float64 {
        try read(kAudioDevicePropertyNominalSampleRate, as: Float64.self)
    }

    /// `kAudioDevicePropertyDeviceIsAlive`: устройство ещё существует (AirPods могли отключиться).
    func isAlive() throws -> Bool {
        try read(kAudioDevicePropertyDeviceIsAlive, as: UInt32.self) != 0
    }

    /// Прочитать CF/ObjC-объект (например, `CATapDescription` из `kAudioTapPropertyDescription`).
    func readObject<T: AnyObject>(
        _ selector: AudioObjectPropertySelector,
        as type: T.Type,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
        element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain
    ) throws -> T? {
        var address = AudioObjectPropertyAddress(selector, scope: scope, element: element)
        var value: Unmanaged<AnyObject>?
        var size = UInt32(MemoryLayout<Unmanaged<AnyObject>?>.size)
        try check(AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value), selector, "readObject")
        return value?.takeRetainedValue() as? T
    }

    /// Регистрирует IO-блок. `queue == nil` - блок вызывается прямо на IO-потоке HAL.
    func createIOProc(block: @escaping AudioDeviceIOBlock) throws -> AudioDeviceIOProcID {
        var procID: AudioDeviceIOProcID?
        try check(AudioDeviceCreateIOProcIDWithBlock(&procID, id, nil, block), 0, "createIOProc")
        guard let procID else {
            throw CoreAudioError(status: kAudioHardwareIllegalOperationError, selector: 0, context: "createIOProc nil")
        }
        return procID
    }

    /// `kAudioDevicePropertyIOProcStreamUsage`: IOProc не использует выходные потоки устройства
    /// (получит NULL-буферы). Вызывать до `start`.
    func disableOutputStreams(for procID: AudioDeviceIOProcID) throws {
        let scope = kAudioObjectPropertyScopeOutput
        let streams = try readArray(kAudioDevicePropertyStreams, of: AudioObjectID.self, scope: scope)
        guard !streams.isEmpty else { return }
        guard let offset = MemoryLayout<AudioHardwareIOProcStreamUsage>.offset(of: \.mStreamIsOn) else {
            throw CoreAudioError(status: kAudioHardwareBadPropertySizeError,
                                 selector: kAudioDevicePropertyIOProcStreamUsage, context: "stream usage layout")
        }
        let size = offset + streams.count * MemoryLayout<UInt32>.stride
        let raw = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: MemoryLayout<AudioHardwareIOProcStreamUsage>.alignment)
        defer { raw.deallocate() }
        let usage = raw.bindMemory(to: AudioHardwareIOProcStreamUsage.self, capacity: 1)
        usage.pointee.mIOProc = unsafeBitCast(procID, to: UnsafeMutableRawPointer.self)
        usage.pointee.mNumberStreams = UInt32(streams.count)
        let flags = (raw + offset).bindMemory(to: UInt32.self, capacity: streams.count)
        for index in 0..<streams.count { flags[index] = 0 }
        var address = AudioObjectPropertyAddress(kAudioDevicePropertyIOProcStreamUsage, scope: scope)
        try check(AudioObjectSetPropertyData(id, &address, 0, nil, UInt32(size), raw),
                  kAudioDevicePropertyIOProcStreamUsage, "disableOutputStreams")
    }

    func start(_ procID: AudioDeviceIOProcID) throws {
        try check(AudioDeviceStart(id, procID), 0, "AudioDeviceStart")
    }

    func stop(_ procID: AudioDeviceIOProcID) throws {
        try check(AudioDeviceStop(id, procID), 0, "AudioDeviceStop")
    }

    /// Дожидается завершения текущего вызова блока - после возврата RT-состояние можно освобождать.
    func destroyIOProc(_ procID: AudioDeviceIOProcID) throws {
        try check(AudioDeviceDestroyIOProcID(id, procID), 0, "AudioDeviceDestroyIOProcID")
    }
}

// MARK: - Taps и aggregate-устройства

enum AudioHardware {
    static func createProcessTap(_ description: CATapDescription) throws -> AudioObject {
        var id = AudioObjectID(kAudioObjectUnknown)
        try check(AudioHardwareCreateProcessTap(description, &id), 0, "AudioHardwareCreateProcessTap")
        return AudioObject(id)
    }

    static func destroyProcessTap(_ tap: AudioObject) throws {
        try check(AudioHardwareDestroyProcessTap(tap.id), 0, "AudioHardwareDestroyProcessTap")
    }

    static func createAggregateDevice(_ description: [String: Any]) throws -> AudioObject {
        var id = AudioObjectID(kAudioObjectUnknown)
        try check(AudioHardwareCreateAggregateDevice(description as CFDictionary, &id), 0,
                  "AudioHardwareCreateAggregateDevice")
        return AudioObject(id)
    }

    static func destroyAggregateDevice(_ device: AudioObject) throws {
        try check(AudioHardwareDestroyAggregateDevice(device.id), 0, "AudioHardwareDestroyAggregateDevice")
    }

    /// Все устройства, видимые этому процессу (в том числе его приватные aggregate'ы).
    static func devices() throws -> [AudioObject] {
        try AudioObject.system.readArray(kAudioHardwarePropertyDevices, of: AudioObjectID.self).map(AudioObject.init)
    }

    /// Все process tap'ы, видимые этому процессу (в том числе его приватные).
    static func taps() throws -> [AudioObject] {
        try AudioObject.system.readArray(kAudioHardwarePropertyTapList, of: AudioObjectID.self).map(AudioObject.init)
    }
}
