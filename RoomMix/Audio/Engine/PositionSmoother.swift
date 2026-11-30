import Foundation

/// Сглаживает позиции источников перед отдачей в `AVAudioEnvironmentNode`: перетаскивание мышью
/// идёт рывками (частота событий, прыжки при клампе), а скачок позиции в HRTF слышен как щелчок.
///
/// One-pole к цели с τ = 5 мс, шаг 120 Гц: ~99 % пути за 3 шага (~25 мс). Таймер работает,
/// только пока есть расхождение.
@MainActor
final class PositionSmoother {
    nonisolated static let tickInterval: TimeInterval = 1.0 / 120
    nonisolated static let timeConstant: TimeInterval = 0.005
    /// Ближе этого (м) - считаем, что дошли.
    nonisolated static let epsilon: Float = 0.001

    private var current: [String: RoomPosition] = [:]
    private var target: [String: RoomPosition] = [:]
    private var timer: Timer?
    private let apply: (String, RoomPosition) -> Void

    init(apply: @escaping (String, RoomPosition) -> Void) {
        self.apply = apply
    }

    /// Мгновенно поставить позицию (новый источник, смена режима - звук в этот момент заглушен).
    func jump(id: String, to position: RoomPosition) {
        current[id] = position
        target[id] = position
        apply(id, position)
    }

    func move(id: String, to position: RoomPosition) {
        guard current[id] != nil else { jump(id: id, to: position); return }
        target[id] = position
        startTimerIfNeeded()
    }

    func remove(id: String) {
        current[id] = nil
        target[id] = nil
    }

    /// Чистая функция шага: используется таймером и тестами.
    nonisolated static func step(from: RoomPosition, to: RoomPosition, coefficient a: Float) -> RoomPosition {
        let next = RoomPosition(
            x: from.x + a * (to.x - from.x),
            y: from.y + a * (to.y - from.y),
            z: from.z + a * (to.z - from.z)
        )
        let dx = to.x - next.x, dy = to.y - next.y, dz = to.z - next.z
        return (dx * dx + dy * dy + dz * dz).squareRoot() < epsilon ? to : next
    }

    nonisolated static var coefficient: Float {
        Float(1 - exp(-tickInterval / timeConstant))
    }

    // MARK: - Private

    private func startTimerIfNeeded() {
        guard timer == nil else { return }
        let timer = Timer(timeInterval: Self.tickInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func tick() {
        var moving = false
        let a = Self.coefficient
        for (id, goal) in target {
            guard let from = current[id], from != goal else { continue }
            let next = Self.step(from: from, to: goal, coefficient: a)
            current[id] = next
            apply(id, next)
            if next != goal { moving = true }
        }
        if !moving {
            timer?.invalidate()
            timer = nil
        }
    }

    isolated deinit {
        timer?.invalidate()
    }
}
