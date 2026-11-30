import Foundation
import Security

/// Какие restricted entitlement'ы реально попали в подпись. Без provisioning-профиля их нет
/// (а с ними ad-hoc сборка не запустилась бы вовсе) - тогда работает fallback на `CMHeadphoneMotionManager`.
enum SpatialEntitlements {
    /// `isListenerHeadTrackingEnabled` в `AVAudioEnvironmentNode`.
    static let headPose = has("com.apple.developer.coremotion.head-pose")
    /// Персональный профиль Spatial Audio. Публичного API в AVFAudio для macOS нет:
    /// entitlement только разрешает системе применить профиль к HRTF-рендеру.
    static let personalizedHRTF = has("com.apple.developer.spatial-audio.profile-access")

    private static func has(_ key: String) -> Bool {
        guard let task = SecTaskCreateFromSelf(nil) else { return false }
        return (SecTaskCopyValueForEntitlement(task, key as CFString, nil) as? Bool) == true
    }
}
