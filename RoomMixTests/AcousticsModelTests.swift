import Foundation
import Testing
@testable import RoomMix

struct AcousticsModelTests {
    private func close(_ a: Float, _ b: Float, _ tolerance: Float = 1e-3) -> Bool { abs(a - b) <= tolerance }

    // MARK: - Затухание

    @Test func attenuationBoundaries() {
        #expect(AcousticsModel.distanceGain(distance: 1) == 1)
        #expect(AcousticsModel.distanceGain(distance: 0.2) == 1, "ближе опорного не усиливаем")
        #expect(close(AcousticsModel.distanceGain(distance: 15), 1 / 15))
        #expect(AcousticsModel.distanceGain(distance: 100) == AcousticsModel.distanceGain(distance: 15), "дальше максимума не затухает")
        #expect(AcousticsModel.attenuationDB(distance: 1) == 0)
    }

    @Test(arguments: [Float(1), 2, 3, 5])
    func sixDecibelsPerDoubling(distance: Float) {
        let step = AcousticsModel.attenuationDB(distance: distance) - AcousticsModel.attenuationDB(distance: distance * 2)
        #expect(close(step, 6.0206, 1e-2))
    }

    @Test func attenuationIsMonotonic() {
        let gains = stride(from: Float(1), through: 15, by: 0.5).map { AcousticsModel.distanceGain(distance: $0) }
        #expect(zip(gains, gains.dropFirst()).allSatisfy { $0 > $1 })
    }

    // MARK: - Сэбин и критическое расстояние

    @Test func sabine() {
        // 0.161 · 100 / 32.2 = 0.5 с
        #expect(close(AcousticsModel.rt60(volume: 100, absorption: 32.2), 0.5))
        #expect(AcousticsModel.rt60(volume: 0, absorption: 10) == 0)
        #expect(AcousticsModel.rt60(volume: 100, absorption: 0) == 0)
        #expect(AcousticsModel.rt60(volume: 200, absorption: 10) > AcousticsModel.rt60(volume: 100, absorption: 10))
        #expect(AcousticsModel.rt60(volume: 100, absorption: 20) < AcousticsModel.rt60(volume: 100, absorption: 10))
    }

    /// Прежние пресеты (до ползунков): V, м³ и RT60, с. Эталон для подбора пар «Размер» / «Эхо».
    static let legacyPresets: [RoomPreset: (volume: Float, rt60: Float)] = [
        .smallRoom: (30, 0.4), .livingRoom: (60, 0.5), .cafe: (300, 0.9), .hall: (5_000, 1.8), .openSpace: (100_000, 0.3),
    ]

    @Test(arguments: RoomPreset.allCases)
    func sabineRoundTrip(preset: RoomPreset) throws {
        let legacy = try #require(Self.legacyPresets[preset])
        let a = AcousticsModel.absorption(volume: legacy.volume, rt60: legacy.rt60)
        #expect(close(AcousticsModel.rt60(volume: legacy.volume, absorption: a), legacy.rt60, 1e-4))
    }

    @Test func criticalDistance() {
        // 0.057 · √(100 / 0.25) = 0.057 · 20
        #expect(close(AcousticsModel.criticalDistance(volume: 100, rt60: 0.25), 1.14))
        #expect(AcousticsModel.criticalDistance(volume: 100, rt60: 0) == .infinity)
        #expect(AcousticsModel.criticalDistance(volume: 0, rt60: 1) == 0)
        #expect(AcousticsModel.criticalDistance(volume: 400, rt60: 1) > AcousticsModel.criticalDistance(volume: 100, rt60: 1))
        #expect(AcousticsModel.criticalDistance(volume: 100, rt60: 2) < AcousticsModel.criticalDistance(volume: 100, rt60: 1))
    }

    @Test func presetsGrowFromSmallRoomToOpenSpace() {
        let distances = RoomPreset.allCases.map(\.acoustics.criticalDistance)
        #expect(zip(distances, distances.dropFirst()).allSatisfy { $0 < $1 })
        // Открытое пространство: «Фон» по-прежнему у края плана.
        let background = AcousticsModel.backgroundDistance(
            criticalDistance: RoomPreset.openSpace.acoustics.criticalDistance, limit: RoomGeometry.maxDistance
        )
        #expect(background == RoomGeometry.maxDistance)
    }

    // MARK: - Помещение ползунками

    @Test func sizeScale() {
        #expect(close(AcousticsModel.volume(size: 0), 20))
        #expect(close(AcousticsModel.volume(size: 1), 5_000, 0.5))
        #expect(close(AcousticsModel.volume(size: 0.5), 316.23, 0.05), "середина - среднее геометрическое")
        #expect(AcousticsModel.volume(size: -1) == AcousticsModel.volume(size: 0))
        #expect(AcousticsModel.volume(size: 2) == AcousticsModel.volume(size: 1))
    }

