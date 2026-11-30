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

    @Test(arguments: RoomPreset.allCases)
    func sabineRoundTrip(preset: RoomPreset) {
        let a = AcousticsModel.absorption(volume: preset.volume, rt60: preset.rt60)
        #expect(close(AcousticsModel.rt60(volume: preset.volume, absorption: a), preset.rt60, 1e-4))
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
        let distances = RoomPreset.allCases.map(\.criticalDistance)
        #expect(zip(distances, distances.dropFirst()).allSatisfy { $0 < $1 })
        #expect(RoomPreset.openSpace.criticalDistance > RoomGeometry.maxDistance, "открытое пространство почти сухое")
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
            AcousticsModel.reverbBlend(distance: $0, criticalDistance: preset.criticalDistance, maximum: 1)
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
        let rc = preset.criticalDistance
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
