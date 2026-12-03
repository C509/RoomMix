import Foundation

/// Помещение комнаты: два ползунка 0…1. Вся физика - в `AcousticsModel`, здесь только вызовы.
struct RoomAcoustics: Equatable, Codable, Sendable {
    /// «Размер»: объём V = 20·250^s м³.
    var size: Float
    /// «Эхо»: поглощение стен ᾱ = 0.9·(0.05/0.9)^e (0 - ватно, 1 - гулко).
    var echo: Float

    init(size: Float, echo: Float) {
        self.size = Self.unit(size)
        self.echo = Self.unit(echo)
    }

    /// Значения вне 0…1 и не-числа из файла не ломают модель.
    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let fallback = RoomPreset.default.acoustics
        let size = (try? c.decodeIfPresent(Float.self, forKey: .size)).flatMap { $0 } ?? fallback.size
        let echo = (try? c.decodeIfPresent(Float.self, forKey: .echo)).flatMap { $0 } ?? fallback.echo
        self.init(size: size.isFinite ? size : fallback.size, echo: echo.isFinite ? echo : fallback.echo)
    }

    static var `default`: RoomAcoustics { RoomPreset.default.acoustics }

    var volume: Float { AcousticsModel.volume(size: size) }
    var absorption: Float { AcousticsModel.absorption(echo: echo) }
    var surfaceArea: Float { AcousticsModel.surfaceArea(volume: volume) }
    var rt60: Float { AcousticsModel.rt60Eyring(volume: volume, surface: surfaceArea, absorption: absorption) }
    var criticalDistance: Float { AcousticsModel.criticalDistance(volume: volume, rt60: rt60) }
    var reverbLevel: Float { AcousticsModel.reverbLevel(rt60: rt60) }
    var reverbHighShelfGain: Float { AcousticsModel.reverbHighShelfGain(absorption: absorption) }

    private static func unit(_ value: Float) -> Float { min(max(value, 0), 1) }
}

/// Подписи характеристик под ползунками (боковая панель окна).
extension RoomAcoustics {
    /// "≈ 300 м³".
    var volumeText: String { "≈ \(Self.volumeLabel(volume)) м³" }
    /// "0,9 с".
    var rt60Text: String { Self.decimal(rt60) + " с" }
    /// Критическое расстояние: "до 1,0 м".
    var directSoundText: String { "до " + Self.decimal(criticalDistance) + " м" }

    private static func decimal(_ value: Float) -> String {
        value.formatted(.number.precision(.fractionLength(1)).locale(RoomGeometry.labelLocale))
    }

    /// 30, 300, 5000 - без лишней точности.
    static func volumeLabel(_ volume: Float) -> String {
        let step: Float = volume < 100 ? 1 : (volume < 1_000 ? 10 : 100)
        return String(Int((volume / step).rounded() * step))
    }
}
