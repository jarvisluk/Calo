#if os(iOS)
import Foundation
import CoreLocation
import os
import GRFilmCore

/// 相机前台地理位置与罗盘方位管理器（遵循 Swift 6 严格并发隔离）：
/// - 仅在相机前台活跃且用户开启“写入位置信息”时启动定位，切后台或看图弹窗立刻停流省电
/// - 自动将 `CLLocation` + `CLHeading` 转换为线程安全 `Sendable` 的 `PhotoLocationMetadata`
/// - 同步反馈定位授权状态与水平精度，供主界面菜单遥测透明展示
@MainActor
public final class CameraLocationManager: NSObject {
    public var onStatusChange: ((_ statusDescription: String, _ isAuthorized: Bool) -> Void)?

    private let locationManager = CLLocationManager()
    private var isEnabled: Bool = true
    private var isCameraActive: Bool = false

    private struct SnapshotState: Sendable {
        var isEnabled: Bool = true
        var isAuthorized: Bool = false
        var latestLocation: PhotoLocationMetadata?
        var latestHeadingDegrees: Double?
        var latestHeadingIsTrueNorth: Bool = true
        var latestHeadingTimestamp: Date?
    }
    private nonisolated let stateLock = OSAllocatedUnfairLock(initialState: SnapshotState())

    public override init() {
        super.init()
        locationManager.delegate = self
        locationManager.desiredAccuracy = kCLLocationAccuracyBest
        locationManager.distanceFilter = 5.0
        locationManager.headingFilter = 5.0
        refreshAuthorizationSnapshot()
    }

    public var authorizationStatus: CLAuthorizationStatus {
        locationManager.authorizationStatus
    }

    public var isAuthorized: Bool {
        let status = locationManager.authorizationStatus
        return status == .authorizedWhenInUse || status == .authorizedAlways
    }

    public var statusDescription: String {
        if !isEnabled {
            return L10n.tr("loc.off")
        }
        switch locationManager.authorizationStatus {
        case .authorizedWhenInUse, .authorizedAlways:
            if let loc = stateLock.withLock({ $0.latestLocation }),
               abs(loc.timestamp.timeIntervalSinceNow) <= 900 {
                if let acc = loc.horizontalAccuracy {
                    return L10n.fmt("loc.active_acc_fmt", max(1.0, acc))
                }
                return L10n.tr("loc.active")
            }
            return L10n.tr("loc.locating")
        case .notDetermined:
            return L10n.tr("loc.not_determined")
        case .denied, .restricted:
            return L10n.tr("loc.denied")
        @unknown default:
            return L10n.tr("loc.unavailable")
        }
    }

    /// 同步“是否写入位置”开关与相机前台活跃状态；仅在两者都为 true 时运行硬件定位
    public func updateTracking(enabled: Bool, isCameraActive: Bool, requestPermissionIfNeeded: Bool = false) {
        self.isEnabled = enabled
        self.isCameraActive = isCameraActive
        stateLock.withLock { $0.isEnabled = enabled }

        guard enabled else {
            stopHardwareUpdates()
            notifyStatus()
            return
        }

        let status = locationManager.authorizationStatus
        switch status {
        case .notDetermined:
            if requestPermissionIfNeeded && isCameraActive {
                locationManager.requestWhenInUseAuthorization()
            }
        case .authorizedWhenInUse, .authorizedAlways:
            if isCameraActive {
                startHardwareUpdates()
            } else {
                stopHardwareUpdates()
            }
        case .denied, .restricted:
            stopHardwareUpdates()
        @unknown default:
            stopHardwareUpdates()
        }

        refreshAuthorizationSnapshot()
        notifyStatus()
    }

    /// 供设置页等显式授权按钮主动触发系统定位权限弹窗（不依赖取景器是否处于前台活跃态）
    public func requestWhenInUseAuthorizationDirectly() {
        isEnabled = true
        stateLock.withLock { $0.isEnabled = true }
        if locationManager.authorizationStatus == .notDetermined {
            locationManager.requestWhenInUseAuthorization()
        }
        refreshAuthorizationSnapshot()
        notifyStatus()
    }

    /// 拍照瞬间零阻塞获取最近一次有效定位快照（包含坐标、海拔、水平精度、移动速度与罗盘方位）
    public nonisolated func currentLocationMetadata() -> PhotoLocationMetadata? {
        stateLock.withLock { state in
            guard state.isEnabled, state.isAuthorized, let loc = state.latestLocation else {
                return nil
            }
            // 丢弃超过 15 分钟的陈旧缓存，防止跨城后误标旧位置
            guard abs(loc.timestamp.timeIntervalSinceNow) <= 900, loc.isValidCoordinate else {
                return nil
            }

            // 仅叠加 30 秒内的新鲜罗盘朝向
            var heading: Double? = loc.headingDegrees
            var isTrue = loc.headingIsTrueNorth
            if let h = state.latestHeadingDegrees,
               let hTime = state.latestHeadingTimestamp,
               abs(hTime.timeIntervalSinceNow) <= 30 {
                heading = h
                isTrue = state.latestHeadingIsTrueNorth
            }

            return PhotoLocationMetadata(
                latitude: loc.latitude,
                longitude: loc.longitude,
                altitude: loc.altitude,
                horizontalAccuracy: loc.horizontalAccuracy,
                speedMetersPerSecond: loc.speedMetersPerSecond,
                headingDegrees: heading,
                headingIsTrueNorth: isTrue,
                timestamp: loc.timestamp
            )
        }
    }