    @Test func echoScale() {
        #expect(close(AcousticsModel.absorption(echo: 0), 0.9))
        #expect(close(AcousticsModel.absorption(echo: 1), 0.05))
        let values = stride(from: Float(0), through: 1, by: 0.05).map { AcousticsModel.absorption(echo: $0) }
        #expect(zip(values, values.dropFirst()).allSatisfy { $0 > $1 }, "больше эха - меньше поглощения")
    }

    @Test func boxSurface() {
        // V = 27, h = 2.7: a = √10, S = 2·10 + 4·√10·2.7.
        #expect(close(AcousticsModel.surfaceArea(volume: 27, height: 2.7), 20 + 4 * Float(10).squareRoot() * 2.7))
        #expect(AcousticsModel.surfaceArea(volume: 0) == 0)
    }

    @Test func eyring() {
        let v: Float = 300, s = AcousticsModel.surfaceArea(volume: 300)
        // При малом ᾱ - почти Сэбин (−ln(1−ᾱ) ≈ ᾱ).
        let sabine = AcousticsModel.rt60(volume: v, absorption: s * 0.05)
        #expect(abs(AcousticsModel.rt60Eyring(volume: v, surface: s, absorption: 0.05) / sabine - 1) < 0.03)
        // При большом - заметно короче Сэбина.
        #expect(AcousticsModel.rt60Eyring(volume: v, surface: s, absorption: 0.6) < 0.7 * AcousticsModel.rt60(volume: v, absorption: s * 0.6))
        #expect(AcousticsModel.rt60Eyring(volume: v, surface: s, absorption: 1) == 0)
        #expect(AcousticsModel.rt60Eyring(volume: v, surface: s, absorption: 0) == 0)
    }

    @Test(arguments: RoomPreset.allCases)
    func presetPairsMatchLegacyRooms(preset: RoomPreset) throws {
        let legacy = try #require(Self.legacyPresets[preset])
        let room = preset.acoustics
        let volume = min(legacy.volume, AcousticsModel.volume(size: 1)) // 100 000 м³ вне шкалы
        #expect(abs(room.volume / volume - 1) < 0.02, "\(preset): V \(room.volume)")
        #expect(abs(room.rt60 / legacy.rt60 - 1) < 0.02, "\(preset): RT60 \(room.rt60)")
        #expect(RoomPreset(matching: room) == preset)
        #expect(RoomPreset(matching: RoomAcoustics(size: room.size, echo: room.echo + 0.05)) == nil)
    }

    @Test func echoMakesRoomLonger() {
        for size in stride(from: Float(0), through: 1, by: 0.25) {
            let times = stride(from: Float(0), through: 1, by: 0.1).map { RoomAcoustics(size: size, echo: $0).rt60 }
            #expect(zip(times, times.dropFirst()).allSatisfy { $0 < $1 })
        }
    }

    // MARK: - Reverb Environment

    @Test func reverbLevelMatchesLegacyPresets() {
        #expect(close(AcousticsModel.reverbLevel(rt60: 0.5), -6))
        #expect(abs(AcousticsModel.reverbLevel(rt60: 0.9) - -4) < 0.2)
        #expect(abs(AcousticsModel.reverbLevel(rt60: 1.8) - -2) < 0.2)
        #expect(AcousticsModel.reverbLevel(rt60: 10) == AcousticsModel.reverbLevelCeiling)
        #expect(AcousticsModel.reverbLevel(rt60: 0.05) == AcousticsModel.reverbLevelFloor)
        #expect(AcousticsModel.reverbLevel(rt60: 0) == AcousticsModel.reverbLevelFloor)
    }

    @Test func reverbLevelIsContinuousAndMonotonic() {
        let knee = AcousticsModel.reverbLevelKneeRT60
        #expect(abs(AcousticsModel.reverbLevel(rt60: knee * 0.999) - AcousticsModel.reverbLevel(rt60: knee * 1.001)) < 0.05)
        let levels = stride(from: Float(0.05), through: 4, by: 0.01).map { AcousticsModel.reverbLevel(rt60: $0) }
        #expect(zip(levels, levels.dropFirst()).allSatisfy { $0 <= $1 })
    }

    @Test func echoExtremes() {
        for size in stride(from: Float(0), through: 1, by: 0.25) {
            #expect(RoomAcoustics(size: size, echo: 0).reverbLevel <= -25, "«Эхо» 0 - почти сухо")
            #expect(RoomAcoustics(size: size, echo: 1).reverbLevel >= -3, "«Эхо» 1 - гулко")
        }
    }

