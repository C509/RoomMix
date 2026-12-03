import Foundation

/// Акустическая модель комнаты (SPEC §2.3). Только чистые функции: никакого состояния и AVFAudio,
/// всё покрыто `AcousticsModelTests`. Расстояния - метры, время - секунды, уровни - дБ.
enum AcousticsModel {
    // MARK: - Затухание с расстоянием

    /// Опорное расстояние: на нём источник звучит со своей громкостью.
    static let referenceDistance: Float = 1
    /// Дальше этого затухание не растёт (совпадает с `maximumDistance` Environment).
    static let maximumDistance: Float = 15

    /// Множитель амплитуды по закону 1/r (−6 дБ на удвоение). Совпадает с моделью `.inverse`
    /// у `AVAudioEnvironmentNode` при `rolloffFactor = 1`: ближе опорного не усиливает, дальше
    /// максимального не ослабляет.
    static func distanceGain(
        distance: Float, reference: Float = referenceDistance, maximum: Float = maximumDistance
    ) -> Float {
        let r = clamp(distance, reference, max(reference, maximum))
        return reference / r
    }

    /// `L(r) − L0 = −20·log10(r / r0)`, дБ (≤ 0).
    static func attenuationDB(
        distance: Float, reference: Float = referenceDistance, maximum: Float = maximumDistance
    ) -> Float {
        20 * log10(distanceGain(distance: distance, reference: reference, maximum: maximum))
    }

    // MARK: - Помещение (Сэбин)

    /// `RT60 = 0.161 · V / A`: V - объём (м³), A - эквивалентная площадь поглощения (м² сэбин).
    static func rt60(volume: Float, absorption: Float) -> Float {
        guard volume > 0, absorption > 0 else { return 0 }
        return 0.161 * volume / absorption
    }

    /// Обратная к `rt60`: какое поглощение даёт заданное время реверберации.
    static func absorption(volume: Float, rt60: Float) -> Float {
        guard volume > 0, rt60 > 0 else { return 0 }
        return 0.161 * volume / rt60
    }

    /// Критическое расстояние `r_c ≈ 0.057 · √(V / RT60)`: дальше него отражённый звук громче прямого.
    /// Без реверберации (RT60 = 0) - бесконечность: прямой звук всегда сильнее.
    static func criticalDistance(volume: Float, rt60: Float) -> Float {
        guard volume > 0 else { return 0 }
        guard rt60 > 0 else { return .infinity }
        return 0.057 * (volume / rt60).squareRoot()
    }

    // MARK: - Помещение из ползунков «Размер» / «Эхо»

    static let minimumVolume: Float = 20
    /// V = 20·250^s: от 20 до 5000 м³.
    static let volumeSpan: Float = 250
    /// Высота комнаты-коробки, м.
    static let roomHeight: Float = 2.7
    /// «Эхо» 0 - ватно, 1 - гулко.
    static let softestAbsorption: Float = 0.9
    static let hardestAbsorption: Float = 0.05

    /// Объём по ползунку «Размер» (0…1), логарифмическая шкала.
    static func volume(size: Float) -> Float {
        minimumVolume * pow(volumeSpan, clamp(size, 0, 1))
    }

    /// Средний коэффициент поглощения по ползунку «Эхо» (0…1). Экспонента, а не прямая:
    /// RT60 ~ 1 / −ln(1−ᾱ), и при линейной шкале все обычные помещения сжимались бы в верхние 15 % хода.
    static func absorption(echo: Float) -> Float {
        softestAbsorption * pow(hardestAbsorption / softestAbsorption, clamp(echo, 0, 1))
    }

    /// Площадь поверхностей комнаты-коробки с квадратным полом: a = √(V/h), S = 2a² + 4a·h.
    static func surfaceArea(volume: Float, height: Float = roomHeight) -> Float {
        guard volume > 0, height > 0 else { return 0 }
        let side = (volume / height).squareRoot()
        return 2 * side * side + 4 * side * height
    }

    /// Эйринг: `RT60 = 0.161·V / (−S·ln(1−ᾱ))`. При малых ᾱ совпадает с Сэбином, при ᾱ -> 1 стремится к 0
    /// (Сэбин при ᾱ > 0.3 завышает время).
    static func rt60Eyring(volume: Float, surface: Float, absorption: Float) -> Float {
        guard volume > 0, surface > 0, absorption > 0 else { return 0 }
        guard absorption < 1 else { return 0 }
        return 0.161 * volume / (-surface * log(1 - absorption))
    }

    // MARK: - Reverb Environment из помещения

