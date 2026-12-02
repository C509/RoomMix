import AppKit
import Carbon.HIToolbox
import os

/// Глобальное сочетание клавиш через Carbon `RegisterEventHotKey`: работает без доступа к Accessibility
/// и не видит других нажатий. Обработчик вызывается на главном потоке (Carbon-события приходят в main run loop).
@MainActor
final class GlobalHotKey {
    /// ⌃⌥M - открыть поповер. Фиксированное, без настройки.
    static let openPopover = (keyCode: UInt32(kVK_ANSI_M), modifiers: UInt32(controlKey | optionKey), title: "⌃⌥M")

    private let action: @MainActor () -> Void
    private var hotKey: EventHotKeyRef?
    private var handler: EventHandlerRef?

    private static let log = Logger(subsystem: "com.local.roommix", category: "GlobalHotKey")
    /// 'RMix'
    private static let signature: OSType = 0x524D_6978

    init(keyCode: UInt32, modifiers: UInt32, action: @escaping @MainActor () -> Void) throws {
        self.action = action
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let context = Unmanaged.passUnretained(self).toOpaque()
        try Self.check(
            InstallEventHandler(GetApplicationEventTarget(), Self.callback, 1, &spec, context, &handler),
            "InstallEventHandler"
        )
        let id = EventHotKeyID(signature: Self.signature, id: 1)
        do {
            try Self.check(
                RegisterEventHotKey(keyCode, modifiers, id, GetApplicationEventTarget(), 0, &hotKey),
                "RegisterEventHotKey"
            )
        } catch {
            unregister()
            throw error
        }
    }

    func unregister() {
        if let hotKey {
            let status = UnregisterEventHotKey(hotKey)
            if status != noErr { Self.log.error("UnregisterEventHotKey: \(status)") }
        }
        hotKey = nil
        if let handler {
            let status = RemoveEventHandler(handler)
            if status != noErr { Self.log.error("RemoveEventHandler: \(status)") }
        }
        handler = nil
    }

    isolated deinit { unregister() }

    private static let callback: EventHandlerUPP = { _, _, context in
        guard let context else { return OSStatus(eventNotHandledErr) }
        // Указатель не Sendable - в изолированный контекст передаём адрес числом.
        let address = UInt(bitPattern: context)
        MainActor.assumeIsolated {
            guard let pointer = UnsafeRawPointer(bitPattern: address) else { return }
            Unmanaged<GlobalHotKey>.fromOpaque(pointer).takeUnretainedValue().action()
        }
        return noErr
    }

    private static func check(_ status: OSStatus, _ context: String) throws {
        guard status == noErr else { throw HotKeyError(status: status, context: context) }
    }

    struct HotKeyError: Error, CustomStringConvertible {
        let status: OSStatus
        let context: String
        var description: String { "\(context) failed: \(status)" }
    }
}
