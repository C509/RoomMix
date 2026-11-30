import AVFAudio
import simd

/// Математика положения головы: кватернион CoreMotion -> ориентация слушателя AVAudio3D.
/// Только чистые функции - покрыты `HeadPoseTests`.
///
/// Соглашение CoreMotion (`CMAttitude`): yaw - вокруг Z (вверх), pitch - вокруг X, roll - вокруг Y,
/// поворот R = Rz(yaw) · Rx(pitch) · Ry(roll), правая тройка: yaw > 0 - голова повернулась влево.
enum HeadPose {
    /// Углы головы, градусы, в соглашении CoreMotion (см. выше).
    struct Euler: Equatable, Sendable {
        var yaw: Double
        var pitch: Double
        var roll: Double

        static let zero = Euler(yaw: 0, pitch: 0, roll: 0)
    }

    /// Поворот головы относительно опорной позы ("смотрю в экран").
    static func relative(_ attitude: simd_quatd, to reference: simd_quatd) -> simd_quatd {
        simd_normalize(reference.inverse * attitude)
    }

    /// Кватернион -> углы (градусы) по разложению Rz · Rx · Ry.
    static func euler(_ q: simd_quatd) -> Euler {
        let q = simd_normalize(q)
        let w = q.real, x = q.imag.x, y = q.imag.y, z = q.imag.z
        let r01 = 2 * (x * y - w * z)
        let r11 = 1 - 2 * (x * x + z * z)
        let r20 = 2 * (x * z - w * y)
        let r21 = 2 * (y * z + w * x)
        let r22 = 1 - 2 * (x * x + y * y)
        let degrees = 180 / Double.pi
        return Euler(
            yaw: atan2(-r01, r11) * degrees,
            pitch: asin(min(max(r21, -1), 1)) * degrees,
            roll: atan2(-r20, r22) * degrees
        )
    }

    /// Ориентация слушателя `AVAudioEnvironmentNode`: yaw - вокруг Y (вверх), pitch - вокруг X, roll - вокруг
    /// направления взгляда (−Z). У AVAudio3D yaw > 0 - поворот вправо (проверено offline-рендером,
    /// `SpatialEngineRoomTests.listenerYawSign`), а у CoreMotion - влево, поэтому yaw с минусом.
    ///
    /// Оси самих наушников (что у AirPods pitch, а что roll) проверяются только на слух;
    /// при ошибке правится здесь.
    static func listenerOrientation(_ head: Euler) -> AVAudio3DAngularOrientation {
        AVAudio3DAngularOrientation(yaw: Float(-head.yaw), pitch: Float(head.pitch), roll: Float(head.roll))
    }

    /// Угол стрелки на виде сверху, градусы по часовой (поворот головы вправо - стрелка вправо).
    static func displayYaw(_ head: Euler) -> Double { -head.yaw }

    /// Угол между позами, градусы (0...180).
    static func angle(between a: simd_quatd, _ b: simd_quatd) -> Double {
        let dot = abs(simd_dot(simd_normalize(a).vector, simd_normalize(b).vector))
        return 2 * acos(min(dot, 1)) * 180 / .pi
    }

    /// Ближе этого (градусы) - сглаживание дошло до цели.
    static let smoothingEpsilon: Double = 0.05

    /// Шаг сглаживания: slerp к цели по кратчайшей дуге - без скачка при переходе yaw через ±180°.
    static func smoothingStep(from: simd_quatd, to: simd_quatd, coefficient a: Double) -> simd_quatd {
        let next = simd_slerp(from, to, a)
        return angle(between: next, to) < smoothingEpsilon ? to : next
    }

    /// One-pole: доля пути за шаг `dt` при постоянной времени `tau`.
    static func coefficient(step dt: Double, timeConstant tau: Double) -> Double {
        1 - exp(-dt / tau)
    }
}
