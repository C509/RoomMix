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
    /// У текущего устройства сменилась частота - aggregate'ы и движок надо пересоздать.
    var onFormatChange: (() -> Void)?
    /// Текущее устройство исчезло (`kAudioDevicePropertyDeviceIsAlive` = 0) - aggregate'ы на нём мертвы.
    var onDeviceDied: (() -> Void)?

    private(set) var kind: OutputKind = .speakers

    private var token: PropertyListenerToken?
    private var dataSourceToken: PropertyListenerToken?
    private var sampleRateToken: PropertyListenerToken?
    private var aliveToken: PropertyListenerToken?
    private var changedToken: PropertyListenerToken?
    private var stoppedToken: PropertyListenerToken?
    private var lastSampleRate: Float64?
    private var watchedDevice: AudioObject?

    private static let log = Logger(subsystem: "com.local.roommix", category: "OutputDeviceMonitor")

    func start() throws {
        guard token == nil else { return }
        token = try AudioObject.system.addListener(kAudioHardwarePropertyDefaultOutputDevice, queue: .main) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                Self.log.notice("default output changed")
                self.onChange?()
                self.refreshKind()
            }
        }
        refreshKind()
    }

    func stop() {
        token?.invalidate()
        token = nil
        unwatchDevice()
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
            watchDevice(device)
            newKind = OutputKind.classify(transport: try device.transportType(), dataSource: try device.outputDataSource())
        } catch {
            Self.log.error("output kind: \(String(describing: error), privacy: .public)")
            newKind = .speakers
        }
        guard newKind != kind else { return }
        kind = newKind
        onKindChange?(newKind)
    }

    private func unwatchDevice() {
        for token in [dataSourceToken, sampleRateToken, aliveToken, changedToken, stoppedToken] { token?.invalidate() }
        dataSourceToken = nil
        sampleRateToken = nil
        aliveToken = nil
        changedToken = nil
        stoppedToken = nil
        watchedDevice = nil
    }

    /// Листенеры текущего устройства: data source (разъём 3.5 мм), частота, "жив ли".
    private func watchDevice(_ device: AudioObject) {
        guard device != watchedDevice else { return }
        unwatchDevice()
        watchedDevice = device
        if device.hasProperty(kAudioDevicePropertyDataSource, scope: kAudioObjectPropertyScopeOutput) {
            dataSourceToken = listen(device, kAudioDevicePropertyDataSource, scope: kAudioObjectPropertyScopeOutput) {
                $0.refreshKind()
            }
        }
        lastSampleRate = attempt("sample rate", log: Self.log) { try device.nominalSampleRate() }
        sampleRateToken = listen(device, kAudioDevicePropertyNominalSampleRate) { monitor in
            let rate = attempt("sample rate", log: Self.log) { try device.nominalSampleRate() }
            guard rate != monitor.lastSampleRate else { return }
            Self.log.notice("output sample rate \(monitor.lastSampleRate ?? 0) -> \(rate ?? 0)")
            monitor.lastSampleRate = rate
            monitor.onFormatChange?()
        }
        // Пока только в лог: Bluetooth-устройство перестраивается при переключениях системного Spatial Audio
        // (раз в несколько секунд), и пересоздавать всё по каждому сигналу - прерывистый звук. Нужна статистика.
        changedToken = listen(device, kAudioDevicePropertyDeviceHasChanged) { _ in
            Self.log.notice("output device \(device.id) reports DeviceHasChanged")
        }
        // IO устройства остановлено системой - то же, что смерть устройства: aggregate'ы и движок заново.
        stoppedToken = listen(device, kAudioDevicePropertyIOStoppedAbnormally) { monitor in
            guard monitor.watchedDevice == device else { return }
            Self.log.notice("output device \(device.id) IO stopped abnormally")
            monitor.onFormatChange?()
        }
        aliveToken = listen(device, kAudioDevicePropertyDeviceIsAlive) { monitor in
            guard monitor.watchedDevice == device,
                  attempt("device alive", log: Self.log, { try device.isAlive() }) != true else { return }
            Self.log.notice("output device \(device.id) died")
            monitor.onDeviceDied?()
        }
    }

    private func listen(
        _ device: AudioObject,
        _ selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
        handler: @escaping @MainActor (OutputDeviceMonitor) -> Void
    ) -> PropertyListenerToken? {
        do {
            return try device.addListener(selector, scope: scope, queue: .main) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    handler(self)
                }
            }
        } catch {
            Self.log.error("listener \(fourCC(selector), privacy: .public): \(String(describing: error), privacy: .public)")
            return nil
        }
    }
}
