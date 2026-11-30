import AppKit
import Observation
import os

/// Состояние микшера для UI: список приложений, которые сейчас выводят звук.
@MainActor
@Observable
final class AppAudioStore {
    private(set) var sources: [AudioSource] = []

    @ObservationIgnored private let monitor = ProcessMonitor()
    @ObservationIgnored private let resolver = ProcessInfoResolver()
    @ObservationIgnored private var terminateObserver: (any NSObjectProtocol)?
    @ObservationIgnored private var isRunning = false

    private static let log = Logger(subsystem: "com.local.roommix", category: "AppAudioStore")

    func start() {
        guard !isRunning else { return }
        isRunning = true
        monitor.onChange = { [weak self] processes in self?.update(processes) }
        do {
            try monitor.start()
        } catch {
            Self.log.error("ProcessMonitor start: \(String(describing: error), privacy: .public)")
        }
        terminateObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.stop() }
        }
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        monitor.stop()
        monitor.onChange = nil
        if let terminateObserver { NotificationCenter.default.removeObserver(terminateObserver) }
        terminateObserver = nil
    }

    private func update(_ processes: [AudioProcess]) {
        resolver.prune(keeping: Set(processes.map(\.pid)))
        let grouped = SourceGrouping.group(processes, excludingBundleID: Bundle.main.bundleIdentifier) {
            resolver.identity(for: $0)
        }
        if grouped != sources { sources = grouped }
    }
}
