import CoreAudio
import Foundation
import os

/// Процесс, известный Core Audio (`kAudioProcessClassID`).
struct AudioProcess: Hashable, Sendable {
    let objectID: AudioObjectID
    let pid: pid_t
    /// `kAudioProcessPropertyBundleID` - у хелперов это ID самого хелпера, не родителя.
    let bundleID: String?
    let isRunningOutput: Bool
}

/// Следит за списком аудио-процессов и их флагом `IsRunningOutput`.
/// Листенеры Core Audio + опрос раз в 1 с как страховка от пропущенных уведомлений.
@MainActor
final class ProcessMonitor {
    private static let log = Logger(subsystem: "com.local.roommix", category: "ProcessMonitor")
    private static let pollInterval: TimeInterval = 1

    /// Вызывается на main actor при любом изменении списка или флагов.
    var onChange: (([AudioProcess]) -> Void)?

    private struct Metadata {
        let pid: pid_t
        let bundleID: String?
    }

    private let ownPID = getpid()
    private var listListener: PropertyListenerToken?
    private var runningListeners: [AudioObjectID: PropertyListenerToken] = [:]
    private var metadata: [AudioObjectID: Metadata] = [:]
    private var timer: Timer?
    private var lastSnapshot: [AudioProcess]?

    func start() throws {
        guard listListener == nil else { return }
        listListener = try AudioObject.system.addListener(
            kAudioHardwarePropertyProcessObjectList, queue: .main
        ) { [weak self] in
            MainActor.assumeIsolated { self?.refresh() }
        }

        let timer = Timer(timeInterval: Self.pollInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        timer.tolerance = 0.1
        // .common - чтобы опрос шёл и пока открыт поповер (event tracking mode).
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer

        refresh()
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        listListener?.invalidate()
        listListener = nil
        for token in runningListeners.values { token.invalidate() }
        runningListeners.removeAll()
        metadata.removeAll()
        lastSnapshot = nil
    }

    func refresh() {
        let ids: [AudioObjectID]
        do {
            ids = try AudioObject.system.readArray(kAudioHardwarePropertyProcessObjectList, of: AudioObjectID.self)
        } catch {
            Self.log.error("process list: \(String(describing: error), privacy: .public)")
            return
        }

        var snapshot: [AudioProcess] = []
        snapshot.reserveCapacity(ids.count)
        for id in ids {
            let object = AudioObject(id)
            guard let meta = metadata(for: object), meta.pid != ownPID else { continue }

            // Объект мог исчезнуть между чтением списка и свойства - тогда считаем "не играет".
            let running = attempt("is running output", log: Self.log) {
                try object.read(kAudioProcessPropertyIsRunningOutput, as: UInt32.self)
            } ?? 0
            snapshot.append(AudioProcess(
                objectID: id, pid: meta.pid, bundleID: meta.bundleID, isRunningOutput: running != 0
            ))
            subscribeIfNeeded(object)
        }
        prune(keeping: Set(ids))

        guard snapshot != lastSnapshot else { return }
        lastSnapshot = snapshot
        onChange?(snapshot)
    }

    // MARK: - Private

    private func metadata(for object: AudioObject) -> Metadata? {
        if let cached = metadata[object.id] { return cached }
        guard let pid = attempt("process pid", log: Self.log, { try object.read(kAudioProcessPropertyPID, as: pid_t.self) })
        else { return nil }
        let bundleID = attempt("process bundle ID", log: Self.log) { try object.readString(kAudioProcessPropertyBundleID) }
            .flatMap { $0 }
        let meta = Metadata(pid: pid, bundleID: bundleID)
        metadata[object.id] = meta
        return meta
    }

    private func subscribeIfNeeded(_ object: AudioObject) {
        guard runningListeners[object.id] == nil else { return }
        do {
            runningListeners[object.id] = try object.addListener(
                kAudioProcessPropertyIsRunningOutput, queue: .main
            ) { [weak self] in
                MainActor.assumeIsolated { self?.refresh() }
            }
        } catch {
            // Не фатально: страхующий опрос всё равно увидит изменение.
            Self.log.debug("piro listener: \(String(describing: error), privacy: .public)")
        }
    }

    private func prune(keeping alive: Set<AudioObjectID>) {
        for id in runningListeners.keys where !alive.contains(id) {
            runningListeners.removeValue(forKey: id)?.invalidate()
        }
        for id in metadata.keys where !alive.contains(id) {
            metadata.removeValue(forKey: id)
        }
    }
}
