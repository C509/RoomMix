import AppKit
import os

/// `pkill` / Ctrl-C шлют SIGTERM / SIGINT, при которых `willTerminate` не приходит, и tap'ы
/// снимались бы только вместе с процессом. Переводим сигнал в штатный `terminate`.
@MainActor
final class TerminationSignals {
    private var sources: [any DispatchSourceSignal] = []

    private static let log = Logger(subsystem: "com.local.roommix", category: "Signals")

    init() {
        for sig in [SIGTERM, SIGINT] {
            signal(sig, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            source.setEventHandler {
                MainActor.assumeIsolated {
                    Self.log.notice("signal \(sig), terminating")
                    NSApplication.shared.terminate(nil)
                }
            }
            source.resume()
            sources.append(source)
        }
    }
}
