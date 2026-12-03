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

    // MARK: - Подписи колец

    /// Углы (экранные: 0 - вправо, по часовой), где может стоять подпись кольца - по порядку предпочтения:
    /// диагонали, где иконки встречаются реже всего (вверху справа, вверху слева, внизу справа, внизу слева).
    static let ringLabelAngles: [CGFloat] = [-45, -135, 45, 135].map { $0 * .pi / 180 }

    /// Центр подписи кольца радиуса `ringRadius`: подпись стоит на самом кольце, на первой диагонали,
    /// где её прямоугольник не задевает ни одну иконку (круг `iconRadius` вокруг каждого центра).
    /// `nil` - все диагонали закрыты, подпись прячется.
    static func ringLabelCenter(
        ringRadius: CGFloat, center: CGPoint, labelSize: CGSize, icons: [CGPoint], iconRadius: CGFloat
    ) -> CGPoint? {
        for angle in ringLabelAngles {
            let point = CGPoint(x: center.x + ringRadius * cos(angle), y: center.y + ringRadius * sin(angle))
            let rect = CGRect(
                x: point.x - labelSize.width / 2, y: point.y - labelSize.height / 2,
                width: labelSize.width, height: labelSize.height
            )
            if !icons.contains(where: { circle($0, radius: iconRadius, intersects: rect) }) { return point }
        }
        return nil
    }

    private static func circle(_ c: CGPoint, radius: CGFloat, intersects rect: CGRect) -> Bool {
        let nearest = CGPoint(x: min(max(c.x, rect.minX), rect.maxX), y: min(max(c.y, rect.minY), rect.maxY))
        let dx = c.x - nearest.x, dy = c.y - nearest.y
        return dx * dx + dy * dy < radius * radius
    }

    // MARK: - Подписи

    /// Числа в подписях - по-русски, с запятой (интерфейс только русский).
    static let labelLocale = Locale(identifier: "ru_RU")

    /// Азимут на виде сверху, градусы по часовой от "вперёд": −180…180, плюс - справа.
    static func azimuthDegrees(of position: RoomPosition) -> Float {
        atan2(position.x, -position.z) * 180 / .pi
    }

    /// "2,0 м" - горизонтальное расстояние.
    static func distanceLabel(_ position: RoomPosition) -> String {
        String(format: "%.1f м", locale: labelLocale, position.horizontalDistance)
    }

    /// "прямо", "30° справа", "45° слева", "сзади" - шаг 5°.
    static func directionLabel(_ position: RoomPosition) -> String {
        guard position.horizontalDistance > 0 else { return "прямо" }
        let degrees = (azimuthDegrees(of: position) / 5).rounded() * 5
        switch abs(degrees) {
        case 0: return "прямо"
        case 180: return "сзади"
        default: return "\(Int(abs(degrees)))° \(degrees > 0 ? "справа" : "слева")"
        }
    }

    /// "на уровне ушей", "+0,25 м", "−1,5 м".
    static func heightLabel(_ height: Float) -> String {
        guard height != 0 else { return "на уровне ушей" }
        // Не `%g`: с русской локалью он теряет ведущий ноль ("+,25").
        let magnitude = abs(height).formatted(.number.precision(.fractionLength(0...2)).locale(labelLocale))
        return "\(height > 0 ? "+" : "-")\(magnitude) м"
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