    @Test func softWallsDarkenTail() {
        #expect(AcousticsModel.reverbHighShelfGain(absorption: 0.05) == 0)
        #expect(close(AcousticsModel.reverbHighShelfGain(absorption: 0.9), -12))
        let gains = stride(from: Float(0.05), through: 0.9, by: 0.01).map { AcousticsModel.reverbHighShelfGain(absorption: $0) }
        #expect(zip(gains, gains.dropFirst()).allSatisfy { $0 >= $1 })
        #expect(Set(gains).count == 9, "ступени по 1,5 дБ: 0 … −12")
        #expect(gains.allSatisfy { ($0 / AcousticsModel.reverbShelfStep).rounded() * AcousticsModel.reverbShelfStep == $0 })
    }

    @Test func nearestReverbHysteresis() {
        let candidates: [(id: String, volume: Float, rt60: Float)] = [("short", 50, 0.4), ("long", 50, 1.6)]
        #expect(AcousticsModel.nearestReverb(volume: 50, rt60: 0.5, candidates: candidates, current: nil) == "short")
        // Чуть ближе к "long", но в пределах запаса - остаёмся.
        #expect(AcousticsModel.nearestReverb(volume: 50, rt60: 0.82, candidates: candidates, current: "short") == "short")
        #expect(AcousticsModel.nearestReverb(volume: 50, rt60: 0.82, candidates: candidates, current: nil) == "long")
        // Далеко - переключаемся.
        #expect(AcousticsModel.nearestReverb(volume: 50, rt60: 1.5, candidates: candidates, current: "short") == "long")
        #expect(AcousticsModel.nearestReverb(volume: 50, rt60: 1, candidates: [(id: String, volume: Float, rt60: Float)](), current: "x") == "x")
    }

    @Test func presetsPickExpectedFactoryReverb() {
        #expect(ReverbCharacter.nearest(to: RoomPreset.smallRoom.acoustics, current: nil) == .smallRoom)
        #expect(ReverbCharacter.nearest(to: RoomPreset.livingRoom.acoustics, current: nil) == .mediumRoom)
        #expect(ReverbCharacter.nearest(to: RoomPreset.cafe.acoustics, current: nil) == .largeRoom)
        #expect(ReverbCharacter.nearest(to: RoomPreset.hall.acoustics, current: nil) == .mediumHall)
        #expect(ReverbCharacter.nearest(to: RoomPreset.openSpace.acoustics, current: nil) == .outdoor)
    }

    // MARK: - DRR и reverbBlend

    @Test func drrBoundaries() {
        #expect(AcousticsModel.directToReverberantDB(distance: 2, criticalDistance: 2) == 0)
        #expect(close(AcousticsModel.directToReverberantDB(distance: 4, criticalDistance: 2), -6.0206, 1e-2))
        #expect(AcousticsModel.directToReverberantDB(distance: 2, criticalDistance: .infinity) == .infinity)
        #expect(AcousticsModel.directToReverberantDB(distance: 0, criticalDistance: 1).isFinite, "r = 0 не даёт бесконечность")
    }

    @Test func blendBoundaries() {
        #expect(close(AcousticsModel.reverbBlend(drrDB: 0, maximum: 1), 0.5))
        #expect(AcousticsModel.reverbBlend(drrDB: .infinity) == 0)
        #expect(AcousticsModel.reverbBlend(drrDB: -.infinity) == AcousticsModel.maxReverbBlend)
        #expect(AcousticsModel.reverbBlend(drrDB: -60) <= AcousticsModel.maxReverbBlend)
        #expect(AcousticsModel.reverbBlend(drrDB: 60) < 0.001)
        #expect(close(AcousticsModel.reverbBlend(distance: 3, criticalDistance: 3), 0.5))
    }

    @Test(arguments: RoomPreset.allCases)
    func blendGrowsWithDistance(preset: RoomPreset) {
        let blends = stride(from: Float(0.5), through: 15, by: 0.25).map {
            AcousticsModel.reverbBlend(distance: $0, criticalDistance: preset.acoustics.criticalDistance, maximum: 1)
        }
        #expect(zip(blends, blends.dropFirst()).allSatisfy { $0 < $1 })
        #expect(blends.allSatisfy { (0...1).contains($0) })
    }

    // MARK: - LPF

    @Test func cutoffBoundaries() {
        #expect(AcousticsModel.lowPassCutoff(distance: 1) == 18_000)
        #expect(AcousticsModel.lowPassCutoff(distance: 0.3) == 18_000, "ближе 1 м не выше 18 кГц")
        #expect(AcousticsModel.lowPassCutoff(distance: 0) == 18_000)
        #expect(close(AcousticsModel.lowPassCutoff(distance: 4), 9_000, 0.5))
        #expect(close(AcousticsModel.lowPassCutoff(distance: 36), 3_000, 0.5))
        #expect(AcousticsModel.lowPassCutoff(distance: 1_000) == 3_000)
    }

