import Testing
@testable import RoomMix

struct LevelMeterTests {
    @Test func decibelsOfFullScaleIsZero() {
        #expect(LevelMeter.decibels(1) == 0)
        #expect(abs(LevelMeter.decibels(0.5) - (-6.0206)) < 1e-3)
    }

    @Test func silenceIsFloor() {
        #expect(LevelMeter.decibels(0) == LevelMeter.floorDB)
        #expect(LevelMeter.decibels(1e-9) == LevelMeter.floorDB)
    }

    @Test func newPeakIsHeldImmediately() {
        #expect(LevelMeter.next(previousDB: -40, blockPeak: 1, elapsed: 0.033) == 0)
    }

    @Test func levelDecaysLinearlyInDecibels() {
        let next = LevelMeter.next(previousDB: 0, blockPeak: 0, elapsed: 0.5)
        #expect(abs(next - (-LevelMeter.decayDBPerSecond * 0.5)) < 1e-4)
    }

    @Test func decayStopsAtFloor() {
        #expect(LevelMeter.next(previousDB: -59, blockPeak: 0, elapsed: 10) == LevelMeter.floorDB)
    }

    @Test func normalizedIsClamped() {
        #expect(LevelMeter.normalized(LevelMeter.floorDB) == 0)
        #expect(LevelMeter.normalized(0) == 1)
        #expect(LevelMeter.normalized(3.5) == 1)
        #expect(LevelMeter.normalized(-30) == 0.5)
    }
}