    /// 将 `PhotoLocationMetadata` 重建为 `CLLocation`，供 `PHAssetCreationRequest.location` 索引地图
    public nonisolated static func makeCLLocation(from meta: PhotoLocationMetadata) -> CLLocation {
        let coord = CLLocationCoordinate2D(latitude: meta.latitude, longitude: meta.longitude)
        let alt = meta.altitude ?? 0.0
        let hAcc = meta.horizontalAccuracy ?? 10.0
        let vAcc = meta.altitude != nil ? 10.0 : -1.0
        let course = meta.headingDegrees ?? -1.0
        let speed = meta.speedMetersPerSecond ?? -1.0
        return CLLocation(
            coordinate: coord,
            altitude: alt,
            horizontalAccuracy: hAcc,
            verticalAccuracy: vAcc,
            course: course,
            speed: speed,
            timestamp: meta.timestamp
        )
    }

    private func startHardwareUpdates() {
        locationManager.startUpdatingLocation()
        if CLLocationManager.headingAvailable() {
            locationManager.startUpdatingHeading()
        }
    }

    private func stopHardwareUpdates() {
        locationManager.stopUpdatingLocation()
        if CLLocationManager.headingAvailable() {
            locationManager.stopUpdatingHeading()
        }
    }

    private func refreshAuthorizationSnapshot() {
        let authorized = isAuthorized
        stateLock.withLock { $0.isAuthorized = authorized }
    }

    private func notifyStatus() {
        onStatusChange?(statusDescription, isAuthorized)
    }

    private func handleUpdatedLocationMetadata(_ metadata: PhotoLocationMetadata) {
        stateLock.withLock { $0.latestLocation = metadata }
        notifyStatus()
    }

    private func handleUpdatedHeading(degrees: Double, isTrueNorth: Bool, timestamp: Date) {
        stateLock.withLock { state in
            state.latestHeadingDegrees = degrees
            state.latestHeadingIsTrueNorth = isTrueNorth
            state.latestHeadingTimestamp = timestamp
        }
    }
}

extension CameraLocationManager: CLLocationManagerDelegate {
    public nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.updateTracking(
                enabled: self.isEnabled,
                isCameraActive: self.isCameraActive,
                requestPermissionIfNeeded: false
            )
        }
    }

    public nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let latest = locations.last,
              latest.horizontalAccuracy >= 0,
              abs(latest.timestamp.timeIntervalSinceNow) <= 300 else {
            return
        }

        let meta = PhotoLocationMetadata(
            latitude: latest.coordinate.latitude,
            longitude: latest.coordinate.longitude,
            altitude: latest.verticalAccuracy >= 0 ? latest.altitude : nil,
            horizontalAccuracy: latest.horizontalAccuracy,
            speedMetersPerSecond: latest.speed >= 0 ? latest.speed : nil,
            headingDegrees: latest.course >= 0 ? latest.course : nil,
            headingIsTrueNorth: true,
            timestamp: latest.timestamp
        )
        guard meta.isValidCoordinate else { return }

        stateLock.withLock { $0.latestLocation = meta }
        Task { @MainActor [weak self] in
            self?.handleUpdatedLocationMetadata(meta)
        }
    }

    public nonisolated func locationManager(_ manager: CLLocationManager, didUpdateHeading newHeading: CLHeading) {
        guard newHeading.headingAccuracy >= 0 else { return }
        let degrees: Double
        let isTrue: Bool
        if newHeading.trueHeading >= 0 {
            degrees = newHeading.trueHeading
            isTrue = true
        } else if newHeading.magneticHeading >= 0 {
            degrees = newHeading.magneticHeading
            isTrue = false
        } else {
            return
        }
        let ts = newHeading.timestamp
        stateLock.withLock { state in
            state.latestHeadingDegrees = degrees
            state.latestHeadingIsTrueNorth = isTrue
            state.latestHeadingTimestamp = ts
        }
        Task { @MainActor [weak self] in
            self?.handleUpdatedHeading(degrees: degrees, isTrueNorth: isTrue, timestamp: ts)
        }
    }

    public nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        // 定位暂不可用时静默保留上次有效快照，绝不打断相机拍摄
    }
}
#endif
