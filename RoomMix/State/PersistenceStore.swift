import Foundation
import os

/// Настройки одного приложения, переживающие перезапуск. Ключ - bundle ID.
struct ChannelSettings: Codable, Equatable, Sendable {
    var volume: Float = 1
    var isMuted = false
    var prefersRoom = false
    var position: RoomPosition?
    var isBackground = false
    var barrier: AcousticsModel.Barrier = .none

    init(
        volume: Float = 1, isMuted: Bool = false, prefersRoom: Bool = false, position: RoomPosition? = nil,
        isBackground: Bool = false, barrier: AcousticsModel.Barrier = .none
    ) {
        self.volume = volume
        self.isMuted = isMuted
        self.prefersRoom = prefersRoom
        self.position = position
        self.isBackground = isBackground
        self.barrier = barrier
    }

    /// Отсутствующее или нечитаемое поле - значение по умолчанию, а не ошибка всего файла.
    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = ChannelSettings()
        volume = (try? c.decodeIfPresent(Float.self, forKey: .volume)).flatMap { $0 } ?? defaults.volume
        volume = min(max(volume, 0), MixerChannel.maxVolume)
        isMuted = (try? c.decodeIfPresent(Bool.self, forKey: .isMuted)).flatMap { $0 } ?? defaults.isMuted
        prefersRoom = (try? c.decodeIfPresent(Bool.self, forKey: .prefersRoom)).flatMap { $0 } ?? defaults.prefersRoom
        position = (try? c.decodeIfPresent(RoomPosition.self, forKey: .position)).flatMap { $0 }
        isBackground = (try? c.decodeIfPresent(Bool.self, forKey: .isBackground)).flatMap { $0 } ?? defaults.isBackground
        barrier = (try? c.decodeIfPresent(AcousticsModel.Barrier.self, forKey: .barrier)).flatMap { $0 } ?? defaults.barrier
    }
}

/// Всё, что сохраняется между запусками.
struct SavedState: Codable, Equatable, Sendable {
    static let currentVersion = 1

    var version = SavedState.currentVersion
    var channels: [String: ChannelSettings] = [:]
    var roomPreset: RoomPreset = .default
    var sceneAnchor: SceneAnchor = .screen
    var scenes: [RoomScene] = []
    /// Окно "Комната" поверх других окон.
    var roomWindowOnTop = false

    init() {}

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = (try? c.decodeIfPresent(Int.self, forKey: .version)).flatMap { $0 } ?? Self.currentVersion
        channels = (try? c.decodeIfPresent([String: ChannelSettings].self, forKey: .channels)).flatMap { $0 } ?? [:]
        roomPreset = (try? c.decodeIfPresent(RoomPreset.self, forKey: .roomPreset)).flatMap { $0 } ?? .default
        sceneAnchor = (try? c.decodeIfPresent(SceneAnchor.self, forKey: .sceneAnchor)).flatMap { $0 } ?? .screen
        scenes = (try? c.decodeIfPresent([RoomScene].self, forKey: .scenes)).flatMap { $0 } ?? []
        roomWindowOnTop = (try? c.decodeIfPresent(Bool.self, forKey: .roomWindowOnTop)).flatMap { $0 } ?? false
    }
}

/// Сохранённая расстановка комнаты: помещение + кто где стоит.
struct RoomScene: Codable, Equatable, Identifiable, Sendable {
    struct Entry: Codable, Equatable, Sendable {
        var position: RoomPosition
        var isBackground: Bool
        var barrier: AcousticsModel.Barrier
    }

    var name: String
    var roomPreset: RoomPreset
    /// По bundle ID - источники, которые в сцене стоят в комнате.
    var entries: [String: Entry]

    var id: String { name }

    /// Снимок: в сцену попадают приложения, помещённые в комнату и уже имеющие позицию.
    static func capture(name: String, roomPreset: RoomPreset, channels: [String: ChannelSettings]) -> RoomScene {
        var entries: [String: Entry] = [:]
        for (bundleID, settings) in channels where settings.prefersRoom {
            guard let position = settings.position else { continue }
            entries[bundleID] = Entry(position: position, isBackground: settings.isBackground, barrier: settings.barrier)
        }
        return RoomScene(name: name, roomPreset: roomPreset, entries: entries)
    }

    /// Новые настройки каналов: приложения сцены - в комнату на свои места, остальные - в Микшер.
    /// Громкость и mute не меняются; позиция вне сцены сохраняется (пригодится при возврате в комнату).
    func apply(to channels: [String: ChannelSettings]) -> [String: ChannelSettings] {
        var result = channels
        for (bundleID, var settings) in channels where entries[bundleID] == nil {
            settings.prefersRoom = false
            result[bundleID] = settings
        }
        for (bundleID, entry) in entries {
            var settings = result[bundleID] ?? ChannelSettings()
            settings.prefersRoom = true
            settings.position = entry.position
            settings.isBackground = entry.isBackground
            settings.barrier = entry.barrier
            result[bundleID] = settings
        }
        return result
    }
}

/// JSON в Application Support. Запись атомарная и отложенная (слайдер не пишет файл на каждый шаг).
@MainActor
final class PersistenceStore {
    static let saveDelay: Duration = .milliseconds(500)

    let url: URL
    private var pendingSave: Task<Void, Never>?
    private var lastSaved: SavedState?

    private static let log = Logger(subsystem: "com.local.roommix", category: "Persistence")

    init(url: URL) {
        self.url = url
    }

    /// `~/Library/Application Support/<bundle ID>/state.json`.
    static var defaultURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appending(path: "Library/Application Support")
        return base
            .appending(path: Bundle.main.bundleIdentifier ?? "com.local.roommix", directoryHint: .isDirectory)
            .appending(path: "state.json")
    }

    /// Нет файла - значения по умолчанию. Битый файл откладывается в `.bak`, чтобы его не затёрла первая запись.
    func load() -> SavedState {
        guard let data = try? Data(contentsOf: url) else { return SavedState() }
        do {
            let state = try JSONDecoder().decode(SavedState.self, from: data)
            lastSaved = state
            return state
        } catch {
            Self.log.error("state.json unreadable, moved to .bak: \(String(describing: error), privacy: .public)")
            let backup = url.appendingPathExtension("bak")
            try? FileManager.default.removeItem(at: backup)
            do {
                try FileManager.default.moveItem(at: url, to: backup)
            } catch {
                Self.log.error("backup: \(String(describing: error), privacy: .public)")
            }
            return SavedState()
        }
    }

    /// Отложенная запись; `state` вычисляется в момент записи - побеждает последнее изменение.
    func scheduleSave(_ state: @escaping @MainActor () -> SavedState?) {
        pendingSave?.cancel()
        pendingSave = Task { @MainActor [weak self] in
            try? await Task.sleep(for: Self.saveDelay)
            guard let self, !Task.isCancelled else { return }
            pendingSave = nil
            if let state = state() { save(state) }
        }
    }

    /// Немедленная запись (выход из приложения).
    func save(_ state: SavedState) {
        pendingSave?.cancel()
        pendingSave = nil
        guard state != lastSaved else { return }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(state).write(to: url, options: .atomic)
            lastSaved = state
        } catch {
            Self.log.error("save: \(String(describing: error), privacy: .public)")
        }
    }
}
