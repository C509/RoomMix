import AVFAudio

/// Пресет помещения - стартовая точка для ползунков «Размер» / «Эхо».
/// Пары подобраны так, чтобы V и RT60 (Эйринг) совпадали с прежними пресетами (`AcousticsModelTests`).
enum RoomPreset: String, CaseIterable, Identifiable, Codable, Sendable {
    case smallRoom
    case livingRoom
    case cafe
    case hall
    case openSpace

    static let `default`: RoomPreset = .livingRoom
    /// Порядок в меню: открытое пространство первым (без отражений - «как без комнаты»), дальше по размеру.
    /// `allCases` остаётся по возрастанию критического расстояния (на этом стоят тесты).
    static let menuOrder: [RoomPreset] = [.openSpace, .smallRoom, .livingRoom, .cafe, .hall]

    var id: String { rawValue }

    var title: String {
        switch self {
        case .smallRoom: "Небольшая комната"
        case .livingRoom: "Гостиная"
        case .cafe: "Кафе"
        case .hall: "Зал"
        case .openSpace: "Открытое пространство"
        }
    }

    /// 30 м³ / 0,4 с; 60 / 0,5; 300 / 0,9; 5000 / 1,8; 5000 / 0,3.
    /// Открытое пространство раньше было 100 000 м³ - вне диапазона «Размера»: тот же RT60 на максимальном объёме.
    var acoustics: RoomAcoustics {
        switch self {
        case .smallRoom: RoomAcoustics(size: 0.073, echo: 0.543)
        case .livingRoom: RoomAcoustics(size: 0.199, echo: 0.55)
        case .cafe: RoomAcoustics(size: 0.49, echo: 0.626)
        case .hall: RoomAcoustics(size: 1, echo: 0.754)
        case .openSpace: RoomAcoustics(size: 1, echo: 0.221)
        }
    }

    /// Пресет, с которым совпадают ползунки (для подписи; иначе - «Своё»).
    init?(matching acoustics: RoomAcoustics) {
        let tolerance: Float = 0.005
        guard let preset = Self.allCases.first(where: {
            abs($0.acoustics.size - acoustics.size) <= tolerance && abs($0.acoustics.echo - acoustics.echo) <= tolerance
        }) else { return nil }
        self = preset
    }
}

/// Заводской reverb `AVAudioEnvironmentNode`, к которому привязывается помещение («корзина»).
/// Длину хвоста заводского пресета не изменить - она меняется только сменой корзины (скачком, под провалом gain).
enum ReverbCharacter: String, CaseIterable, Sendable {
    case outdoor
    case smallRoom
    case mediumRoom
    case largeRoom
    case mediumChamber
    case mediumHall3
    case mediumHall
    case largeHall

    /// RT60 - замер T30 offline-рендером (импульс в Environment, `reverbBlend` = 1, интеграл Шрёдера; 03.12, SDK 27.2,
    /// перепроверяется `SpatialEngineRoomTests.factoryReverbDecay`). У `outdoorGeneral` хвоста почти нет - условно 0,2 с.
    /// V - условный объём помещения, на которое похож пресет.
    var nominal: (volume: Float, rt60: Float) {
        switch self {
        case .outdoor: (5_000, 0.2)
        case .smallRoom: (30, 0.43)
        case .mediumRoom: (60, 0.72)
        case .largeRoom: (300, 0.84)
        case .mediumChamber: (600, 1.0)
        case .mediumHall3: (1_500, 1.66)
        case .mediumHall: (2_500, 1.93)
        case .largeHall: (5_000, 2.67)
        }
    }

    var factoryPreset: AVAudioUnitReverbPreset {
        switch self {
        case .outdoor: .outdoorGeneral
        case .smallRoom: .smallRoom
        case .mediumRoom: .mediumRoom
        case .largeRoom: .largeRoom
        case .mediumChamber: .mediumChamber
        case .mediumHall3: .mediumHall3
        case .mediumHall: .mediumHall
        case .largeHall: .largeHall
        }
    }

    /// Ближайшая корзина с гистерезисом (`AcousticsModel.nearestReverb`).
    static func nearest(to acoustics: RoomAcoustics, current: ReverbCharacter?) -> ReverbCharacter {
        let candidates = allCases.map { (id: $0, volume: $0.nominal.volume, rt60: $0.nominal.rt60) }
        return AcousticsModel.nearestReverb(
            volume: acoustics.volume, rt60: acoustics.rt60, candidates: candidates, current: current
        ) ?? .mediumRoom
    }
}
