import Foundation

/// Признак зависшего источника: движок перестал опрашивать source-ноду (бывает после переподключения
/// наушников), кольцо полное, и всё, что пишет IOProc, уходит в overflow.
///
/// Пересоздание одного канала не помогает: ломается `AVAudioEnvironmentNode`, а не канал
/// (лог 01.12: 200 пересозданий Safari подряд, ветка комнаты так и не ожила). Поэтому лечение -
/// пересборка движка целиком, а если и она не помогла - источник уходит в стерео.
enum SourceWatchdog {
    /// Как часто проверять, с.
    static let interval: TimeInterval = 0.5
    /// Доля кадров интервала, ушедших в overflow, после которой канал считается зависшим.
    /// В норме overflow - единичные блоки при рывках; у зависшего - почти 100 %.
    static let stalledFraction = 0.8
    /// После пересборки движка - пауза на запуск устройства и накопление колец, прежде чем судить снова.
    static let settleTime: TimeInterval = 2
    /// Сколько пересборок движка допускается за `recoveryWindow`, прежде чем сдаться.
    static let maxRebuilds = 2
    static let recoveryWindow: TimeInterval = 30

    enum Recovery: Equatable {
        /// Пересобрать движок: все aggregate'ы и ноды заново, `AVAudioEnvironmentNode` - новый.
        case rebuildEngine
        /// Пересборки не помогают - зависшие источники комнаты переводятся в стерео (Микшер).
        case fallbackToMixer
    }

    /// - Parameters:
    ///   - overflowDelta: прирост счётчика overflow кольца за `elapsed` секунд, кадры.
    static func isStalled(overflowDelta: UInt64, elapsed: TimeInterval, sampleRate: Double) -> Bool {
        guard elapsed >= interval * 0.9, sampleRate > 0 else { return false }
        return Double(overflowDelta) >= stalledFraction * elapsed * sampleRate
    }

    /// Что делать с зависанием, если движок уже пересобирался в моменты `previousRebuilds` (uptime, с).
    static func recovery(previousRebuilds: [TimeInterval], now: TimeInterval) -> Recovery {
        let recent = previousRebuilds.filter { now - $0 < recoveryWindow }
        return recent.count < maxRebuilds ? .rebuildEngine : .fallbackToMixer
    }

    /// Сколько секунд tap может отдавать цифровую тишину при играющем приложении, прежде чем его пересоздать.
    /// Telegram и подобные гоняют пустой вывод по ~2,5 с - это не повод.
    static let deafTime: TimeInterval = 4

    /// "Оглохший" tap: aggregate жив и получает кадры, приложение выводит звук, а в tap'е - нули.
    ///
    /// Так бывает, когда приложение перезапускает свой аудиопоток: системное пространственное аудио
    /// AirPods при каждом переключении режима заставляет Safari (`WebKit.GPU`) остановить и снова
    /// запустить вывод (лог 02.12, 15:09:26), после чего tap отдаёт только тишину - лечил лишь новый tap
    /// (перезапуск RoomMix) или новый поток (перезагрузка страницы).
    ///
    /// Пересоздание - один раз на каждый отрезок тишины: если и новый tap молчит, приложение,
    /// видимо, действительно выводит тишину (пауза, беззвучная вкладка), и долбить его незачем.
    struct SilenceTracker: Equatable {
        private(set) var silentTime: TimeInterval = 0
        private var lastInput: UInt64?
        private var lastAudible: UInt64?
        private var retried = false

        /// `true` - tap пора пересоздать.
        /// - Parameters:
        ///   - inputFrames, audibleFrames: счётчики кольца (`SourceStream.Stats`).
        ///   - sourcePlaying: у приложения есть процесс с `IsRunningOutput`.
        mutating func update(
            inputFrames: UInt64, audibleFrames: UInt64, elapsed: TimeInterval, sourcePlaying: Bool
        ) -> Bool {
            defer {
                lastInput = inputFrames
                lastAudible = audibleFrames
            }
            guard let lastInput, let lastAudible, inputFrames >= lastInput, audibleFrames >= lastAudible else {
                silentTime = 0
                return false
            }
            if audibleFrames > lastAudible {
                silentTime = 0
                retried = false
                return false
            }
            guard sourcePlaying, inputFrames > lastInput else {
                silentTime = 0
                return false
            }
            silentTime += elapsed
            guard silentTime >= SourceWatchdog.deafTime, !retried else { return false }
            retried = true
            return true
        }

        /// Новый aggregate/кольцо - счётчики начинаются заново. Флаг попытки сохраняется.
        mutating func restartCounters() {
            lastInput = nil
            lastAudible = nil
            silentTime = 0
        }
    }
}
