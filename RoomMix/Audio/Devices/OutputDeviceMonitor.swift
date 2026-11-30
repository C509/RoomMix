import CoreAudio
import Foundation

/// Следит за сменой устройства вывода по умолчанию. Тип устройства (наушники/колонки) - на этапе 4.
@MainActor
final class OutputDeviceMonitor {
    var onChange: (() -> Void)?

    private var token: PropertyListenerToken?

    func start() throws {
        guard token == nil else { return }
        token = try AudioObject.system.addListener(kAudioHardwarePropertyDefaultOutputDevice, queue: .main) { [weak self] in
            MainActor.assumeIsolated { self?.onChange?() }
        }
    }

    func stop() {
        token?.invalidate()
        token = nil
    }

    /// UID текущего выхода - для main sub-device aggregate'а.
    static func currentOutputUID() throws -> String {
        try AudioObject.defaultOutputDevice().deviceUID()
    }
}
