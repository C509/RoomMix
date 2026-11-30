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
