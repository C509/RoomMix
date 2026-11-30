import AVFAudio
import CoreAudio
import os

/// Один `AVAudioEngine` на приложение: на каждый источник `AVAudioSourceNode` -> `AVAudioMixerNode` -> `mainMixerNode`.
///
/// Выход движка явно привязан к тому же устройству, что и main sub-device aggregate'ов:
/// писатель и читатель колец идут от одного клока, ресемплинг не нужен.
/// Движок работает, только пока есть хотя бы один источник.
@MainActor
final class SpatialEngine {
    /// IO-буфер (кадры), который просим у HAL для выхода и aggregate'ов: 256 @48 кГц = 5,3 мс.
    nonisolated static let preferredBufferFrames: UInt32 = 256

    struct DebugInfo: Equatable {
        var deviceLatency: Double
        var bufferFrames: Int
        var sampleRate: Double
    }

    private struct Source {
        let stream: SourceStream
        let node: AVAudioSourceNode
        let mixer: AVAudioMixerNode
    }

    private let engine = AVAudioEngine()
    private var sources: [String: Source] = [:]
    private var device: AudioObject?
    private var configObserver: (any NSObjectProtocol)?

    /// Вызывается после перезапуска движка с новым размером блока читателя (кадры).
    var onReaderBlockSizeChange: ((Int) -> Void)?

    private static let log = Logger(subsystem: "com.local.roommix", category: "SpatialEngine")

    init() {
        configObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.configurationChanged() }
        }
    }

    /// Размер блока, которым движок читает кольца (IO-буфер выхода в нашем процессе).
    var readerBlockFrames: Int {
        guard let device else { return Int(Self.preferredBufferFrames) }
        return Int((try? device.bufferFrameSize()) ?? Self.preferredBufferFrames)
    }

    var debugInfo: DebugInfo {
        DebugInfo(
            deviceLatency: engine.outputNode.presentationLatency,
            bufferFrames: readerBlockFrames,
            sampleRate: engine.outputNode.outputFormat(forBus: 0).sampleRate
        )
    }

    /// Привязать выход движка к устройству. При смене - короткая остановка и перезапуск.
    func setOutputDevice(_ newDevice: AudioObject) throws {
        guard newDevice != device else { return }
        let wasRunning = engine.isRunning
        if wasRunning { engine.stop() }
        device = newDevice
        try engine.outputNode.withAUAudioUnit { unit throws(any Error) in try unit.setDeviceID(newDevice.id) }
        do {
            try newDevice.setBufferFrameSize(preferred: Self.preferredBufferFrames)
        } catch {
            // Не критично: работаем на размере по умолчанию, задержка будет видна в Debug.
            Self.log.error("buffer size: \(String(describing: error), privacy: .public)")
        }
        try reconnectOutput()
        if wasRunning || !sources.isEmpty { try startIfNeeded() }
    }

    /// Подключить источник. Нода начинает читать кольцо сразу; до накопления запаса отдаёт тишину.
    func attach(id: String, stream: SourceStream) throws {
        detach(id: id)
        guard let format = SourceNodeFactory.format(sampleRate: stream.sampleRate) else {
            throw EngineError.unsupportedFormat(stream.sampleRate)
        }
        let node = SourceNodeFactory.makeNode(for: stream, format: format)
        let mixer = AVAudioMixerNode()
        engine.attach(node)
        engine.attach(mixer)
        sources[id] = Source(stream: stream, node: node, mixer: mixer)
        do {
            try engine.connectNode(node, to: mixer, format: format)
            try engine.connectNode(mixer, to: engine.mainMixerNode, format: format)
            try startIfNeeded()
        } catch {
            detach(id: id)
            throw error
        }
    }

    /// Отсоединить источник. После возврата render-блок ноды больше не вызывается,
    /// но память `SourceStream` владелец всё равно отпускает с задержкой (страховка).
    func detach(id: String) {
        guard let source = sources.removeValue(forKey: id) else { return }
        engine.detach(source.node)
        engine.detach(source.mixer)
        if sources.isEmpty, engine.isRunning { engine.stop() }
    }

    func stop() {
        for id in Array(sources.keys) { detach(id: id) }
        engine.stop()
    }

    // MARK: - Private

    private func startIfNeeded() throws {
        guard !engine.isRunning else { return }
        engine.prepare()
        try engine.start()
        onReaderBlockSizeChange?(readerBlockFrames)
    }

    /// `mainMixerNode` -> выход в текущем формате устройства.
    private func reconnectOutput() throws {
        let hardware = engine.outputNode.outputFormat(forBus: 0)
        try engine.connectNode(engine.mainMixerNode, to: engine.outputNode, format: hardware.sampleRate > 0 ? hardware : nil)
    }

    /// Движок сам останавливается при смене конфигурации устройства (частота, каналы, буфер).
    private func configurationChanged() {
        Self.log.info("configuration change, sources: \(self.sources.count)")
        guard !sources.isEmpty else { return }
        do {
            try reconnectOutput()
            try startIfNeeded()
        } catch {
            Self.log.error("restart: \(String(describing: error), privacy: .public)")
        }
    }

    enum EngineError: Error, CustomStringConvertible {
        case unsupportedFormat(Double)

        var description: String {
            switch self {
            case .unsupportedFormat(let rate): "unsupported source format @\(rate) Hz"
            }
        }
    }

    isolated deinit {
        if let configObserver { NotificationCenter.default.removeObserver(configObserver) }
        engine.stop()
    }
}