    /// Уровень reverb подогнан к прежним пресетам: 0,5 с -> −6 дБ, 0,9 с -> −4, 1,8 с -> −2 (+2,2 дБ на удвоение RT60).
    static let reverbLevelAtHalfSecond: Float = -6
    static let reverbLevelPerDoubling: Float = 2.2
    /// Ниже этого RT60 уровень круто падает: хвост заводского пресета короче не бывает, сухость даёт только уровень.
    static let reverbLevelKneeRT60: Float = 0.2
    static let reverbLevelFloorRT60: Float = 0.05
    static let reverbLevelFloor: Float = -40
    static let reverbLevelCeiling: Float = 0

    /// Уровень reverb Environment (дБ) по времени реверберации. Непрерывен на изломе.
    static func reverbLevel(rt60: Float) -> Float {
        func line(_ t: Float) -> Float { reverbLevelAtHalfSecond + reverbLevelPerDoubling * log2(t / 0.5) }
        if rt60 >= reverbLevelKneeRT60 { return min(line(rt60), reverbLevelCeiling) }
        if rt60 <= reverbLevelFloorRT60 { return reverbLevelFloor }
        let t = log2(rt60 / reverbLevelFloorRT60) / log2(reverbLevelKneeRT60 / reverbLevelFloorRT60)
        return reverbLevelFloor + (line(reverbLevelKneeRT60) - reverbLevelFloor) * t
    }

    /// Частота high-shelf фильтра хвоста, Гц (у AUSpatialMixer частота фильтра reverb - не выше 10 кГц).
    static let reverbShelfFrequency: Float = 4_000
    static let reverbShelfMinimumGain: Float = -12
    /// Шаг усиления полки. Любое изменение параметров фильтра reverb (даже на 0,1 дБ) AUSpatialMixer
    /// применяет без сглаживания - щелчок (замер offline-рендером 03.12). Поэтому полка меняется только
    /// скачком под провалом gain, а шаг избавляет от провала при мелкой подстройке «Эха».
    static let reverbShelfStep: Float = 1.5

    /// Мягкие стены глушат верха сильнее: 0 дБ при ᾱ = 0.05 … −12 дБ при ᾱ = 0.9, ступенями `reverbShelfStep`.
    static func reverbHighShelfGain(absorption: Float) -> Float {
        let t = clamp((absorption - hardestAbsorption) / (softestAbsorption - hardestAbsorption), 0, 1)
        let gain = (reverbShelfMinimumGain * t / reverbShelfStep).rounded() * reverbShelfStep
        return gain == 0 ? 0 : gain // без −0
    }

    /// Насколько помещение (V, RT60) не похоже на заводской пресет reverb (V_k, RT_k): длина хвоста важнее размера.
    static func reverbMismatch(volume: Float, rt60: Float, presetVolume: Float, presetRT60: Float) -> Float {
        let minimum: Float = 0.01
        let rt = log(max(rt60, minimum) / max(presetRT60, minimum))
        let v = log(max(volume, minimum) / max(presetVolume, minimum))
        return rt * rt + 0.25 * v * v
    }

    /// Порог гистерезиса: новый пресет должен быть ближе текущего хотя бы на столько.
    static let reverbSwitchMargin: Float = 0.1

    /// Ближайший заводской пресет. Текущий остаётся, пока новый не ближе на `margin`: смена слышна (под провалом gain).
    static func nearestReverb<ID: Equatable>(
        volume: Float, rt60: Float, candidates: [(id: ID, volume: Float, rt60: Float)],
        current: ID?, margin: Float = reverbSwitchMargin
    ) -> ID? {
        func mismatch(_ c: (id: ID, volume: Float, rt60: Float)) -> Float {
            reverbMismatch(volume: volume, rt60: rt60, presetVolume: c.volume, presetRT60: c.rt60)
        }
        guard let best = candidates.min(by: { mismatch($0) < mismatch($1) }) else { return current }
        guard let current, let kept = candidates.first(where: { $0.id == current }) else { return best.id }
        return mismatch(best) < mismatch(kept) - margin ? best.id : current
    }

    // MARK: - Удалённость (DRR -> reverbBlend)

    /// Самое близкое расстояние, которое считаем (не даём log уйти в бесконечность).
    static let minimumDistance: Float = 0.1

    /// Отношение прямого звука к отражённому: `DRR = 20·log10(r_c / r)`, дБ. На r_c - 0 дБ.
    static func directToReverberantDB(distance: Float, criticalDistance: Float) -> Float {
        guard criticalDistance.isFinite else { return .infinity }
        guard criticalDistance > 0 else { return -.infinity }
        return 20 * log10(criticalDistance / max(distance, minimumDistance))
    }

