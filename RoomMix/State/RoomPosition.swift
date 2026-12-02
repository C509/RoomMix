import CoreGraphics
import Foundation

/// Положение источника в комнате, метры. Система AVAudio3D: слушатель в начале координат,
/// смотрит в −Z; +X - вправо, +Y - вверх.
struct RoomPosition: Equatable, Codable, Sendable {
    var x: Float
    var y: Float
    var z: Float

    static let front = RoomPosition(x: 0, y: 0, z: -RoomGeometry.defaultDistance)

    /// Расстояние в горизонтальной плоскости (то, что видно на виде сверху).
    var horizontalDistance: Float { (x * x + z * z).squareRoot() }

    /// Полное расстояние до слушателя (с высотой) - для акустики.
    var distance: Float { (x * x + y * y + z * z).squareRoot() }
}

/// Геометрия вида сверху: метры <-> точки канваса. Не акустика - только раскладка UI.
///
/// Радиус на канвасе логарифмический: кольца 1/2/4/8 м идут через равные промежутки,
/// поэтому и "рядом с головой", и "в другом конце зала" одинаково удобно двигать.
enum RoomGeometry {
    static let minDistance: Float = 0.5
    static let maxDistance: Float = 8
    static let defaultDistance: Float = 2
    static let minHeight: Float = -2
    static let maxHeight: Float = 2
    static let heightStep: Float = 0.25
    static let rings: [Float] = [1, 2, 4, 8]

    /// Октав между `minDistance` и `maxDistance` (0.5 -> 8 м = 4).
    private static let octaves = log2(maxDistance / minDistance)

    /// Радиус на канвасе (0...outer) для горизонтального расстояния в метрах.
    static func radius(forDistance distance: Float, outer: CGFloat) -> CGFloat {
        let clamped = min(max(distance, minDistance), maxDistance)
        return outer * CGFloat(log2(clamped / minDistance) / octaves)
    }

    /// Обратное к `radius(forDistance:outer:)`.
    static func distance(forRadius radius: CGFloat, outer: CGFloat) -> Float {
        guard outer > 0 else { return minDistance }
        let t = Float(min(max(radius / outer, 0), 1))
        return minDistance * exp2(t * octaves)
    }

    /// Смещение от центра канваса (вниз - положительный y) для позиции источника.
    static func offset(for position: RoomPosition, outer: CGFloat) -> CGSize {
        let distance = position.horizontalDistance
        let r = radius(forDistance: distance, outer: outer)
        guard distance > 0 else { return CGSize(width: 0, height: -r) }
        return CGSize(width: r * CGFloat(position.x / distance), height: r * CGFloat(position.z / distance))
    }

    /// Позиция по смещению от центра канваса. Высота сохраняется; в самом центре направление - вперёд.
    static func position(forOffset offset: CGSize, outer: CGFloat, height: Float) -> RoomPosition {
        let length = (offset.width * offset.width + offset.height * offset.height).squareRoot()
        let distance = Self.distance(forRadius: length, outer: outer)
        guard length > 0 else { return RoomPosition(x: 0, y: height, z: -distance) }
        return RoomPosition(
            x: distance * Float(offset.width / length),
            y: clampHeight(height),
            z: distance * Float(offset.height / length)
        )
    }

    static func clampHeight(_ height: Float) -> Float {
        min(max(height, minHeight), maxHeight)
    }

    /// Шаг колеса: высота квантуется сеткой `heightStep`.
    static func height(_ height: Float, steppedBy steps: Int) -> Float {
        let base = (height / heightStep).rounded()
        return clampHeight((base + Float(steps)) * heightStep)
    }

    /// Начальная позиция n-го источника в комнате: 2 м, азимуты −30°, +30°, −60°, +60°, ...
    /// (по часовой от "вперёд"), чтобы иконки не слипались. После ±150° - сзади, затем по кругу.
    static func initialPosition(index: Int) -> RoomPosition {
        let pairs = [30, 60, 90, 120, 150]
        let slot = index % (pairs.count * 2 + 1)
        let azimuthDegrees: Float = slot == pairs.count * 2
            ? 180
            : Float(pairs[slot / 2]) * (slot.isMultiple(of: 2) ? -1 : 1)
        let azimuth = azimuthDegrees * .pi / 180
        return RoomPosition(x: defaultDistance * sin(azimuth), y: 0, z: -defaultDistance * cos(azimuth))
    }
}
