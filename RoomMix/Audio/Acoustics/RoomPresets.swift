import AVFAudio

/// Пресет помещения: объём и время реверберации (вход для `AcousticsModel`) + заводской reverb
/// `AVAudioEnvironmentNode`, который ближе всего по звучанию.
enum RoomPreset: String, CaseIterable, Identifiable, Codable, Sendable {
    case smallRoom
    case livingRoom
    case cafe
    case hall
    case openSpace

    static let `default`: RoomPreset = .livingRoom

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

    /// Объём, м³.
    var volume: Float {
        switch self {
        case .smallRoom: 30
        case .livingRoom: 60
        case .cafe: 300
        case .hall: 5_000
        // Условно: Сэбин для открытого места не определён; огромный V даёт огромный r_c -> почти сухо.
        case .openSpace: 100_000
        }
    }

    /// Время реверберации RT60, с.
    var rt60: Float {
        switch self {
        case .smallRoom: 0.4
        case .livingRoom: 0.5
        case .cafe: 0.9
        case .hall: 1.8
        case .openSpace: 0.3
        }
    }

    var criticalDistance: Float { AcousticsModel.criticalDistance(volume: volume, rt60: rt60) }

    var reverbPreset: AVAudioUnitReverbPreset {
        switch self {
        case .smallRoom: .smallRoom
        case .livingRoom: .mediumRoom
        case .cafe: .largeRoom
        case .hall: .largeHall
        case .openSpace: .outdoorGeneral
        }
    }

    /// Общий уровень reverb Environment, дБ (−40…40).
    var reverbLevel: Float {
        switch self {
        case .smallRoom, .livingRoom: -6
        case .cafe: -4
        case .hall: -2
        case .openSpace: -10
        }
    }
}
