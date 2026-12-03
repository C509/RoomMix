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
/// - `room`: `-> AVAudioUnitEQ (LPF) -> Dynamics Processor -> AVAudioMixerNode [моно] -> AVAudioEnvironmentNode -> mainMixerNode`.
///   Частота LPF и `reverbBlend` следуют за расстоянием (`AcousticsModel`), компрессор включён
///   только у "Фона" (иначе `bypass`) - ноды не переподключаются на работающем движке.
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
    /// IO-буфер (кадры), который просим у HAL для выхода и aggregate'ов на проводном / встроенном выходе:
    /// 256 @48 кГц = 5,3 мс.
    nonisolated static let preferredBufferFrames: UInt32 = 256
    /// То же для Bluetooth: с 256 кадрами HAL фиксировал `safety_violation` и overload 10-35 раз в минуту
    /// (лог coreaudiod 01.12) - гличи. Задержка AirPods и так ~160 мс, +5 мс буфера незаметны.
    nonisolated static let bluetoothBufferFrames: UInt32 = 512

    /// IO-буфер для устройства с данным `kAudioDevicePropertyTransportType` (`nil` - неизвестен).
    nonisolated static func preferredBufferFrames(transport: UInt32?) -> UInt32 {
        switch transport {
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE: bluetoothBufferFrames
        default: preferredBufferFrames
        }
    }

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
        let compressor: AVAudioUnitEffect
        let point: AVAudioMixerNode
        var mode: SourceMode
        /// Расстояние до слушателя (3D), м - для LPF и reverbBlend.
        var distance: Float = RoomGeometry.defaultDistance
        var barrier: AcousticsModel.Barrier = .none
        /// Вход Environment, занятый `point`, пока источник в комнате.
        var environmentBus: AVAudioNodeBus?
    }

    private let engine = AVAudioEngine()
    /// Создаётся при первом источнике в комнате и дальше живёт с движком.
    private var environment: AVAudioEnvironmentNode?
    private var sources: [String: Source] = [:]
    /// Помещение (сглаженное `RoomAcousticsSmoother`): уровень и фильтр reverb, r_c для `reverbBlend`.
    private(set) var acoustics: RoomAcoustics = .default
    /// Кэш `acoustics.criticalDistance` - `applyDistance` зовётся на каждом тике сглаживания позиций.
    private var criticalDistance: Float = RoomAcoustics.default.criticalDistance
    /// Заводской reverb (длина хвоста). Меняется только скачком - под провалом gain у вызывающего.
    private(set) var reverbCharacter: ReverbCharacter = .nearest(to: .default, current: nil)
    /// Усиление high-shelf хвоста, дБ. Как и пресет - только скачком.
    private(set) var reverbShelfGain: Float = RoomAcoustics.default.reverbHighShelfGain
    private var device: AudioObject?
    /// IO-буфер, выбранный для текущего выхода; его же просят aggregate'ы (общий ритм писателя и читателя).
    private(set) var ioBufferFrames: UInt32 = SpatialEngine.preferredBufferFrames
    private var configObserver: (any NSObjectProtocol)?
    /// Ориентация головы слушателя (сцена "к экрану" без entitlement'а). Хранится, чтобы применить
    /// и к Environment, созданному позже.
    private var listenerOrientation = AVAudio3DAngularOrientation(yaw: 0, pitch: 0, roll: 0)
    /// Head tracking силами AVAudioEngine (только с entitlement `coremotion.head-pose`).
    private var systemHeadTracking = false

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
        guard let device else { return Int(ioBufferFrames) }
        return Int(attempt("buffer frame size", log: Self.log) { try device.bufferFrameSize() } ?? ioBufferFrames)
    }

    var debugInfo: DebugInfo {
        DebugInfo(
            deviceLatency: engine.outputNode.presentationLatency,
            bufferFrames: readerBlockFrames,
            sampleRate: engine.outputNode.outputFormat(forBus: 0).sampleRate
        )
    }

    /// Привязать выход движка к устройству. При смене - короткая остановка и перезапуск.
    /// `force` - то же устройство, но сменился формат (частота): переподключить выход заново.
    func setOutputDevice(_ newDevice: AudioObject, force: Bool = false) throws {
        guard force || newDevice != device else { return }
        let wasRunning = engine.isRunning
        if wasRunning { engine.stop() }
        device = newDevice
        resetEnvironmentIfIdle()
        let transport = attempt("output transport", log: Self.log) { try newDevice.transportType() }
        ioBufferFrames = Self.preferredBufferFrames(transport: transport)
        Self.log.notice("output device \(newDevice.id), buffer \(self.ioBufferFrames) frames")
        try engine.outputNode.withAUAudioUnit { unit throws(any Error) in try unit.setDeviceID(newDevice.id) }
        do {
            try newDevice.setBufferFrameSize(preferred: ioBufferFrames)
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
        let compressor = try Self.makeCompressor()
        let point = AVAudioMixerNode()
        for item in [node, mixer, lowPass, compressor, point] as [AVAudioNode] { engine.attach(item) }
        sources[id] = Source(
            stream: stream, node: node, format: format, mixer: mixer, lowPass: lowPass, compressor: compressor,
            point: point, mode: .mixer, environmentBus: nil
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

    /// Положение источника в комнате (метры, AVAudio3D). Сглаживание - на стороне вызывающего:
    /// LPF и reverbBlend считаются от той же сглаженной позиции и тоже меняются плавно.
    func setPosition(id: String, _ position: RoomPosition) {
        guard var source = sources[id] else { return }
        source.point.position = AVAudio3DPoint(x: position.x, y: position.y, z: position.z)
        source.distance = position.distance
        sources[id] = source
        applyDistance(source)
    }

    /// Помещение, плавная часть: уровень reverb, r_c -> `reverbBlend` всех источников.
    /// Вызывается на каждом тике `RoomAcousticsSmoother` - шаги маленькие, без провала gain.
    func setRoomAcoustics(_ acoustics: RoomAcoustics) {
        guard acoustics != self.acoustics else { return }
        self.acoustics = acoustics
        criticalDistance = acoustics.criticalDistance
        if let environment { applyRoomLevels(environment) }
        for source in sources.values { applyDistance(source) }
    }

    /// Заводской пресет reverb (длина и характер хвоста). Скачок - вызывающий глушит комнату (`dipRoom`).
    /// Полка хвоста (`shelfGain`, дБ) - тоже только здесь: фильтр reverb меняется без сглаживания.
    func setReverbCharacter(_ character: ReverbCharacter, shelfGain: Float) {
        if character != reverbCharacter {
            reverbCharacter = character
            reverbShelfGain = shelfGain
            if let environment { configureReverb(environment) }
        } else if shelfGain != reverbShelfGain {
            reverbShelfGain = shelfGain
            environment?.reverbParameters.filterParameters.gain = shelfGain
        }
    }

    /// Ориентация слушателя, градусы AVAudio3D. Сглаживание - на стороне вызывающего (`HeadTracker`).
    func setListenerOrientation(_ orientation: AVAudio3DAngularOrientation) {
        listenerOrientation = orientation
        environment?.listenerAngularOrientation = orientation
    }

    /// `isListenerHeadTrackingEnabled`: AVAudioEngine сам поворачивает слушателя по датчикам наушников.
    /// Без entitlement'а `com.apple.developer.coremotion.head-pose` не включать.
    func setSystemHeadTracking(_ enabled: Bool) {
        systemHeadTracking = enabled
        environment?.isListenerHeadTrackingEnabled = enabled
    }

    /// "Фон": мягкий компрессор на ветке комнаты. Щелчок от включения убирает вызывающий (gain -> 0).
    func setBackground(id: String, _ isBackground: Bool) {
        sources[id]?.compressor.bypass = !isBackground
    }

    /// Препятствие между источником и слушателем (obstruction / occlusion).
    func setBarrier(id: String, _ barrier: AcousticsModel.Barrier) {
        guard var source = sources[id] else { return }
        source.barrier = barrier
        sources[id] = source
        let filtering = AcousticsModel.filtering(for: barrier)
        source.point.obstruction = filtering.obstruction
        source.point.occlusion = filtering.occlusion
    }

    /// Отсоединить источник. После возврата render-блок ноды больше не вызывается,
    /// но память `SourceStream` владелец всё равно отпускает с задержкой (страховка).
    func detach(id: String) {
        guard let source = sources.removeValue(forKey: id) else { return }
        for item in [source.node, source.mixer, source.lowPass, source.compressor, source.point] as [AVAudioNode] {
            engine.detach(item)
        }
        if sources.isEmpty, engine.isRunning { engine.stop() }
    }

    func stop() {
        for id in Array(sources.keys) { detach(id: id) }
        engine.stop()
    }

    // MARK: - Private

    /// После смены устройства старый `AVAudioEnvironmentNode` перестаёт опрашивать новые входы
    /// (колонки -> AirPods: ветка комнаты молчит, overflow растёт; лог 01.12). Пока в комнате никого нет,
    /// выбрасываем его - следующий источник комнаты создаст свежий на правильной частоте.
    /// Не `private` - покрыто `SpatialEngineRoomTests.roomWorksAfterEnvironmentReset`.
    func resetEnvironmentIfIdle() {
        guard let environment, !sources.values.contains(where: { $0.environmentBus != nil }) else { return }
        engine.detach(environment)
        self.environment = nil
        Self.log.notice("environment node reset")
    }

    private static func makeLowPass() -> AVAudioUnitEQ {
        let eq = AVAudioUnitEQ(numberOfBands: 1)
        let band = eq.bands[0]
        band.filterType = .lowPass
        band.frequency = AcousticsModel.lowPassCutoff(distance: RoomGeometry.defaultDistance)
        band.bypass = false
        return eq
    }

    /// Dynamics Processor "Фона". Ratio у него нет: ~3:1 задаём через headroom (`AcousticsModel`).
    private static func makeCompressor() throws -> AVAudioUnitEffect {
        let description = AudioComponentDescription(
            componentType: kAudioUnitType_Effect,
            componentSubType: kAudioUnitSubType_DynamicsProcessor,
            componentManufacturer: kAudioUnitManufacturer_Apple,
            componentFlags: 0,
            componentFlagsMask: 0
        )
        let unit = AVAudioUnitEffect(audioComponentDescription: description)
        let threshold = AcousticsModel.backgroundCompressorThresholdDB
        let values: [(AudioUnitParameterID, Float)] = [
            (kDynamicsProcessorParam_Threshold, threshold),
            (kDynamicsProcessorParam_HeadRoom, AcousticsModel.compressorHeadroom(
                thresholdDB: threshold, ratio: AcousticsModel.backgroundCompressorRatio
            )),
            (kDynamicsProcessorParam_ExpansionRatio, 1), // экспандер выключен
            (kDynamicsProcessorParam_AttackTime, AcousticsModel.backgroundCompressorAttack),
            (kDynamicsProcessorParam_ReleaseTime, AcousticsModel.backgroundCompressorRelease),
            (kDynamicsProcessorParam_OverallGain, 0),
        ]
        try unit.withAUAudioUnit { au throws(EngineError) in
            for (address, value) in values {
                guard let parameter = au.parameterTree?.parameter(withAddress: AUParameterAddress(address)) else {
                    throw EngineError.missingParameter(address)
                }
                parameter.value = value
            }
        }
        unit.bypass = true
        return unit
    }

    /// Заводской пресет + фильтр хвоста (тип и частота - один раз, дальше меняется только gain) + уровни.
    private func configureReverb(_ environment: AVAudioEnvironmentNode) {
        let reverb = environment.reverbParameters
        reverb.loadFactoryReverbPreset(reverbCharacter.factoryPreset)
        let filter = reverb.filterParameters
        filter.filterType = .highShelf
        filter.frequency = AcousticsModel.reverbShelfFrequency
        filter.bypass = false
        filter.gain = reverbShelfGain
        reverb.enable = true
        applyRoomLevels(environment)
    }

    /// То, что меняется плавно (AUSpatialMixer сам сглаживает уровень reverb). Фильтр хвоста сюда нельзя.
    private func applyRoomLevels(_ environment: AVAudioEnvironmentNode) {
        environment.reverbParameters.level = acoustics.reverbLevel
    }

    /// LPF и reverbBlend по расстоянию и критическому расстоянию текущего помещения.
    private func applyDistance(_ source: Source) {
        source.lowPass.bands[0].frequency = AcousticsModel.lowPassCutoff(distance: source.distance)
        source.point.reverbBlend = AcousticsModel.reverbBlend(
            distance: source.distance, criticalDistance: criticalDistance
        )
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
            try engine.connectNode(source.compressor, to: source.point, format: source.format)
            try engine.connectNode(source.lowPass, to: source.compressor, format: source.format)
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
            // 3D-свойства применяются к соединению с Environment - выставляем после подключения.
            applyDistance(source)
            setBarrier(id: id, source.barrier)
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
        node.listenerAngularOrientation = listenerOrientation
        node.isListenerHeadTrackingEnabled = systemHeadTracking
        // Закон обратных расстояний: −6 дБ на удвоение от 1 м, дальше 15 м не затухает (SPEC §2.3).
        let attenuation = node.distanceAttenuationParameters
        attenuation.distanceAttenuationModel = .inverse
        attenuation.referenceDistance = AcousticsModel.referenceDistance
        attenuation.maximumDistance = AcousticsModel.maximumDistance
        attenuation.rolloffFactor = 1
        configureReverb(node)
        engine.attach(node)
        try engine.connectNode(node, to: engine.mainMixerNode, format: format)
        environment = node
        return node
    }

    private func startIfNeeded() throws {
        guard !engine.isRunning else { return }
        engine.prepare()
        try engine.start()
        Self.log.notice("engine started, \(self.sources.count) sources")
        onReaderBlockSizeChange?(readerBlockFrames)
    }

    /// `mainMixerNode` -> выход в текущем формате устройства.
    private func reconnectOutput() throws {
        let hardware = engine.outputNode.outputFormat(forBus: 0)
        try engine.connectNode(engine.mainMixerNode, to: engine.outputNode, format: hardware.sampleRate > 0 ? hardware : nil)
    }

    /// Движок сам останавливается при смене конфигурации устройства (частота, каналы, буфер).
    private func configurationChanged() {
        Self.log.notice("configuration change, sources: \(self.sources.count)")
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
        case missingParameter(AudioUnitParameterID)

        var description: String {
            switch self {
            case .unsupportedFormat(let rate): "unsupported source format @\(rate) Hz"
            case .missingParameter(let id): "audio unit parameter \(id) not found"
            }
        }
    }

    isolated deinit {
        if let configObserver { NotificationCenter.default.removeObserver(configObserver) }
        engine.stop()
    }
}
