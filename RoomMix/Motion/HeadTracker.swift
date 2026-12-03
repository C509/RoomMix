import CoreMotion
import Foundation
import Observation
import os
import simd

/// Положение головы по датчикам AirPods / Beats (`CMHeadphoneMotionManager`).
///
/// Поза считается относительно опорной ("смотрю в экран"): она берётся с первого сэмпла после
/// старта или подключения и по `recenter()`. Сэмплы приходят ~25 Гц - между ними slerp к цели
/// с τ = 20 мс таймером 120 Гц (SPEC §2.2), иначе поворот сцены шёл бы ступеньками.
/// Таймер работает, только пока поза не догнала цель.
@MainActor
@Observable
final class HeadTracker {
    struct DebugInfo: Equatable {
        var updatesPerSecond: Double
        /// Возраст сэмпла в момент получения: часть задержки motion-to-sound, которую видно из процесса.
        var sampleAge: Double
        var head: HeadPose.Euler
    }

    /// Наушники с датчиками подключены и шлют данные.
    private(set) var isConnected = false
    /// Угол стрелки на виде сверху (градусы по часовой). Меняется шагами от 0,5°, чтобы не дёргать UI.
    private(set) var displayYaw: Double = 0

    #if DEBUG
    /// Режим снимков (`SnapshotMode`): "датчики подключены", стрелка повёрнута на `yaw`.
    func simulateForSnapshot(yaw: Double) {
        isConnected = true
        displayYaw = yaw
    }
    #endif

    /// Сглаженная поза головы - для движка.
    @ObservationIgnored var onOrientation: ((HeadPose.Euler) -> Void)?

    @ObservationIgnored private let manager = CMHeadphoneMotionManager()
    @ObservationIgnored private var proxy: DelegateProxy?
    @ObservationIgnored private var isActive = false
    @ObservationIgnored private var reference: simd_quatd?
    @ObservationIgnored private var latest: simd_quatd?
    @ObservationIgnored private var current = HeadTracker.identity
    @ObservationIgnored private var target = HeadTracker.identity
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var sampleCount = 0
    @ObservationIgnored private var lastAge: Double = 0
    @ObservationIgnored private var debugWindowStart: TimeInterval = 0

    nonisolated static let tickInterval: TimeInterval = 1.0 / 120
    nonisolated static let timeConstant: TimeInterval = 0.020
    private static let displayStep: Double = 0.5
    private static let identity = simd_quatd(ix: 0, iy: 0, iz: 0, r: 1)
    private static let log = Logger(subsystem: "com.local.roommix", category: "HeadTracker")

    func start() {
        guard !isActive else { return }
        guard manager.isDeviceMotionAvailable else {
            Self.log.notice("headphone motion unavailable")
            return
        }
        if CMHeadphoneMotionManager.authorizationStatus() == .denied {
            Self.log.notice("headphone motion denied")
            return
        }
        isActive = true
        let proxy = DelegateProxy { [weak self] connected in self?.connectionChanged(connected) }
        self.proxy = proxy
        manager.delegate = proxy
        manager.startConnectionStatusUpdates()
        manager.startDeviceMotionUpdates(to: .main) { [weak self] motion, error in
            // Очередь - main: из CMDeviceMotion сразу берём только числа.
            guard let motion else {
                if let error { Self.log.error("motion: \(String(describing: error), privacy: .public)") }
                return
            }
            let q = motion.attitude.quaternion
            let attitude = simd_quatd(ix: q.x, iy: q.y, iz: q.z, r: q.w)
            let timestamp = motion.timestamp
            MainActor.assumeIsolated { self?.received(attitude, timestamp: timestamp) }
        }
        Self.log.notice("head tracking started")
    }

    func stop() {
        guard isActive else { return }
        isActive = false
        manager.stopDeviceMotionUpdates()
        manager.stopConnectionStatusUpdates()
        manager.delegate = nil
        proxy = nil
        timer?.invalidate()
        timer = nil
        reference = nil
        latest = nil
        current = Self.identity
        target = Self.identity
        if isConnected { isConnected = false }
        if displayYaw != 0 { displayYaw = 0 }
        onOrientation?(.zero)
        Self.log.notice("head tracking stopped")
    }

    /// Сглаженная поза сейчас (для движка при смене режима, когда новых тиков может не быть).
    var pose: HeadPose.Euler { HeadPose.euler(current) }

    /// Текущее направление головы становится "вперёд". Поворот к новой опоре сглаживается.
    func recenter() {
        guard let latest else { return }
        reference = latest
        target = Self.identity
        startTimerIfNeeded()
    }

    /// Только Debug: частота сэмплов и их возраст за прошедшее окно.
    func takeDebugInfo() -> DebugInfo? {
        guard isConnected else { return nil }
        let now = ProcessInfo.processInfo.systemUptime
        let window = now - debugWindowStart
        guard window > 0 else { return nil }
        let info = DebugInfo(
            updatesPerSecond: Double(sampleCount) / window, sampleAge: lastAge, head: HeadPose.euler(current)
        )
        sampleCount = 0
        debugWindowStart = now
        return info
    }

    // MARK: - Private

    private func received(_ attitude: simd_quatd, timestamp: TimeInterval) {
        guard isActive else { return }
        latest = attitude
        sampleCount += 1
        lastAge = ProcessInfo.processInfo.systemUptime - timestamp
        if !isConnected {
            isConnected = true
            debugWindowStart = ProcessInfo.processInfo.systemUptime
            sampleCount = 1
        }
        let reference = self.reference ?? attitude
        self.reference = reference
        target = HeadPose.relative(attitude, to: reference)
        startTimerIfNeeded()
    }

    private func connectionChanged(_ connected: Bool) {
        Self.log.notice("headphones \(connected ? "connected" : "disconnected", privacy: .public)")
        // Новая опора - с первого сэмпла после подключения; до него сцена плавно возвращается вперёд.
        reference = nil
        latest = nil
        target = Self.identity
        if !connected, isConnected { isConnected = false }
        startTimerIfNeeded()
    }

    private func startTimerIfNeeded() {
        guard timer == nil, current != target else { return }
        let timer = Timer(timeInterval: Self.tickInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func tick() {
        let a = HeadPose.coefficient(step: Self.tickInterval, timeConstant: Self.timeConstant)
        current = HeadPose.smoothingStep(from: current, to: target, coefficient: a)
        let head = HeadPose.euler(current)
        onOrientation?(head)
        let yaw = HeadPose.displayYaw(head)
        if abs(yaw - displayYaw) >= Self.displayStep || (current == Self.identity && displayYaw != 0) {
            displayYaw = current == Self.identity ? 0 : yaw
        }
        if current == target {
            timer?.invalidate()
            timer = nil
        }
    }

    isolated deinit {
        timer?.invalidate()
        manager.stopDeviceMotionUpdates()
        manager.stopConnectionStatusUpdates()
    }

    /// Делегат CoreMotion: поток вызова не задокументирован - переходим на main.
    private final class DelegateProxy: NSObject, CMHeadphoneMotionManagerDelegate {
        private let onChange: @MainActor @Sendable (Bool) -> Void

        init(onChange: @escaping @MainActor @Sendable (Bool) -> Void) {
            self.onChange = onChange
        }

        func headphoneMotionManagerDidConnect(_ manager: CMHeadphoneMotionManager) {
            let onChange = onChange
            DispatchQueue.main.async { onChange(true) }
        }

        func headphoneMotionManagerDidDisconnect(_ manager: CMHeadphoneMotionManager) {
            let onChange = onChange
            DispatchQueue.main.async { onChange(false) }
        }
    }
}
