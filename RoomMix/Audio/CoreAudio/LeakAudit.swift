import CoreAudio
import Foundation
import os

/// Поиск наших tap'ов и aggregate-устройств, оставшихся в процессе.
///
/// Оба объекта создаются приватными: Audio MIDI Setup их не показывает, и HAL сам уничтожает их
/// вместе с процессом. Поэтому проверять "утечку" можно только изнутри: после `stop()` их должно быть 0.
enum LeakAudit {
    /// Префикс UID aggregate'ов (`TapAggregateDevice`).
    static let aggregateUIDPrefix = "com.local.roommix.aggregate."
    /// Префикс имени tap'ов (`ProcessTapSource`).
    static let tapNamePrefix = "RoomMix: "

    struct Report {
        var aggregates: [AudioObject] = []
        var taps: [AudioObject] = []
        var isEmpty: Bool { aggregates.isEmpty && taps.isEmpty }
    }

    private static let log = Logger(subsystem: "com.local.roommix", category: "LeakAudit")

    static func scan() throws -> Report {
        var report = Report()
        for device in try AudioHardware.devices() {
            // Чужие устройства могут не отдать UID (или исчезнуть во время обхода) - это не наша утечка.
            guard let uid = attempt("audit device UID", log: log, foreign: true, { try device.deviceUID() }),
                  uid.hasPrefix(aggregateUIDPrefix) else { continue }
            report.aggregates.append(device)
        }
        for tap in try AudioHardware.taps() {
            let description = attempt("audit tap description", log: log, foreign: true) {
                try tap.readObject(kAudioTapPropertyDescription, as: CATapDescription.self)
            }
            guard let description = description.flatMap({ $0 }), description.name.hasPrefix(tapNamePrefix) else { continue }
            report.taps.append(tap)
        }
        return report
    }

    /// Лог уровня `notice`: сколько наших объектов живо (после `stop()` ожидается 0).
    /// Список устройств HAL обновляется асинхронно - только что уничтоженный aggregate может
    /// ещё мелькать в нём, поэтому до `settleAttempts` повторов с паузой.
    static func report(context: String) {
        do {
            var report = try scan()
            var attempts = 1
            while !report.isEmpty, attempts < settleAttempts {
                Thread.sleep(forTimeInterval: settleDelay)
                report = try scan()
                attempts += 1
            }
            log.notice("audit \(context, privacy: .public): aggregates \(report.aggregates.count), taps \(report.taps.count) (scans: \(attempts))")
            for device in report.aggregates {
                let uid = attempt("audit device UID", log: log) { try device.deviceUID() } ?? "?"
                log.error("audit \(context, privacy: .public): leaked aggregate \(device.id) \(uid, privacy: .public)")
            }
        } catch {
            log.error("audit \(context, privacy: .public): \(String(describing: error), privacy: .public)")
        }
    }

    private static let settleAttempts = 5
    private static let settleDelay: TimeInterval = 0.02

    /// На старте: уничтожить всё наше, что почему-то осталось (aggregate'ы раньше tap'ов).
    static func sweep() {
        do {
            let report = try scan()
            guard !report.isEmpty else {
                log.notice("audit start: clean")
                return
            }
            log.notice("audit start: destroying \(report.aggregates.count) aggregates, \(report.taps.count) taps")
            for device in report.aggregates {
                do { try AudioHardware.destroyAggregateDevice(device) } catch {
                    log.error("sweep aggregate: \(String(describing: error), privacy: .public)")
                }
            }
            for tap in report.taps {
                do { try AudioHardware.destroyProcessTap(tap) } catch {
                    log.error("sweep tap: \(String(describing: error), privacy: .public)")
                }
            }
        } catch {
            log.error("audit start: \(String(describing: error), privacy: .public)")
        }
    }
}
