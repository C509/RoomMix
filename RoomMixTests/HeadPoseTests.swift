import simd
import Testing
@testable import RoomMix

struct HeadPoseTests {
    private func rotation(_ degrees: Double, _ axis: SIMD3<Double>) -> simd_quatd {
        simd_quatd(angle: degrees * .pi / 180, axis: axis)
    }

    private let up = SIMD3<Double>(0, 0, 1)
    private let side = SIMD3<Double>(1, 0, 0)
    private let forward = SIMD3<Double>(0, 1, 0)

    private func close(_ a: Double, _ b: Double, _ tolerance: Double = 1e-6) -> Bool { abs(a - b) <= tolerance }

    @Test func identityIsZero() {
        let e = HeadPose.euler(simd_quatd(ix: 0, iy: 0, iz: 0, r: 1))
        #expect(close(e.yaw, 0) && close(e.pitch, 0) && close(e.roll, 0))
        let o = HeadPose.listenerOrientation(e)
        #expect(o.yaw == 0 && o.pitch == 0 && o.roll == 0)
    }

    @Test(arguments: [Double(-170), -90, -30, 0, 30, 90, 170])
    func singleAxesDecompose(degrees: Double) {
        #expect(close(HeadPose.euler(rotation(degrees, up)).yaw, degrees))
        let pitch = HeadPose.euler(rotation(degrees / 2, side)) // pitch ограничен ±90°
        #expect(close(pitch.pitch, degrees / 2) && close(pitch.yaw, 0) && close(pitch.roll, 0))
        let roll = HeadPose.euler(rotation(degrees, forward))
        #expect(close(roll.roll, degrees) && close(roll.yaw, 0) && close(roll.pitch, 0))
    }

    @Test func combinedRotationRoundTrips() {
        let q = rotation(40, up) * rotation(-20, side) * rotation(15, forward)
        let e = HeadPose.euler(q)
        #expect(close(e.yaw, 40) && close(e.pitch, -20) && close(e.roll, 15))
    }

    /// Опорная поза - "вперёд": относительный поворот считается от неё.
    @Test func relativeToReference() {
        let reference = rotation(100, up)
        let now = rotation(130, up)
        #expect(close(HeadPose.euler(HeadPose.relative(now, to: reference)).yaw, 30))
        #expect(close(HeadPose.euler(HeadPose.relative(reference, to: reference)).yaw, 0))
    }

    /// Через ±180°: 170° -> −170° - это 20°, а не 340°.
    @Test func smoothingTakesShortestArc() {
        let from = rotation(170, up)
        let to = rotation(-170, up)
        let next = HeadPose.smoothingStep(from: from, to: to, coefficient: 0.5)
        let yaw = HeadPose.euler(next).yaw
        #expect(close(abs(yaw), 180, 1e-4))
    }

    @Test func smoothingConverges() {
        let target = rotation(60, up)
        var current = simd_quatd(ix: 0, iy: 0, iz: 0, r: 1)
        let a = HeadPose.coefficient(step: 1.0 / 120, timeConstant: 0.02)
        var steps = 0
        while current != target, steps < 200 {
            current = HeadPose.smoothingStep(from: current, to: target, coefficient: a)
            steps += 1
        }
        #expect(current == target)
        // τ = 20 мс при 120 Гц: 60° -> 0,05° за ~17 шагов (~140 мс), но 95 % пути - за ~60 мс.
        #expect(steps < 30)
    }

    @Test func coefficientMatchesTimeConstant() {
        #expect(close(HeadPose.coefficient(step: 0.02, timeConstant: 0.02), 1 - exp(-1)))
    }

    /// Голова вправо (yaw CoreMotion < 0) -> стрелка по часовой, слушатель AVAudio3D yaw > 0.
    @Test func rightTurnSigns() {
        let right = HeadPose.euler(rotation(-30, up))
        #expect(close(HeadPose.displayYaw(right), 30))
        #expect(abs(HeadPose.listenerOrientation(right).yaw - 30) < 1e-4)
    }
}