    @Test func cutoffIsMonotonic() {
        let cutoffs = stride(from: Float(1), through: 36, by: 0.5).map { AcousticsModel.lowPassCutoff(distance: $0) }
        #expect(zip(cutoffs, cutoffs.dropFirst()).allSatisfy { $0 > $1 })
    }

    // MARK: - Препятствия

    @Test func barriers() {
        #expect(AcousticsModel.filtering(for: .none) == (0, 0))
        let object = AcousticsModel.filtering(for: .object)
        #expect(object.obstruction < 0 && object.occlusion == 0, "предмет глушит только прямой звук")
        let wall = AcousticsModel.filtering(for: .wall)
        #expect(wall.obstruction == 0 && wall.occlusion < 0, "стена глушит и прямой, и отражённый")
        for barrier in AcousticsModel.Barrier.allCases {
            let f = AcousticsModel.filtering(for: barrier)
            #expect((-100...0).contains(f.obstruction) && (-100...0).contains(f.occlusion))
        }
    }

    // MARK: - "Фон"

    @Test(arguments: RoomPreset.allCases)
    func backgroundDistance(preset: RoomPreset) {
        let rc = preset.acoustics.criticalDistance
        let r = AcousticsModel.backgroundDistance(criticalDistance: rc, limit: RoomGeometry.maxDistance)
        #expect(r >= 3)
        #expect(r <= RoomGeometry.maxDistance)
        #expect(r >= 1.5 * rc || r == RoomGeometry.maxDistance)
    }

    @Test func backgroundDistanceFormula() {
        #expect(AcousticsModel.backgroundDistance(criticalDistance: 0.5, limit: 8) == 3)
        #expect(close(AcousticsModel.backgroundDistance(criticalDistance: 3, limit: 8), 4.5))
        #expect(AcousticsModel.backgroundDistance(criticalDistance: 10, limit: 8) == 8)
        #expect(AcousticsModel.backgroundDistance(criticalDistance: .infinity, limit: 8) == 8)
    }

    @Test(arguments: -3..<15)
    func backgroundAzimuthIsBehindSide(index: Int) {
        let azimuth = AcousticsModel.backgroundAzimuth(index: index)
        #expect((120...160).contains(abs(azimuth)))
        let p = AcousticsModel.position(distance: 3, azimuthDegrees: azimuth)
        #expect(p.z > 0, "сзади (+Z)")
        #expect(abs(p.x) > 0.5, "сбоку")
        #expect(close((p.x * p.x + p.z * p.z).squareRoot(), 3))
    }

    @Test func neighbouringBackgroundsOnOppositeSides() {
        #expect(AcousticsModel.backgroundAzimuth(index: 0) * AcousticsModel.backgroundAzimuth(index: 1) < 0)
    }

    @Test func compressorHeadroom() {
        #expect(close(AcousticsModel.compressorHeadroom(thresholdDB: -24, ratio: 3), 8))
        #expect(AcousticsModel.compressorHeadroom(thresholdDB: -24, ratio: 0) == 0)
        #expect(AcousticsModel.compressorHeadroom(thresholdDB: 6, ratio: 3) == 0)
        // Больше ratio - меньше headroom (сильнее сжатие).
        #expect(AcousticsModel.compressorHeadroom(thresholdDB: -24, ratio: 4) < AcousticsModel.compressorHeadroom(thresholdDB: -24, ratio: 2))
        // Headroom в допустимом диапазоне параметра (0.1…40 дБ).
        let h = AcousticsModel.compressorHeadroom(
            thresholdDB: AcousticsModel.backgroundCompressorThresholdDB, ratio: AcousticsModel.backgroundCompressorRatio
        )
        #expect((0.1...40).contains(h))
    }
}

struct RoomAcousticsSmootherTests {
    @Test func convergesWithoutOvershoot() {
        let from = RoomAcoustics(size: 0, echo: 1)
        let to = RoomAcoustics(size: 1, echo: 0)
        var current = from
        var ticks = 0
        while current != to && ticks < 1_000 {
            let next = RoomAcousticsSmoother.step(from: current, to: to, coefficient: RoomAcousticsSmoother.coefficient)
            #expect(next.size >= current.size && next.echo <= current.echo, "без перелёта")
            current = next
            ticks += 1
        }
        #expect(current == to)
        // τ = 50 мс: ~95 % пути за 3τ (18 тиков по 1/120 с), целиком - за доли секунды.
        #expect(ticks < 120)
    }
}
