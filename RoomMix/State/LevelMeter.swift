import Foundation

/// Индикатор уровня: пик в дБ с линейным спадом. Чистые функции, вызываются на main.
enum LevelMeter {
    static let floorDB: Float = -60
    static let decayDBPerSecond: Float = 24

    static func decibels(_ amplitude: Float) -> Float {
        guard amplitude > 0 else { return floorDB }
        return max(floorDB, 20 * log10(amplitude))
    }

    /// Новый пик держится сразу, иначе уровень падает на `decayDBPerSecond`.
    static func next(previousDB: Float, blockPeak: Float, elapsed: Float) -> Float {
        let decayed = max(floorDB, previousDB - decayDBPerSecond * max(0, elapsed))
        return max(decibels(blockPeak), decayed)
    }

    /// 0...1 для отрисовки: floorDB -> 0, 0 дБ и выше -> 1.
    static func normalized(_ db: Float) -> Float {
        min(1, max(0, (db - floorDB) / -floorDB))
    }
}
