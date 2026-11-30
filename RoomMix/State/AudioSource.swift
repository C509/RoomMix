import CoreAudio
import Foundation

/// Источник звука в микшере: одно приложение со всеми своими аудио-процессами (хелперами).
struct AudioSource: Identifiable, Hashable, Sendable {
    /// Bundle ID приложения-владельца.
    let id: String
    let name: String
    let bundlePath: String?
    /// Core Audio объекты процессов группы - понадобятся для tap'а на этапе 2.
    let processObjectIDs: [AudioObjectID]
    let pids: [pid_t]
}

enum SourceGrouping {
    /// Группирует играющие процессы по приложению-владельцу.
    /// Не играющие и собственный bundle ID отбрасываются; порядок - по имени, затем по ID.
    static func group(
        _ processes: [AudioProcess],
        excludingBundleID ownBundleID: String?,
        identity: (AudioProcess) -> AppIdentity
    ) -> [AudioSource] {
        var order: [String] = []
        var identities: [String: AppIdentity] = [:]
        var members: [String: [AudioProcess]] = [:]

        for process in processes where process.isRunningOutput {
            let owner = identity(process)
            guard owner.bundleID != ownBundleID else { continue }
            if identities[owner.bundleID] == nil {
                identities[owner.bundleID] = owner
                order.append(owner.bundleID)
            }
            members[owner.bundleID, default: []].append(process)
        }

        return order
            .compactMap { bundleID -> AudioSource? in
                guard let owner = identities[bundleID], let group = members[bundleID] else { return nil }
                let sorted = group.sorted { $0.objectID < $1.objectID }
                return AudioSource(
                    id: bundleID,
                    name: owner.name,
                    bundlePath: owner.bundlePath,
                    processObjectIDs: sorted.map(\.objectID),
                    pids: sorted.map(\.pid)
                )
            }
            .sorted {
                let byName = $0.name.localizedStandardCompare($1.name)
                return byName == .orderedSame ? $0.id < $1.id : byName == .orderedAscending
            }
    }
}
