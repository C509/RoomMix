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

    /// Текущий выход: объект - для движка, UID - для main sub-device aggregate'а.
    static func currentOutput() throws -> (device: AudioObject, uid: String) {
        let device = try AudioObject.defaultOutputDevice()
        return (device, try device.deviceUID())
    }
}
