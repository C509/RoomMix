import CoreAudio

/// Тип устройства вывода: от него зависит, доступен ли режим "Комната" (HRTF имеет смысл только в наушниках).
enum OutputKind: Equatable, Sendable {
    case headphones
    case speakers

    /// `kIOAudioOutputPortSubTypeHeadphones` из IOKit/audio/IOAudioTypes.h.
    static let headphonesDataSource: UInt32 = 0x6864_706E // 'hdpn'

    /// Эвристика: Bluetooth - наушники (колонки по Bluetooth будут ошибочно считаться наушниками),
    /// встроенный выход - только если выбран разъём наушников, остальное - колонки.
    static func classify(transport: UInt32, dataSource: UInt32?) -> OutputKind {
        switch transport {
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE:
            .headphones
        case kAudioDeviceTransportTypeBuiltIn:
            dataSource == headphonesDataSource ? .headphones : .speakers
        default:
            .speakers
        }
    }
}
