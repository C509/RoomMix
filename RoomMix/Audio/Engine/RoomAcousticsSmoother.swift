import Foundation

/// Сглаживает ползунки помещения перед движком: уровень reverb и `reverbBlend` источников
/// пересчитываются из сглаженных (size, echo) на каждом тике, поэтому перетаскивание звучит плавно.
///
/// One-pole к цели с τ = 50 мс, шаг 120 Гц. Таймер работает, только пока есть расхождение.
/// Большие скачки (пресет, сцена) идут через `jump` - их вызывающий делает под провалом gain.
@MainActor
final class RoomAcousticsSmoother {
    nonisolated static let tickInterval: TimeInterval = 1.0 / 120
    nonisolated static let timeConstant: TimeInterval = 0.050
    /// Ближе этого (доля хода ползунка) - считаем, что дошли.
    nonisolated static let epsilon: Float = 0.0005

    private(set) var current: RoomAcoustics
    private var target: RoomAcoustics
    private var timer: Timer?
    private let apply: (RoomAcoustics) -> Void

    init(initial: RoomAcoustics, apply: @escaping (RoomAcoustics) -> Void) {
        current = initial
        target = initial
        self.apply = apply
    }

    /// Мгновенно (звук в этот момент заглушен вызывающим).
    func jump(to acoustics: RoomAcoustics) {
        timer?.invalidate()
        timer = nil
        current = acoustics
        target = acoustics
        apply(acoustics)
    }

    func move(to acoustics: RoomAcoustics) {
        target = acoustics
        guard current != target, timer == nil else { return }
        let timer = Timer(timeInterval: Self.tickInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    /// Чистая функция шага: используется таймером и тестами.
    nonisolated static func step(from: RoomAcoustics, to: RoomAcoustics, coefficient a: Float) -> RoomAcoustics {
        let next = RoomAcoustics(size: from.size + a * (to.size - from.size), echo: from.echo + a * (to.echo - from.echo))
        return abs(to.size - next.size) < epsilon && abs(to.echo - next.echo) < epsilon ? to : next
    }

    nonisolated static var coefficient: Float {
        Float(1 - exp(-tickInterval / timeConstant))
    }

    private func tick() {
        current = Self.step(from: current, to: target, coefficient: Self.coefficient)
        apply(current)
        if current == target {
            timer?.invalidate()
            timer = nil
        }
    }

    isolated deinit {
        timer?.invalidate()
    }
}
