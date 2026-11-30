import AVFAudio
import CoreAudio
import os

/// Режим источника: обычное стерео или точка в виртуальной комнате.
enum SourceMode: Sendable {
    case mixer
    case room
}

/// Один `AVAudioEngine` на приложение. На каждый источник `AVAudioSourceNode` и две ветки:
/// - `mixer`: `-> AVAudioMixerNode -> mainMixerNode` (стерео как есть);
/// - `room`: `-> AVAudioUnitEQ (LPF) -> AVAudioMixerNode [моно] -> AVAudioEnvironmentNode -> mainMixerNode`.
///   Даунмикс в моно делает mixer-нода (соединение с Environment объявлено моно): Environment
///   пространственно обрабатывает только моно-входы. 3D-свойства (`AVAudioMixing`) живут на этой же ноде.
///
/// Переключение ветки - мгновенное переподключение; щелчок убирает вызывающий (gain -> 0 на время).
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
        /// Держит память кольца, пока нода в графе; `nil` - только в тестах.
        let stream: SourceStream?
        let node: AVAudioSourceNode
        let format: AVAudioFormat
        let mixer: AVAudioMixerNode
        let lowPass: AVAudioUnitEQ
        let point: AVAudioMixerNode
        var mode: SourceMode
        /// Вход Environment, занятый `point`, пока источник в комнате.
        var environmentBus: AVAudioNodeBus?
    }

    /// Частота среза LPF на этапе 4: почти прозрачно. Зависимость от расстояния - этап 5 (`AcousticsModel`).
    nonisolated static let lowPassCutoff: Float = 18_000

    private let engine = AVAudioEngine()
    /// Создаётся при первом источнике в комнате и дальше живёт с движком.
    private var environment: AVAudioEnvironmentNode?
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

    /// Только для тестов: движок без устройства, рендер вызывается вручную (`renderOffline`).
    convenience init(offlineFormat: AVAudioFormat, maximumFrameCount: AVAudioFrameCount = 512) throws {
        self.init()
        try engine.enableManualRenderingMode(.offline, format: offlineFormat, maximumFrameCount: maximumFrameCount)
    }

    func renderOffline(_ frames: AVAudioFrameCount, to buffer: AVAudioPCMBuffer) throws -> AVAudioEngineManualRenderingStatus {
        try engine.renderOffline(frames, to: buffer)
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
    func attach(id: String, stream: SourceStream, mode: SourceMode, position: RoomPosition) throws {
        detach(id: id)
        guard let format = SourceNodeFactory.format(sampleRate: stream.sampleRate) else {
            throw EngineError.unsupportedFormat(stream.sampleRate)
        }
        let node = SourceNodeFactory.makeNode(for: stream, format: format)
        try attach(id: id, node: node, format: format, stream: stream, mode: mode, position: position)
    }

    /// Общая часть подключения; отдельно - чтобы тесты могли подать свою source-ноду без кольца.
    func attach(
        id: String, node: AVAudioSourceNode, format: AVAudioFormat, stream: SourceStream?,
        mode: SourceMode, position: RoomPosition
    ) throws {
        detach(id: id)
        let mixer = AVAudioMixerNode()
        let lowPass = Self.makeLowPass()
        let point = AVAudioMixerNode()
        for item in [node, mixer, lowPass, point] as [AVAudioNode] { engine.attach(item) }
        sources[id] = Source(
            stream: stream, node: node, format: format, mixer: mixer, lowPass: lowPass, point: point,
            mode: .mixer, environmentBus: nil
        )
        do {
            try engine.connectNode(mixer, to: engine.mainMixerNode, format: format)
            setPosition(id: id, position)
            try connectBranch(id: id, mode: mode)
            try startIfNeeded()
        } catch {
            detach(id: id)
            throw error
        }
    }

    /// Переключить ветку источника. Без защиты от щелчка - вызывающий глушит источник на время.
    func setMode(id: String, _ mode: SourceMode) throws {
        guard let source = sources[id], source.mode != mode else { return }
        try connectBranch(id: id, mode: mode)
    }

    /// Положение источника в комнате (метры, AVAudio3D). Сглаживание - на стороне вызывающего.
    func setPosition(id: String, _ position: RoomPosition) {
        sources[id]?.point.position = AVAudio3DPoint(x: position.x, y: position.y, z: position.z)
    }

    /// Отсоединить источник. После возврата render-блок ноды больше не вызывается,
    /// но память `SourceStream` владелец всё равно отпускает с задержкой (страховка).
    func detach(id: String) {
        guard let source = sources.removeValue(forKey: id) else { return }
        for item in [source.node, source.mixer, source.lowPass, source.point] as [AVAudioNode] { engine.detach(item) }
        if sources.isEmpty, engine.isRunning { engine.stop() }
    }

    func stop() {
        for id in Array(sources.keys) { detach(id: id) }
        engine.stop()
    }

    // MARK: - Private

    private static func makeLowPass() -> AVAudioUnitEQ {
        let eq = AVAudioUnitEQ(numberOfBands: 1)
        let band = eq.bands[0]
        band.filterType = .lowPass
        band.frequency = lowPassCutoff
        band.bypass = false
        return eq
    }

    /// Нода источника -> нужная ветка. Ветка комнаты занимает вход Environment, только пока активна.
    private func connectBranch(id: String, mode: SourceMode) throws {
        guard var source = sources[id] else { return }
        engine.disconnectNodeOutput(source.node)
        switch mode {
        case .mixer:
            if source.environmentBus != nil {
                engine.disconnectNodeOutput(source.point)
                source.environmentBus = nil
            }
            try engine.connectNode(source.node, to: source.mixer, format: source.format)
        case .room:
            // Порядок важен: Environment на работающем движке не опрашивает вход, если к нему
            // подключили ещё "пустую" ветку. Сначала собираем источник -> EQ -> point, и только
            // потом point -> Environment (проверено offline-рендером: иначе ветка молчит навсегда).
            try engine.connectNode(source.lowPass, to: source.point, format: source.format)
            try engine.connectNode(source.node, to: source.lowPass, format: source.format)
            if source.environmentBus == nil {
                guard let mono = AVAudioFormat(standardFormatWithSampleRate: source.format.sampleRate, channels: 1) else {
                    throw EngineError.unsupportedFormat(source.format.sampleRate)
                }
                let environment = try environmentNode(format: source.format)
                let bus = environment.nextAvailableInputBus
                try engine.connectNode(source.point, to: environment, fromBus: 0, toBus: bus, format: mono)
                source.point.renderingAlgorithm = .HRTFHQ
                source.point.sourceMode = .pointSource
                source.environmentBus = bus
            }
        }
        source.mode = mode
        sources[id] = source
    }

    /// Environment работает на частоте источников: с `format: nil` он выбрал бы 44,1 кГц
    /// и звук лишний раз ресемплировался бы туда и обратно.
    private func environmentNode(format: AVAudioFormat) throws -> AVAudioEnvironmentNode {
        if let environment {
            let current = environment.outputFormat(forBus: 0).sampleRate
            // Частота сменилась (новое устройство) - переподключаем, только пока в комнате никого нет.
            if current != format.sampleRate, !sources.values.contains(where: { $0.environmentBus != nil }) {
                try engine.connectNode(environment, to: engine.mainMixerNode, format: format)
            }
            return environment
        }
        let node = AVAudioEnvironmentNode()
        node.outputType = .headphones
        node.listenerPosition = AVAudio3DPoint(x: 0, y: 0, z: 0)
        // Закон обратных расстояний: −6 дБ на удвоение от 1 м, дальше 15 м не затухает (SPEC §2.3).
        let attenuation = node.distanceAttenuationParameters
        attenuation.distanceAttenuationModel = .inverse
        attenuation.referenceDistance = 1
        attenuation.maximumDistance = 15
        attenuation.rolloffFactor = 1
        engine.attach(node)
        try engine.connectNode(node, to: engine.mainMixerNode, format: format)
        environment = node
        return node
    }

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
