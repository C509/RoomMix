import CoreAudio
import Foundation
import os

/// Следит за устройством вывода по умолчанию и его типом (наушники / колонки).
///
/// Втыкание наушников в 3.5 мм не меняет устройство по умолчанию - меняется его data source,
/// поэтому на текущее устройство вешается отдельный листенер.
@MainActor
final class OutputDeviceMonitor {
    /// Сменилось само устройство.
    var onChange: (() -> Void)?
    /// Сменился тип выхода (в том числе вместе с устройством).
    var onKindChange: ((OutputKind) -> Void)?

    private(set) var kind: OutputKind = .speakers

    private var token: PropertyListenerToken?
    private var dataSourceToken: PropertyListenerToken?
    private var watchedDevice: AudioObject?

    private static let log = Logger(subsystem: "com.local.roommix", category: "OutputDeviceMonitor")

    func start() throws {
        guard token == nil else { return }
        token = try AudioObject.system.addListener(kAudioHardwarePropertyDefaultOutputDevice, queue: .main) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.onChange?()
                self.refreshKind()
            }
        }
        refreshKind()
    }

    func stop() {
        token?.invalidate()
        token = nil
        dataSourceToken?.invalidate()
        dataSourceToken = nil
        watchedDevice = nil
    }

    /// Текущий выход: объект - для движка, UID - для main sub-device aggregate'а.
    static func currentOutput() throws -> (device: AudioObject, uid: String) {
        let device = try AudioObject.defaultOutputDevice()
        return (device, try device.deviceUID())
    }

    // MARK: - Private

    private func refreshKind() {
        let newKind: OutputKind
        do {
            let device = try AudioObject.defaultOutputDevice()
            watchDataSource(of: device)
            newKind = OutputKind.classify(transport: try device.transportType(), dataSource: try device.outputDataSource())
        } catch {
            Self.log.error("output kind: \(String(describing: error), privacy: .public)")
            newKind = .speakers
        }
        guard newKind != kind else { return }
        kind = newKind
        onKindChange?(newKind)
    }

    private func watchDataSource(of device: AudioObject) {
        guard device != watchedDevice else { return }
        dataSourceToken?.invalidate()
        dataSourceToken = nil
        watchedDevice = device
        guard device.hasProperty(kAudioDevicePropertyDataSource, scope: kAudioObjectPropertyScopeOutput) else { return }
        do {
            dataSourceToken = try device.addListener(
                kAudioDevicePropertyDataSource, scope: kAudioObjectPropertyScopeOutput, queue: .main
            ) { [weak self] in
                MainActor.assumeIsolated { self?.refreshKind() }
            }
        } catch {
            Self.log.error("data source listener: \(String(describing: error), privacy: .public)")
        }
    }
}