    /// Потолок `reverbBlend`: полностью "мокрый" источник теряет направление и размывается.
    static let maxReverbBlend: Float = 0.6

    /// Доля отражённой энергии `1 / (1 + 10^(DRR/10))`, ограниченная `maxReverbBlend`.
    /// На критическом расстоянии - 0.5 ("поровну", как и `reverbBlend = 0.5` у Apple).
    static func reverbBlend(drrDB: Float, maximum: Float = maxReverbBlend) -> Float {
        let share: Float
        if drrDB == .infinity { share = 0 } else if drrDB == -.infinity { share = 1 } else {
            share = 1 / (1 + pow(10, drrDB / 10))
        }
        return clamp(share, 0, maximum)
    }

    static func reverbBlend(distance: Float, criticalDistance: Float, maximum: Float = maxReverbBlend) -> Float {
        reverbBlend(drrDB: directToReverberantDB(distance: distance, criticalDistance: criticalDistance), maximum: maximum)
    }

    // MARK: - Поглощение верхов

    static let maxCutoff: Float = 18_000
    static let minCutoff: Float = 3_000

    /// `fc(r) = clamp(18 кГц · (1 м / r)^0.5, 3 кГц, 18 кГц)` - перцептивное "глуше с расстоянием".
    static func lowPassCutoff(distance: Float) -> Float {
        let r = max(distance, minimumDistance)
        return clamp(maxCutoff * (referenceDistance / r).squareRoot(), minCutoff, maxCutoff)
    }

    // MARK: - Препятствия

    /// Что стоит между источником и слушателем.
    enum Barrier: String, CaseIterable, Codable, Sendable {
        case none
        /// Предмет на пути: глушится только прямой звук (`obstruction`).
        case object
        /// Источник за стеной: глушится и прямой, и отражённый (`occlusion`).
        case wall
    }

    static let objectObstructionDB: Float = -10
    static let wallOcclusionDB: Float = -20

    /// Значения для `AVAudioMixing.obstruction` / `.occlusion` (дБ, −100…0).
    static func filtering(for barrier: Barrier) -> (obstruction: Float, occlusion: Float) {
        switch barrier {
        case .none: (0, 0)
        case .object: (objectObstructionDB, 0)
        case .wall: (0, wallOcclusionDB)
        }
    }

    // MARK: - Пресет источника "Фон"

    static let backgroundMinimumDistance: Float = 3
    static let backgroundCriticalFactor: Float = 1.5

    /// `r = max(1.5 · r_c, 3 м)`, но не дальше `limit` (край комнаты на канвасе).
    static func backgroundDistance(criticalDistance: Float, limit: Float) -> Float {
        let wanted = max(backgroundCriticalFactor * criticalDistance, backgroundMinimumDistance)
        guard wanted.isFinite else { return limit }
        return min(wanted, limit)
    }

    /// Азимуты фоновых источников, градусы по часовой от "вперёд" (+ справа): сзади-сбоку,
    /// поочерёдно справа и слева, чтобы несколько фонов не слипались. Все в 120…160°.
    static let backgroundAzimuths: [Float] = [140, -140, 125, -125, 155, -155]

    static func backgroundAzimuth(index: Int) -> Float {
        let count = backgroundAzimuths.count
        return backgroundAzimuths[((index % count) + count) % count]
    }

    /// Позиция в системе AVAudio3D (слушатель смотрит в −Z, +X - вправо) на уровне ушей.
    static func position(distance: Float, azimuthDegrees: Float) -> (x: Float, y: Float, z: Float) {
        let azimuth = azimuthDegrees * .pi / 180
        return (distance * sin(azimuth), 0, -distance * cos(azimuth))
    }

    // MARK: - Компрессор "Фона"

    static let backgroundCompressorThresholdDB: Float = -24
    static let backgroundCompressorRatio: Float = 3
    static let backgroundCompressorAttack: Float = 0.010
    static let backgroundCompressorRelease: Float = 0.150

    /// У Dynamics Processor нет параметра ratio: выход ограничен `threshold + headroom`.
    /// Для входа до 0 dBFS это ratio = −threshold / headroom, отсюда headroom = −threshold / ratio.
    static func compressorHeadroom(thresholdDB: Float, ratio: Float) -> Float {
        guard ratio > 0, thresholdDB < 0 else { return 0 }
        return -thresholdDB / ratio
    }

    // MARK: -

    private static func clamp(_ value: Float, _ low: Float, _ high: Float) -> Float {
        min(max(value, low), high)
    }
}
