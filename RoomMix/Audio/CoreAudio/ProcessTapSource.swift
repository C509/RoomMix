import CoreAudio
import Foundation
import os

/// Один process tap на приложение: стерео-микс его процессов, оригинал глушится, пока tap читают.
///
/// Свой процесс в tap не попадает: `ProcessMonitor` отбрасывает собственный PID,
/// а `SourceGrouping` - собственный bundle ID, так что в `processes` его нет по построению.
final class ProcessTapSource {
    private static let log = Logger(subsystem: "com.local.roommix", category: "ProcessTap")

    let object: AudioObject
    let uid: String
    private(set) var processes: [AudioObjectID]
    private let description: CATapDescription
    private var isDestroyed = false

    init(processes: [AudioObjectID], name: String) throws {
        let sorted = processes.sorted()
        let description = CATapDescription(stereoMixdownOfProcesses: sorted)
        description.name = LeakAudit.tapNamePrefix + name
        description.muteBehavior = .mutedWhenTapped
        description.isPrivate = true
        description.isExclusive = false

        let object = try AudioHardware.createProcessTap(description)
        do {
            uid = try object.readString(kAudioTapPropertyUID) ?? description.uuid.uuidString
        } catch {
            do { try AudioHardware.destroyProcessTap(object) } catch let teardown {
                Self.log.error("destroy tap: \(String(describing: teardown), privacy: .public)")
            }
            throw error
        }
        self.object = object
        self.description = description
        self.processes = sorted
    }

    /// Сменить набор процессов без пересоздания tap'а и aggregate.
    func update(processes newProcesses: [AudioObjectID]) throws {
        let sorted = newProcesses.sorted()
        guard sorted != processes, !isDestroyed else { return }
        description.processes = sorted
        try object.writeObject(kAudioTapPropertyDescription, description)
        processes = sorted
    }

    /// Переключить глушение оригинала на живом tap'е: `.muted` - на время пересоздания aggregate'а
    /// (tap никто не читает, а звук приложения не должен прорваться напрямую).
    func setMuteBehavior(_ behavior: CATapMuteBehavior) throws {
        guard description.muteBehavior != behavior, !isDestroyed else { return }
        let previous = description.muteBehavior
        description.muteBehavior = behavior
        do {
            try object.writeObject(kAudioTapPropertyDescription, description)
        } catch {
            description.muteBehavior = previous
            throw error
        }
    }

    /// Идемпотентно. Вызывать после уничтожения aggregate, в который входит tap.
    func destroy() {
        guard !isDestroyed else { return }
        isDestroyed = true
        do {
            try AudioHardware.destroyProcessTap(object)
        } catch {
            Self.log.error("destroy tap: \(String(describing: error), privacy: .public)")
        }
    }

    deinit { destroy() }
}
